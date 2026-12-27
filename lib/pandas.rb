require 'numpy'

# Ruby interface to Python pandas. Load the Pyodide pandas package before
# requiring this file.
#
# @!method self.read_csv(path, **kwargs)
#   Reads CSV data using pandas.
#   @param path [String, PyCall::PyObject] path in Pyodide or a Python file-like object
#   @param kwargs [Hash] keyword arguments forwarded to pandas
#   @return [Pandas::DataFrame, PyCall::PyObject] a DataFrame or a reader for iterator options
#   @raise [PyCall::PythonError] if pandas cannot read or parse the data
# @example Read and summarize scores by team
#   df = Pandas.read_csv('/scores.csv')
#   df.groupby(:team)[:score].describe
module Pandas
  # Underlying Python pandas module.
  # @return [PyCall::PyObject]
  Backend = PyCall.import_module('pandas')

  # Version of the loaded Python pandas package.
  # @return [String]
  VERSION = Backend.__version__

  # Keep helper definitions out of the application's Python globals.
  helper_scope = PyCall.pyodide.pyimport('builtins')[:dict].call(:call, nil)
  options = JS.global[:Object].new
  options[:globals] = helper_scope

  # Python helper object for wrapper classification, delegation, and indexing.
  # @return [PyCall::PyObject]
  Helpers = PyCall.wrap(PyCall.pyodide.call(:runPython, <<~PY, options))
    from inspect import isroutine
    import pandas as pd
    from pandas.api.typing import DataFrameGroupBy, SeriesGroupBy

    sample = pd.Series(dtype=object)
    option_namespace_type = type(pd.options)
    wrapper_types = (
        (pd.DataFrame, "DataFrame"), (pd.Series, "Series"),
        (pd.MultiIndex, "MultiIndex"), (pd.DatetimeIndex, "DatetimeIndex"),
        (pd.Index, "Index"),
        (type(sample.loc), "LocIndexer"), (type(sample.iloc), "IlocIndexer"),
        (DataFrameGroupBy, "DataFrameGroupBy"), (SeriesGroupBy, "SeriesGroupBy"),
        (option_namespace_type, "Options"),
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
            # Settings such as display.float_format can store a callable.
            if args or kwargs or (not isinstance(obj, option_namespace_type) and isroutine(attr)):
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

  # Converts arguments and results at the Ruby and pandas boundary.
  # @api private
  module Conversion
    module_function

    # Converts Ruby arrays and hashes to native Python containers. Preserves
    # nested values and non-string dict keys. Converts Ruby nil to Python None.
    # @param value [Object] Ruby argument
    # @return [Object] value ready for PyCall argument conversion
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

    # Recursively prepares JavaScript arrays and maps for Pyodide's toPy conversion.
    # @param value [Object] Ruby container or leaf value
    # @return [Object] JavaScript-facing value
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

    # Converts a Ruby Range to a Python slice and prepares other keys as arguments.
    # @param key [Object] pandas index key
    # @param labels [Boolean] whether pandas interprets integer bounds as labels
    # @return [Object] key ready for PyCall argument conversion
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

    # Recursively converts JavaScript arrays and wraps their elements.
    # @param value [Object] JavaScript value to convert
    # @param floating [Boolean] whether to preserve floating-point numeric leaves
    # @return [Object, Array] converted value
    def array(value, floating:)
      if value.is_a?(JS::Object) && JS.global[:Array].call(:isArray, value) == true
        return Array.new(value[:length].to_i) { |i| array(value[i], floating: floating) }
      end

      scalar = PyCall.wrap(value)
      floating && scalar.is_a?(Integer) ? scalar.to_f : scalar
    end
  end
  private_constant :Conversion

  # Delegates Ruby method and attribute access to pandas.
  # @api private
  module Dispatch
    private

    # Calls Python methods, reads attributes, or assigns a Python attribute.
    # @param name [Symbol] method or attribute name
    # @param args [Array<Object>] positional arguments forwarded to pandas
    # @param kwargs [Hash] keyword arguments forwarded to pandas
    # @return [Object] converted Python result or the assigned Ruby value
    # @raise [PyCall::PythonError] if Python lookup or invocation fails
    def method_missing(name, *args, **kwargs)
      if name.to_s.match?(/\A[[:alpha:]_][[:alnum:]_]*=\z/) && args.size == 1 && kwargs.empty?
        value = args.first
        Helpers.set_attribute(pandas_target, name.to_s.delete_suffix('='), Conversion.argument(value))
        return value
      end

      Helpers.invoke(pandas_target, name.to_s, *args.map { |arg| Conversion.argument(arg) },
                     **kwargs.transform_values { |arg| Conversion.argument(arg) })
    end

    # Checks whether the underlying Python object has the requested attribute.
    # @param name [Symbol, String] method or attribute name
    # @param include_private [Boolean] whether to include private Ruby methods
    # @return [Boolean]
    def respond_to_missing?(name, include_private = false)
      Helpers.has_attribute(pandas_target, name.to_s.delete_suffix('=')) || super
    end
  end
  private_constant :Dispatch

  extend Dispatch

  # Returns the root namespace for the active Python pandas settings.
  # @return [Pandas::Options]
  # @example Set the row limit for display
  #   Pandas.options.display.max_rows = 20
  def self.options
    @options ||= Helpers.invoke(Backend, 'options')
  end

  # Returns the Python module used for calls on {Pandas}.
  # @return [PyCall::PyObject]
  def self.pandas_target
    Backend
  end
  private_class_method :pandas_target

  # Provides constructors for the Ruby wrappers of Python pandas classes.
  module Constructor
    # Constructs a pandas object using the Python class with the same name.
    # @param args [Array<Object>] positional constructor arguments
    # @param kwargs [Hash] keyword arguments forwarded to the Python constructor
    # @return [Pandas::DataFrame, Pandas::Series, Pandas::Index] wrapped pandas object
    # @raise [PyCall::PythonError] if the Python constructor rejects the arguments
    def new(*args, **kwargs)
      Helpers.construct(name.split('::').last, *args.map { |arg| Conversion.argument(arg) },
                        **kwargs.transform_values { |arg| Conversion.argument(arg) })
    end
  end
  private_constant :Constructor

  # Common Ruby wrapper for pandas objects that support indexing.
  class Wrapper < PyCall::PyObject
    include Dispatch

    # Wraps an existing Python object.
    # @param proxy [JS::Object] Pyodide PyProxy for a pandas object
    # @return [Pandas::Wrapper] instance of the receiving wrapper class
    # @api private
    def self.from_python_proxy(proxy)
      allocate.tap { |wrapper| wrapper.__send__(:initialize, proxy) }
    end

    # Reads a value or selection. Multiple keys are passed as a Python tuple.
    # @param keys [Array<Object>] labels, positions, ranges, or masks accepted by pandas
    # @return [Object] converted scalar or wrapped pandas selection
    # @raise [PyCall::PythonError] if pandas rejects the selection
    def [](*keys)
      Helpers.read(self, *keys.map { |key| Conversion.index_key(key, labels: label_slices?) })
    end

    # Updates a value or selection. Multiple keys are passed as a Python tuple.
    # @param keys [Array<Object>] labels, positions, ranges, or masks accepted by pandas
    # @param value [Object] scalar or collection to assign
    # @return [Object] assigned Ruby value
    # @raise [PyCall::PythonError] if pandas rejects the assignment
    def []=(*keys, value)
      Helpers.write(self, Conversion.argument(value),
                    *keys.map { |key| Conversion.index_key(key, labels: label_slices?) })
      value
    end

    private

    # Returns the wrapper whose Python proxy receives delegated calls.
    # @return [Pandas::Wrapper]
    def pandas_target
      self
    end

    # Reports whether ranges with integer bounds are treated as label slices.
    # @return [Boolean]
    def label_slices?
      false
    end
  end
  private_constant :Wrapper

  # Array conversion and predicates shared by Series and Index.
  module Vector
    # Returns the number of elements.
    # @return [Integer]
    def length
      size
    end

    # Returns the values in order as a Ruby array. Floating-point dtypes
    # retain Float values, and MultiIndex entries become nested arrays.
    # @return [Array<Object>]
    def to_a
      Conversion.array(tolist.__js_obj__.call(:toJs), floating: dtype.kind == 'f')
    end

    # Reports whether the values are unique.
    # @return [Boolean]
    def unique?
      is_unique
    end

    # Reports whether values are in nondecreasing order.
    # @return [Boolean]
    def monotonic_increasing?
      is_monotonic_increasing
    end

    # Reports whether values are in nonincreasing order.
    # @return [Boolean]
    def monotonic_decreasing?
      is_monotonic_decreasing
    end
  end
  private_constant :Vector

  # Element-wise comparisons delegated to Python. pandas determines how operands
  # are broadcast and whether their labels are compatible.
  #
  # @!method ==(other)
  #   Tests element-wise equality. Use `equals` for a single boolean on a DataFrame or Series.
  #   @param other [Object] operand accepted by pandas
  #   @return [Pandas::DataFrame, Pandas::Series, Numpy::NDArray, PyCall::PyObject] comparison result
  # @!method !=(other)
  #   Tests element-wise inequality.
  #   @param other [Object] operand accepted by pandas
  #   @return [Pandas::DataFrame, Pandas::Series, Numpy::NDArray, PyCall::PyObject] comparison result
  # @!method <(other)
  #   Tests whether each value is less than its counterpart.
  #   @param other [Object] operand accepted by pandas
  #   @return [Pandas::DataFrame, Pandas::Series, Numpy::NDArray, PyCall::PyObject] comparison result
  # @!method <=(other)
  #   Tests whether each value is at most its counterpart.
  #   @param other [Object] operand accepted by pandas
  #   @return [Pandas::DataFrame, Pandas::Series, Numpy::NDArray, PyCall::PyObject] comparison result
  # @!method >(other)
  #   Tests whether each value is greater than its counterpart.
  #   @param other [Object] operand accepted by pandas
  #   @return [Pandas::DataFrame, Pandas::Series, Numpy::NDArray, PyCall::PyObject] comparison result
  # @!method >=(other)
  #   Tests whether each value is at least its counterpart.
  #   @param other [Object] operand accepted by pandas
  #   @return [Pandas::DataFrame, Pandas::Series, Numpy::NDArray, PyCall::PyObject] comparison result
  module Comparisons
    # Python operator functions used by the Ruby comparison methods.
    # @return [PyCall::PyObject]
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

  # A two-dimensional table with labeled rows and columns.
  #
  # @!attribute [r] loc
  #   @return [Pandas::LocIndexer] label-based indexer
  # @!attribute [r] iloc
  #   @return [Pandas::IlocIndexer] position-based indexer
  # @!method groupby(by = nil, **kwargs)
  #   Groups rows for aggregation or selection.
  #   @param by [Object] optional grouping labels or other pandas groupers
  #   @param kwargs [Hash] keyword arguments forwarded to pandas
  #   @return [Pandas::DataFrameGroupBy]
  class DataFrame < Wrapper
    extend Constructor
    include Comparisons
  end

  # A one-dimensional array with a labeled index.
  #
  # @!attribute [r] loc
  #   @return [Pandas::LocIndexer] label-based indexer
  # @!attribute [r] iloc
  #   @return [Pandas::IlocIndexer] position-based indexer
  # @!method groupby(by = nil, **kwargs)
  #   Groups values for aggregation.
  #   @param by [Object] optional grouping labels or other pandas groupers
  #   @param kwargs [Hash] keyword arguments forwarded to pandas
  #   @return [Pandas::SeriesGroupBy]
  class Series < Wrapper
    extend Constructor
    include Vector
    include Comparisons
  end

  # An ordered collection of pandas axis labels.
  class Index < Wrapper
    extend Constructor
    include Vector
    include Comparisons
  end

  # A hierarchical pandas index with one tuple of labels per entry.
  class MultiIndex < Index
  end

  # A pandas index of datetime values.
  class DatetimeIndex < Index
  end

  # Selects or updates rows and columns by label. Label ranges include their stop.
  class LocIndexer < Wrapper
    private

    # Enables label-based range conversion.
    # @return [Boolean]
    def label_slices?
      true
    end
  end

  # Selects or updates rows and columns by integer position.
  class IlocIndexer < Wrapper
  end

  # A grouped DataFrame that supports aggregation and column selection.
  class DataFrameGroupBy < Wrapper
  end

  # A grouped Series that supports aggregation and other pandas operations.
  class SeriesGroupBy < Wrapper
  end

  # Reads and writes settings in a pandas option namespace.
  #
  # Nested namespaces such as `display` and `display.html` expose their options
  # as Ruby attributes. pandas validates assignments and stores the settings
  # in the active Pyodide interpreter.
  class Options < Wrapper
    # Returns the pandas display namespace, overriding Ruby's Kernel#display.
    # @return [Pandas::Options]
    def display
      Helpers.invoke(self, 'display')
    end
  end

  PyCall.register_python_wrapper do |proxy|
    name = Helpers.__js_obj__[:wrapper_name].call(:call, nil, proxy).to_s
    Pandas.const_get(name, false).from_python_proxy(proxy) unless name.empty?
  end
end
