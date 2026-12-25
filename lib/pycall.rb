require 'js'

# Lightweight PyCall-compatible bridge for Ruby.wasm + Pyodide.
#
# This module provides:
# - module import via {PyCall.import_module}
# - wrapper conversion between JS/PyProxy and Ruby values
# - dynamic method/property/index delegation through {PyCall::PyObject}
module PyCall
  # Sets the VM identifier used to resolve the matching Pyodide instance.
  #
  # @param vm_id [String] unique VM key managed by JavaScript
  def self.init_vm_id(vm_id)
    @vm_id = vm_id
    @pyodide = nil
    @numpy_scalar_kind = nil
    @python_index_reader = nil
  end

  # Reuses the indexing callable for this VM's current Pyodide instance.
  def self.python_index_reader
    @python_index_reader ||= pyodide.call(:runPython, <<~PY)
      def _pycall_python_index_reader(obj, *items):
          import builtins
          return obj[items[0] if builtins.len(items) == 1 else builtins.tuple(items)]
      _pycall_python_index_reader
    PY
  end

  # Returns the Pyodide instance associated with this Ruby VM.
  #
  # @return [Object] Pyodide instance
  def self.pyodide
    # Fetch Pyodide from the global map using VM ID
    @pyodide ||= JS.global[:__pycall_pyodides__].call(:get, @vm_id)
  end

  # Imports a Python module and wraps the result for Ruby-side access.
  #
  # @param mod_name [String, Symbol] Python module name
  # @return [Object, PyCall::PyObject]
  def self.import_module(mod_name)
    with_error_handling do
      py_mod = pyodide.pyimport(mod_name.to_s)
      wrap(py_mod)
    end
  end

  # Converts JS/Pyodide values into Ruby-friendly values.
  #
  # Supports unwrapping of Python objects (via PyProxy) and primitive types
  # back to Ruby native types. Python collection types (list, dict, tuple)
  # are preserved as PyObject for dynamic access via [] and method_missing.
  #
  # @param py_obj [Object] JavaScript-side value (PyProxy or primitive)
  # @return [Object, PyCall::PyObject, nil]
  def self.wrap(py_obj)
    return py_obj unless py_obj.is_a?(JS::Object)

    # Unwrap JS null/undefined to Ruby nil
    type_str = JS.global[:Object][:prototype][:toString].call(:call, py_obj).to_s
    return nil if type_str == '[object Null]' || type_str == '[object Undefined]'

    # Unwrap primitive JS types back to native Ruby types
    case py_obj.typeof
    when 'bigint'
      Integer(py_obj.to_s)
    when 'number'
      val = py_obj.to_f
      return val unless val.finite?
      # Integer zero cannot retain the sign of floating-point negative zero.
      return val if val.zero? && (1.0 / val).negative?

      val.to_i == val ? val.to_i : val
    when 'string'
      py_obj.to_s
    when 'boolean'
      py_obj.to_s == 'true'
    else
      if is_pyproxy?(py_obj)
        python_type = py_obj[:type].to_s
        return Complex(py_obj[:real].to_f, py_obj[:imag].to_f) if python_type == 'complex'

        scalar_kind = numpy_scalar_kind(py_obj)
        unless scalar_kind.empty?
          converted = pyodide.pyimport('builtins')[scalar_kind].call(:call, nil, py_obj)
          # Keep the classification across the JavaScript numeric conversion.
          return converted.to_f if scalar_kind == 'float'

          return wrap(converted)
        end

        mapped_class = python_type_mapping_for(py_obj)
        return mapped_class.new(py_obj) if mapped_class

        @python_wrappers&.each do |wrapper|
          wrapped = wrapper.call(py_obj)
          return wrapped if wrapped
        end
        PyCall::PyObject.new(py_obj)
      else
        py_obj
      end
    end
  end

  # Classifies only the four NumPy scalar families converted by upstream numpy.rb.
  # Looking in sys.modules avoids importing NumPy for ordinary Python objects.
  def self.numpy_scalar_kind(obj)
    @numpy_scalar_kind ||= pyodide.call(:runPython, <<~PY)
      def _pycall_numpy_scalar_kind(value):
          import builtins
          import sys
          numpy = sys.modules.get('numpy')
          if numpy is not None:
              for kind, scalar_type in (
                  ('int', numpy.integer),
                  ('float', numpy.floating),
                  ('complex', numpy.complexfloating),
                  ('bool', numpy.bool_),
              ):
                  if builtins.isinstance(value, scalar_type):
                      return kind
          return ''
      _pycall_numpy_scalar_kind
    PY
    @numpy_scalar_kind.call(:call, nil, obj).to_s
  end

  def self.is_pyproxy?(obj)
    return false unless obj.is_a?(JS::Object)

    # Fast-path heuristic for callable/type proxies (e.g. Python classes)
    # that expose Pyodide-specific call helpers.
    return true if obj[:callKwargs].typeof == 'function'

    detector = pyodide[:isPyProxy]
    if detector.is_a?(JS::Object) && detector.typeof == 'function'
      return detector.call(:call, pyodide, obj) == true
    end

    # Fallback for Pyodide versions that expose proxy classes only via pyodide.ffi.
    ffi = pyodide[:ffi]
    return false unless ffi.is_a?(JS::Object)

    pyproxy_ctor = ffi[:PyProxy]
    return false unless pyproxy_ctor.is_a?(JS::Object) && pyproxy_ctor.typeof == 'function'

    pyproxy_proto = pyproxy_ctor[:prototype]
    return false unless pyproxy_proto.is_a?(JS::Object)

    JS.global[:Object][:prototype][:isPrototypeOf].call(:call, pyproxy_proto, obj) == true
  end

  def self.register_python_type_mapping(python_type_name, ruby_class)
    @python_type_mappings ||= {}
    @python_type_mappings[python_type_name.to_s] = ruby_class
  end

  # Registers a fallback wrapper factory for Python proxies.
  #
  # {wrap} calls factories in registration order after built-in conversions and
  # explicit type mappings. The first factory that returns a wrapper wins.
  #
  # @yield [proxy] passes a raw Pyodide PyProxy to the factory
  # @yieldparam proxy [JS::Object] Python object to wrap
  # @yieldreturn [PyCall::PyObject, nil] a wrapper or nil to try the next factory
  # @return [Array<Proc>] registered wrapper factories
  def self.register_python_wrapper(&wrapper)
    (@python_wrappers ||= []) << wrapper
  end

  def self.python_type_mapping_for(obj)
    python_type = obj[:type].to_s
    @python_type_mappings && @python_type_mappings[python_type]
  rescue StandardError
    nil
  end

  # Performs Ruby-to-JS/Python conversion for method calls.
  #
  # Handles Ruby native types (Symbol, Hash, Array, Proc/Block) and converts them
  # to corresponding JS/Python equivalents. Proc/Block objects are wrapped as
  # callable JS functions that can be passed to Python functions.
  #
  # @param val [Object] Ruby-side value
  # @return [Object] JavaScript-side value
  def self.ruby_to_js(val)
    case val
    when PyCall::PyObject
      val.__js_obj__
    when Integer
      # Ruby.wasm cannot implicitly convert Bignum, even within JS's safe range.
      constructor = val.abs <= 9_007_199_254_740_991 ? :Number : :BigInt
      JS.global.call(constructor, val.to_s)
    when Symbol
      val.to_s
    when Hash
      js_obj = JS.global[:Object].new
      val.each do |k, v|
        JS.global[:Reflect].call(:set, js_obj, k.to_s, ruby_to_js(v))
      end
      js_obj
    when Array
      js_arr = JS.global[:Array].new
      val.each do |v|
        js_arr.call(:push, ruby_to_js(v))
      end
      js_arr
    when Complex
      pyodide.pyimport('builtins')[:complex].call(
        :call, nil, ruby_to_js(val.real), ruby_to_js(val.imag)
      )
    when Proc
      # Wrap a Ruby Proc/Block as a Python-callable JS function.
      # The wrapped function converts arguments and invokes the Proc.
      create_js_callback(val)
    when true
      true
    when false
      false
    when nil
      nil
    else
      val
    end
  end

  # Wraps a Ruby Proc/Block as a JS function callable from Python.
  #
  # Creates a JS function wrapper that can be passed to Python functions.
  # When invoked from Python, it converts arguments back to Ruby and calls the Proc.
  #
  # @param ruby_proc [Proc] Ruby block or Proc object
  # @return [Object] JS function that invokes the Proc
  def self.create_js_callback(ruby_proc)
    # Expose the Proc as a JS callable via js gem
    # The wrapper function converts JS/Python arguments to Ruby and calls the Proc
    JS.global.call(:eval, %{
      (function(proc) {
        return function(...args) {
          // Call the Ruby Proc with arguments; js gem handles conversion
          return proc.call(...args);
        };
      })
    }).call(:call, JS.global, ruby_proc)
  end

  # Wrapper around a Python object (typically a PyProxy).
  #
  # Exposes dynamic property/method/index access from Ruby.
  class PyObject
    # @return [Object] underlying JavaScript object
    attr_reader :__js_obj__

    # @param js_obj [Object] underlying JavaScript object (PyProxy or similar)
    def initialize(js_obj)
      @__js_obj__ = js_obj
    end

    # Instantiates a Python class object.
    #
    # @param args [Array<Object>] constructor arguments
    # @return [Object, PyCall::PyObject]
    def new(*args, **kwargs)
      # Some proxies expose constructor behavior through callable invocation.
      begin
        return wrap_constructor_result(call(*args, **kwargs))
      rescue StandardError
        # Fall through to generic callable invocation.
      end

      # Fallback to generic callable invocation.
      wrap_constructor_result(call(*args, **kwargs))
    end

    def wrap_constructor_result(res)
      wrapped = PyCall.wrap(res)
      return wrapped unless res.is_a?(JS::Object) && !wrapped.is_a?(PyCall::PyObject)

      # In some runtimes PyProxy detection can miss class instances.
      # Constructor results should still behave as Python objects in Ruby.
      PyCall::PyObject.new(res)
    end

    # Calls a Python callable object.
    #
    # @param args [Array<Object>] call arguments
    # @return [Object, PyCall::PyObject]
    def call(*args, **kwargs)
      PyCall.with_error_handling do
        if !kwargs.empty? && @__js_obj__[:callKwargs].is_a?(JS::Object) && @__js_obj__[:callKwargs].typeof == 'function'
          js_positional = args.map { |arg| PyCall.ruby_to_js(arg) }
          js_kwargs = PyCall.ruby_to_js(kwargs)
          return PyCall.wrap(@__js_obj__.call(:callKwargs, *js_positional, js_kwargs))
        end

        js_args = PyCall.ruby_to_js(args)

        # Pyodide may expose callables either as actual JS functions or as
        # proxy objects that provide a .call method.
        res = if @__js_obj__.typeof == 'function'
                JS.global[:Reflect].call(:apply, @__js_obj__, nil, js_args)
              elsif @__js_obj__[:call].is_a?(JS::Object) && @__js_obj__[:call].typeof == 'function'
                @__js_obj__.call(:call, *js_args)
              else
                raise TypeError, 'Python object is not callable'
              end

        PyCall.wrap(res)
      end
    end

    # Handles dynamic property and method access.
    #
    # Supports:
    # - property read: +obj.attr+
    # - property write: +obj.attr = value+
    # - method call: +obj.func(arg1, arg2)+
    #
    # @param name [Symbol]
    # @param args [Array<Object>]
    # @return [Object, PyCall::PyObject]
    def method_missing(name, *args, **kwargs, &block)
      PyCall.with_error_handling do
        method_missing_without_error_handling(name, *args, **kwargs, &block)
      end
    end

    def method_missing_without_error_handling(name, *args, **kwargs, &block)
      name_str = name.to_s

      # Constructor call: python_class.new(args)
      if name == :new
        return call(*args, **kwargs) unless kwargs.empty?

        js_args = args.map { |arg| PyCall.ruby_to_js(arg) }

        if @__js_obj__[:new].is_a?(JS::Object) && @__js_obj__[:new].typeof == 'function'
          return PyCall.wrap(@__js_obj__.call(:new, *js_args))
        end

        return call(*args)
      end

      # Property assignment: obj.attr = val
      if name_str.end_with?('=')
        prop_name = name_str[0...-1]
        val = args[0]
        JS.global[:Reflect].call(:set, @__js_obj__, prop_name.to_s, PyCall.ruby_to_js(val))
        return val
      end

      # Property/method resolution
      prop = @__js_obj__[name]

      if prop.is_a?(JS::Object) && prop.typeof == 'function'
        # Distinguish attribute access from invocation for callable attributes
        # (e.g. module.ClassName should return the class object itself).
        if args.empty? && kwargs.empty? && block.nil?
          PyCall.wrap(prop)
        else
          if !kwargs.empty? && prop[:callKwargs].is_a?(JS::Object) && prop[:callKwargs].typeof == 'function'
            js_positional = args.map { |arg| PyCall.ruby_to_js(arg) }
            js_kwargs = PyCall.ruby_to_js(kwargs)
            res = prop.call(:callKwargs, *js_positional, js_kwargs)
          else
            js_args = args.map { |arg| PyCall.ruby_to_js(arg) }
            res = prop.call(:call, @__js_obj__, *js_args)
          end
          PyCall.wrap(res)
        end
      else
        if (args.any? || !kwargs.empty?) && prop.is_a?(JS::Object) && prop[:call].typeof == 'function'
          if !kwargs.empty? && prop[:callKwargs].is_a?(JS::Object) && prop[:callKwargs].typeof == 'function'
            js_positional = args.map { |arg| PyCall.ruby_to_js(arg) }
            js_kwargs = PyCall.ruby_to_js(kwargs)
            res = prop.call(:callKwargs, *js_positional, js_kwargs)
          else
            js_args = args.map { |arg| PyCall.ruby_to_js(arg) }
            res = prop.call(:call, *js_args)
          end
          PyCall.wrap(res)
        else
          PyCall.wrap(prop)
        end
      end
    end

    # Checks whether the wrapped JavaScript object exposes the requested member.
    # @param name [Symbol, String] method or attribute name
    # @param include_private [Boolean] Ruby visibility flag, ignored by this check
    # @return [Boolean] whether the property's JavaScript type is other than undefined
    def respond_to_missing?(name, include_private = false)
      @__js_obj__[name].typeof != 'undefined'
    end

    # Index read: +obj[key]+.
    #
    # @param key [Object]
    # @return [Object, PyCall::PyObject]
    def [](key)
      PyCall.with_error_handling do
        if @__js_obj__[:get].typeof == 'function'
          PyCall.wrap(@__js_obj__.call(:get, PyCall.ruby_to_js(key)))
        else
          PyCall.wrap(@__js_obj__[key])
        end
      end
    end

    # Index write: +obj[key] = val+.
    #
    # @param key [Object]
    # @param val [Object]
    # @return [Object] assigned value
    def []=(key, val)
      PyCall.with_error_handling do
        if @__js_obj__[:set].typeof == 'function'
          @__js_obj__.call(:set, PyCall.ruby_to_js(key), PyCall.ruby_to_js(val))
        else
          JS.global[:Reflect].call(:set, @__js_obj__, key.to_s, PyCall.ruby_to_js(val))
        end
      end
      val
    end

    # Returns the Python object's string representation.
    #
    # @return [String]
    def to_s
      @__js_obj__.call(:toString).to_s
    end

    # Returns a debug representation of the wrapped object.
    #
    # @return [String]
    def inspect
      "#<PyCall::PyObject #{@__js_obj__.call(:toString).to_s}>"
    end
  end
end

module Kernel
  unless method_defined?(:__pycall_lite_original_require__) || private_method_defined?(:__pycall_lite_original_require__)
    alias_method :__pycall_lite_original_require__, :require
  end

  def require(name)
    path = File.path(name)
    key = path.sub(/\.rb\z/, '')
    registry = JS.global[:__pycall_virtual_files__]

    if registry.is_a?(JS::Object) && registry.typeof == 'object' && registry.call(:has, key) == true
      return false if $LOADED_FEATURES.include?(key) || $LOADED_FEATURES.include?("#{key}.rb")

      source = registry.call(:get, key).to_s
      eval(source, TOPLEVEL_BINDING, "#{key}.rb")
      $LOADED_FEATURES << key
      $LOADED_FEATURES << "#{key}.rb"
      true
    else
      __pycall_lite_original_require__(path)
    end
  end

  # Share the virtual loader with Kernel.require and keep bare require private.
  module_function :require
end
