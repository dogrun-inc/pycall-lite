require 'numpy'

module Pandas
  Backend = PyCall.import_module('pandas')
  VERSION = Backend.__version__

  # Keep helper definitions out of the application's Python globals.
  helper_scope = PyCall.pyodide.pyimport('builtins')[:dict].call(:call, nil)
  options = JS.global[:Object].new
  options[:globals] = helper_scope
  Helpers = PyCall.wrap(PyCall.pyodide.call(:runPython, <<~PY, options))
    from inspect import isroutine
    import pandas as pd
    from pandas.api.typing import DataFrameGroupBy, SeriesGroupBy

    sample = pd.Series(dtype=object)
    wrapper_types = (
        (pd.DataFrame, "DataFrame"), (pd.Series, "Series"),
        (pd.MultiIndex, "MultiIndex"), (pd.DatetimeIndex, "DatetimeIndex"),
        (pd.Index, "Index"),
        (type(sample.loc), "LocIndexer"), (type(sample.iloc), "IlocIndexer"),
        (DataFrameGroupBy, "DataFrameGroupBy"), (SeriesGroupBy, "SeriesGroupBy"),
    )
    del sample

    class RubyPandas:
        def wrapper_name(self, obj):
            for cls, name in wrapper_types:
                if isinstance(obj, cls):
                    return name
            return ""

        def invoke(self, obj, name, /, *args, **kwargs):
            attr = getattr(obj, name)
            if args or kwargs or isroutine(attr):
                return attr(*args, **kwargs)
            return attr

        def has_attribute(self, obj, name):
            return hasattr(obj, name)

        def set_attribute(self, obj, name, value):
            setattr(obj, name, value)

        def construct(self, name, /, *args, **kwargs):
            return getattr(pd, name)(*args, **kwargs)

        def read(self, obj, *keys):
            return obj[keys[0] if len(keys) == 1 else keys]

        def write(self, obj, value, *keys):
            obj[keys[0] if len(keys) == 1 else keys] = value

        def make_slice(self, first, last):
            return slice(first, last)

    RubyPandas()
  PY
  private_constant :Helpers

  module Conversion
    module_function

    # Use native containers for pandas data, including nested values and non-string dict keys.
    def argument(value)
      case value
      when Array, Hash
        PyCall::PyObject.new(PyCall.pyodide.call(:toPy, js_container_value(value)))
      when nil
        JS.global[:undefined]
      else
        value
      end
    end

    def js_container_value(value)
      case value
      when Array
        array = JS.global[:Array].new
        value.each { |item| array.call(:push, js_container_value(item)) }
        array
      when Hash
        map = JS.global[:Map].new
        value.each do |key, item|
          map.call(:set, js_container_value(key), js_container_value(item))
        end
        map
      when nil
        JS.global[:undefined]
      else
        PyCall.ruby_to_js(value)
      end
    end

    def index_key(key, labels: false)
      return argument(key) unless key.is_a?(Range)

      first = key.begin
      last = key.end
      # pandas label slices include their stop. Positional slices exclude it.
      if !labels && last.is_a?(Integer) && !key.exclude_end?
        last = last == -1 ? nil : last + 1
      end
      Helpers.make_slice(argument(first), argument(last))
    end

    def array(value, floating:)
      if value.is_a?(JS::Object) && JS.global[:Array].call(:isArray, value) == true
        return Array.new(value[:length].to_i) { |i| array(value[i], floating: floating) }
      end

      scalar = PyCall.wrap(value)
      floating && scalar.is_a?(Integer) ? scalar.to_f : scalar
    end
  end
  private_constant :Conversion

  module Dispatch
    private

    def method_missing(name, *args, **kwargs)
      if name.to_s.match?(/\A[[:alpha:]_][[:alnum:]_]*=\z/) && args.size == 1 && kwargs.empty?
        value = args.first
        Helpers.set_attribute(pandas_target, name.to_s.delete_suffix('='), Conversion.argument(value))
        return value
      end

      Helpers.invoke(pandas_target, name.to_s, *args.map { |arg| Conversion.argument(arg) },
                     **kwargs.transform_values { |arg| Conversion.argument(arg) })
    end

    def respond_to_missing?(name, include_private = false)
      Helpers.has_attribute(pandas_target, name.to_s.delete_suffix('=')) || super
    end
  end
  private_constant :Dispatch

  extend Dispatch

  def self.pandas_target
    Backend
  end
  private_class_method :pandas_target

  module Constructor
    def new(*args, **kwargs)
      Helpers.construct(name.split('::').last, *args.map { |arg| Conversion.argument(arg) },
                        **kwargs.transform_values { |arg| Conversion.argument(arg) })
    end
  end
  private_constant :Constructor

  class Wrapper < PyCall::PyObject
    include Dispatch

    def self.from_python_proxy(proxy)
      allocate.tap { |wrapper| wrapper.__send__(:initialize, proxy) }
    end

    def [](*keys)
      Helpers.read(self, *keys.map { |key| Conversion.index_key(key, labels: label_slices?) })
    end

    def []=(*keys, value)
      Helpers.write(self, Conversion.argument(value),
                    *keys.map { |key| Conversion.index_key(key, labels: label_slices?) })
      value
    end

    private

    def pandas_target
      self
    end

    def label_slices?
      false
    end
  end
  private_constant :Wrapper

  module Vector
    def length
      size
    end

    def to_a
      Conversion.array(tolist.__js_obj__.call(:toJs), floating: dtype.kind == 'f')
    end

    def unique?
      is_unique
    end

    def monotonic_increasing?
      is_monotonic_increasing
    end

    def monotonic_decreasing?
      is_monotonic_decreasing
    end
  end
  private_constant :Vector

  module Comparisons
    Operators = PyCall.import_module('operator')
    private_constant :Operators

    {
      :== => :eq, :!= => :ne,
      :< => :lt, :<= => :le,
      :> => :gt, :>= => :ge
    }.each do |ruby_operator, python_operator|
      define_method(ruby_operator) do |other|
        Operators.public_send(python_operator, self, Conversion.argument(other))
      end
    end
  end
  private_constant :Comparisons

  class DataFrame < Wrapper
    extend Constructor
    include Comparisons
  end

  class Series < Wrapper
    extend Constructor
    include Vector
    include Comparisons
  end

  class Index < Wrapper
    extend Constructor
    include Vector
    include Comparisons
  end

  class MultiIndex < Index
  end

  class DatetimeIndex < Index
  end

  class LocIndexer < Wrapper
    private

    def label_slices?
      true
    end
  end

  class IlocIndexer < Wrapper
  end

  class DataFrameGroupBy < Wrapper
  end

  class SeriesGroupBy < Wrapper
  end

  PyCall.register_python_wrapper do |proxy|
    name = Helpers.__js_obj__[:wrapper_name].call(:call, nil, proxy).to_s
    Pandas.const_get(name, false).from_python_proxy(proxy) unless name.empty?
  end
end
