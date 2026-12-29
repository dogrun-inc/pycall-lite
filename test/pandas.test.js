import { before, describe, it } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs/promises";
import { DefaultRubyVM } from "@ruby/wasm-wasi/dist/node";
import { loadPyodide } from "pyodide";
import { setupPyCall } from "../dist/index.js";

describe("pandas Ruby interface", () => {
  let vm;

  before(async () => {
    const pyodide = await loadPyodide();
    await pyodide.loadPackage("pandas");
    const wasm = await fs.readFile("node_modules/@ruby/3.3-wasm-wasi/dist/ruby+stdlib.wasm");
    ({ vm } = await DefaultRubyVM(await WebAssembly.compile(wasm)));
    setupPyCall(vm, pyodide);
    pyodide.FS.writeFile("/pandas-test.csv", "team,score\nred,2\nred,4\nblue,8\n");
    assert.equal(vm.eval('require "pandas"').toString(), "true");
  });

  function assertRuby(code) {
    assert.equal(vm.eval(code).toString(), "true");
  }

  it("reads and writes pandas options and applies display settings to DataFrame output", () => {
    assertRuby(`
      options = Pandas.options
      display = options.display
      frame = Pandas::DataFrame.new({score: [1, 2, 3, 4]})
      original = display.max_rows

      begin
        display.max_rows = 2
        truncated = Pandas.get_option("display.max_rows") == 2 && frame.to_s.include?("...")

        Pandas.set_option("display.max_rows", nil)
        unlimited = display.max_rows.nil? && !frame.to_s.include?("...")

        Pandas.reset_option("display.max_rows")
        options.equal?(Pandas.options) && display.respond_to?(:max_rows=) &&
          truncated && unlimited && display.max_rows.is_a?(Integer) && frame.shape[0] == 4
      ensure
        display.max_rows = original
      end
    `);
  });

  it("reads deeply nested options and preserves callable option values", () => {
    assertRuby(`
      display = Pandas.options.display
      html = display.html
      original_border = html.border
      original_format = display.float_format

      begin
        html.border = original_border + 1
        display.float_format = PyCall.import_module("math").floor
        Pandas.get_option("display.html.border") == original_border + 1 &&
          display.float_format.call(2.5) == 2
      ensure
        html.border = original_border
        display.float_format = original_format
      end
    `);
  });

  it("surfaces pandas validation errors without changing the option", () => {
    assertRuby(`
      display = Pandas.options.display
      previous = display.max_rows
      invalid_value = begin
        display.max_rows = "invalid"
        false
      rescue PyCall::PythonError => error
        error.message.include?("ValueError")
      end

      unknown_option = begin
        display.unknown_setting = 2
        false
      rescue PyCall::PythonError => error
        error.message.include?("OptionError")
      end

      invalid_value && unknown_option && display.max_rows == previous
    `);
  });

  it("loads CSV with keyword arguments and returns typed GroupBy and aggregation results", () => {
    assertRuby(`
      df = Pandas.read_csv("/pandas-test.csv", usecols: [:team, :score])
      groups = df.groupby(:team)
      score_groups = groups[:score]
      stats = score_groups.describe
      df.is_a?(Pandas::DataFrame) &&
        groups.is_a?(Pandas::DataFrameGroupBy) &&
        score_groups.is_a?(Pandas::SeriesGroupBy) &&
        stats.is_a?(Pandas::DataFrame) &&
        stats.loc[:red, :mean] == 3.0 &&
        groups.sum.loc[:blue, :score] == 8 &&
        df.columns.to_a == ["team", "score"]
    `);
  });

  it("constructs frames and series from arrays, hashes and existing pandas objects", () => {
    assertRuby(`
      frame = Pandas::DataFrame.new(data: {7 => [2, 4], score: [3, 6]}, index: [:a, :b])
      rows = Pandas::DataFrame.new([{name: "a", score: 1}, {name: "b", score: 2}])
      vector = Pandas::Series.new({a: 7, b: 9}, name: :points)
      copy = Pandas::DataFrame.new(frame)
      frame.columns.to_a == [7, "score"] &&
        frame[7].to_a == [2, 4] &&
        rows[:name].to_a == ["a", "b"] &&
        vector.index.to_a == ["a", "b"] && vector.name == "points" &&
        copy[:score].to_a == [3, 6] &&
        PyCall.import_module("pandas").DataFrame.new([[1]]).is_a?(Pandas::DataFrame)
    `);
  });

  it("selects and updates columns and rows with labels, positions, arrays and ranges", () => {
    assertRuby(`
      frame = Pandas::DataFrame.new([[1, 2], [3, 4], [5, 6]],
                                    index: [:a, :b, :c], columns: [:x, :y])
      labels = frame.loc
      positions = frame.iloc
      selected = frame[[:y, :x]]
      reordered = labels[[:c, :a], [:y, :x]]
      tail = positions[1..-1, 0]
      label_slice = labels["b".."c", :x]
      frame[:z] = [7, 8, 9]
      frame.loc[:b, :y] = 40
      positions[0, 0] = 10
      vector = Pandas::Series.new([10, 20, 30], index: [:a, :b, :c])
      vector[[:a, :c]] = [100, 300]
      labels.is_a?(Pandas::LocIndexer) && positions.is_a?(Pandas::IlocIndexer) &&
        selected.columns.to_a == ["y", "x"] &&
        reordered.iloc[0].to_a == [6, 5] &&
        tail.to_a == [3, 5] && label_slice.to_a == [3, 5] &&
        positions[0...2, 2].to_a == [7, 8] &&
        positions[1, [1, 0]].is_a?(Pandas::Series) &&
        frame[:y].to_a == [2, 40, 6] && frame[:x].to_a == [10, 3, 5] &&
        vector["b"..."c"].to_a == [20, 300]
    `);
  });

  it("converts Series and Index values to Ruby arrays after pandas operations", () => {
    assertRuby(`
      series = Pandas::Series.new([1, nil, 3], index: [:x, :y, :z])
      filtered = series.dropna
      index = Pandas::Index.new([3, 2, 2])
      range = Pandas::DataFrame.new([[1], [2]]).index
      multi = Pandas::DataFrame.new({x: [1, 2], y: ["a", "b"]}).set_index([:x, :y]).index
      dates = Pandas.date_range("2026-01-01", periods: 2)
      filtered.is_a?(Pandas::Series) && filtered.to_a.eql?([1.0, 3.0]) &&
        filtered.length == 2 && filtered.unique? && filtered.monotonic_increasing? &&
        index.is_a?(Pandas::Index) && index.to_a == [3, 2, 2] &&
        index.length == 3 && !index.unique? && index.monotonic_decreasing? &&
        range.is_a?(Pandas::Index) && range.to_a == [0, 1] &&
        multi.is_a?(Pandas::MultiIndex) && multi.to_a == [[1, "a"], [2, "b"]] &&
        dates.is_a?(Pandas::DatetimeIndex) && dates.to_a.first.to_s.start_with?("2026-01-01")
    `);
  });

  it("reports Python indexing errors as PyCall::PythonError", () => {
    assertRuby(`
      begin
        Pandas::Series.new([1]).iloc[9]
        false
      rescue PyCall::PythonError => error
        error.message.include?("IndexError")
      end
    `);
  });

  it("dispatches attribute setters without treating unsupported operators as setters", () => {
    assertRuby(`
      series = Pandas::Series.new([1, 2])
      assigned = series.public_send(:name=, :points)
      groups = Pandas::DataFrame.new({team: ["red"], score: [2]}).groupby(:team)
      builtins = PyCall.import_module("builtins")

      operators_rejected = { :>= => ">", :<= => "<" }.all? do |operator, attribute|
        begin
          groups.public_send(operator, 2)
          false
        rescue PyCall::PythonError => error
          error.message.include?("AttributeError") && !builtins.hasattr(groups, attribute)
        end
      end

      assigned.equal?(:points) && series.name == "points" && operators_rejected
    `);
  });

  it("returns boolean Series for all six element-wise comparison operators", () => {
    assertRuby(`
      series = Pandas::Series.new([1, 2, 3], index: [:a, :b, :c])
      expected = {
        :== => [false, true, false], :!= => [true, false, true],
        :< => [true, false, false], :<= => [true, true, false],
        :> => [false, false, true], :>= => [false, true, true]
      }

      expected.all? do |operator, values|
        mask = series.public_send(operator, 2)
        mask.is_a?(Pandas::Series) && mask.to_a == values && mask.index.to_a == ["a", "b", "c"]
      end && (series == [1, 0, 3]).to_a == [true, false, true]
    `);
  });

  it("filters DataFrame rows with a comparison mask and compares frames by label", () => {
    assertRuby(`
      frame = Pandas::DataFrame.new({score: [1, 3]}, index: [:a, :b])
      other = Pandas::DataFrame.new({score: [1, 2]}, index: [:a, :b])
      mask = frame[:score] >= 2
      comparison = frame > other
      comparison.is_a?(Pandas::DataFrame) && comparison[:score].to_a == [false, true] &&
        frame.loc[mask, :score].to_a == [3] &&
        frame[mask].index.to_a == ["b"] &&
        frame.equals(frame.copy).equal?(true)
    `);
  });

  it("returns a NumPy boolean array for Index comparisons", () => {
    assertRuby(`
      index = Pandas::Index.new([3, 1, 4])
      mask = index <= 3
      mask.is_a?(Numpy::NDArray) && mask.to_a == [true, true, false]
    `);
  });

  it("preserves pandas comparison errors for Series with mismatched labels", () => {
    assertRuby(`
      left = Pandas::Series.new([1], index: [:a])
      right = Pandas::Series.new([1], index: [:b])
      begin
        left == right
        false
      rescue PyCall::PythonError => error
        error.message.include?("ValueError") && error.message.include?("identically-labeled")
      end
    `);
  });
});
