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
});
