# pycall-lite (日本語ドキュメント)

`pycall-lite` は、Ruby から Python を呼ぶ `PyCall` ライクなインターフェースを、Ruby.wasm + Pyodide 環境向けに実装したライブラリです。

目標は「`pycall.rb` に近い書き味」で、以下のようなコードをブラウザ/Node.js で使えることです。

```ruby
require "pycall"
math = PyCall.import_module("math")
math.sin(math.pi / 4)
```

v0.2.0 では [numpy.rb](https://github.com/red-data-tools/numpy.rb) を参考にした NumPy インターフェースを追加しました。
ndarray のラッパー、dtype に応じたスカラー変換、Ruby 配列への変換など、以下に示す主要な操作に対応します。
（numpy.rb gem との完全互換を保証するものではありません。）

---

## 動作環境

### ブラウザ

- ES Modules が使えるモダンブラウザ
- WebAssembly 対応
- `SharedArrayBuffer` まわりは実行構成に依存 (必要に応じて COOP/COEP 設定)

推奨依存バージョン:
- `@ruby/wasm-wasi`: `^2.9.3-2.9.4`
- `@ruby/3.3-wasm-wasi`: `^2.9.3-2.9.4`
- `pyodide`: `314.0.2`

### Node.js

- Node.js 18 以上 (ESM)

推奨依存バージョン:
- `@ruby/wasm-wasi`: `^2.9.3-2.9.4`
- `@ruby/3.3-wasm-wasi`: `^2.9.3-2.9.4`
- `pyodide`: `314.0.2`

---

## インストール

### ブラウザ (CDN)

`pycall-lite` は unpkg/jsDelivr から参照できます。

- `https://cdn.jsdelivr.net/npm/pycall-lite@0.2.0/dist/index.js`
- `https://unpkg.com/pycall-lite@0.2.0/dist/index.js`

jsDelivr から参照する場合、以下のように HTML に書きます。
各ライブラリのバージョンは適宜調整してください。

```html
<script type="importmap">
{
  "imports": {
    "pycall-lite": "https://cdn.jsdelivr.net/npm/pycall-lite@0.2.0/dist/index.js",
    "@ruby/wasm-wasi/dist/esm/browser.js": "https://cdn.jsdelivr.net/npm/@ruby/wasm-wasi@2.9.3-2.9.4/dist/esm/browser.js",
    "@bjorn3/browser_wasi_shim": "https://cdn.jsdelivr.net/npm/@bjorn3/browser_wasi_shim@0.4.2/dist/index.js",
    "pyodide": "https://cdn.jsdelivr.net/npm/pyodide@314.0.2/pyodide.mjs"
  }
}
</script>
```

### Node.js / Bundler (Vite, Webpack, etc.)

```bash
npm install pycall-lite
```

---

## クイックスタート

### ブラウザ (ローカル配布 / node_modules 参照)

```html
<script type="module">
  import { DefaultRubyVM } from "./node_modules/@ruby/wasm-wasi/dist/esm/browser.js";
  import { loadPyodide } from "./node_modules/pyodide/pyodide.mjs";
  import { setupPyCall } from "./node_modules/pycall-lite/dist/index.js";

  const pyodide = await loadPyodide({
    indexURL: new URL("./node_modules/pyodide/", import.meta.url).href,
  });

  const wasmUrl = new URL("./node_modules/@ruby/3.3-wasm-wasi/dist/ruby+stdlib.wasm", import.meta.url);
  const wasmBinary = await fetch(wasmUrl).then((r) => r.arrayBuffer());
  const rubyModule = await WebAssembly.compile(wasmBinary);
  const { vm } = await DefaultRubyVM(rubyModule);

  setupPyCall(vm, pyodide);

  vm.eval(`
    require "pycall"
    math = PyCall.import_module("math")
    JS.global[:browser_result] = math.sin(math.pi / 2)
  `);

  console.log(globalThis.browser_result); // => 1
</script>
```

➤最小構成イメージですので、実際の import パスはプロジェクト構成に合わせて調整してください。

### ブラウザ (CDN)

```html
<script type="importmap">
{
  "imports": {
    "pycall-lite": "https://cdn.jsdelivr.net/npm/pycall-lite@0.2.0/dist/index.js",
    "@ruby/wasm-wasi/dist/esm/browser.js": "https://cdn.jsdelivr.net/npm/@ruby/wasm-wasi@2.9.3-2.9.4/dist/esm/browser.js",
    "@bjorn3/browser_wasi_shim": "https://cdn.jsdelivr.net/npm/@bjorn3/browser_wasi_shim@0.4.2/dist/index.js",
    "pyodide": "https://cdn.jsdelivr.net/npm/pyodide@314.0.2/pyodide.mjs"
  }
}
</script>

<script type="module">
  import { DefaultRubyVM } from "@ruby/wasm-wasi/dist/esm/browser.js";
  import { loadPyodide } from "pyodide";
  import { setupPyCall } from "pycall-lite";

  const pyodide = await loadPyodide({
    indexURL: "https://cdn.jsdelivr.net/npm/pyodide@314.0.2/",
  });

  const wasmUrl = "https://cdn.jsdelivr.net/npm/@ruby/3.3-wasm-wasi@2.9.3-2.9.4/dist/ruby+stdlib.wasm";
  const wasmBinary = await fetch(wasmUrl).then((r) => r.arrayBuffer());
  const rubyModule = await WebAssembly.compile(wasmBinary);
  const { vm } = await DefaultRubyVM(rubyModule);

  setupPyCall(vm, pyodide);

  vm.eval(`
    require "pycall"
    math = PyCall.import_module("math")
    JS.global[:browser_result] = math.sin(math.pi / 2)
  `);

  console.log(globalThis.browser_result); // => 1
</script>
```

### Node.js

```js
import fs from "node:fs/promises";
import path from "node:path";
import { DefaultRubyVM } from "@ruby/wasm-wasi/dist/node";
import { loadPyodide } from "pyodide";
import { setupPyCall } from "pycall-lite";

async function main() {
  const pyodide = await loadPyodide();

  const wasmPath = path.resolve("node_modules/@ruby/3.3-wasm-wasi/dist/ruby+stdlib.wasm");
  const binary = await fs.readFile(wasmPath);
  const wasmModule = await WebAssembly.compile(binary);
  const { vm } = await DefaultRubyVM(wasmModule);

  setupPyCall(vm, pyodide);

  vm.eval(`
    require "pycall"
    math = PyCall.import_module(:math)
    JS.global[:result] = math.sin(math.pi / 2)
  `);

  console.log(globalThis.result); // => 1
}

main().catch(console.error);
```

---

## 使い方

この章は `pycall.rb` の README の使い方を参考に、 `pycall-lite` での対応を示します。

### 1. モジュールの読み込み

```ruby
require "pycall"
math = PyCall.import_module("math")
math.sin(math.pi / 4)
```

### 2. コンストラクタ呼び出し

Python の `ClassName(x, y, z)` は、`pycall-lite` では `ClassName.new(x, y, z)` で呼びます。

```ruby
types = PyCall.import_module(:types)
ns = types.SimpleNamespace.new
ns.value = 10
```

### 3. callable オブジェクト呼び出し

`pycall-lite` では callable オブジェクトを `obj.call(...)` で呼びます。

```ruby
fn = PyCall.import_module("__main__").some_callable
fn.call(1, 2)
```

### 4. callable 属性の呼び出し

Python の `obj.meth(x, y)` に相当する呼び出しは、そのまま Ruby 側で `obj.meth(x, y)` と書けます。

```ruby
obj.meth(1, 2)
```

また `pycall-lite` では、引数なしの `obj.meth` は「呼び出し」ではなく属性取得として扱われます。

### 5. 属性参照・代入

```ruby
box = PyCall.import_module("__main__").box
box.value        # 読み取り
box.value = 100  # 書き込み
```

### 6. インデックスアクセス

```ruby
d = PyCall.import_module(:json).loads('{"a": 1}')
d["a"]   # => 1
d["b"] = 2
```

### 7. `pyimport` / `pyfrom`

```ruby
require "pycall/import"

module M
  include PyCall::Import

  pyimport :math
  pyimport :json, as: :py_json
  pyfrom :math, import: [:cos, [:sin, :sin_alias]]
end

M.math.sin(0)      # => 0
M.cos(0)           # => 1
M.sin_alias(0)     # => 0
M.py_json.dumps({a: 1})
```

### 8. Ruby -> Python の型変換

主な変換:

- `Integer` -> JS の安全整数範囲内は Number、範囲外は BigInt（整数の精度を保持）
- `Complex` -> Python complex（成分の精度は Python の浮動小数点精度に従う）
- `Symbol` -> `String`
- 位置引数の `Hash` -> JS Object（Python 側ではプロキシとして扱われ、ネイティブの dict にはならない）
- `Array` -> JS Array
- `Proc` -> Python から呼び出せる JS callable

例:

```ruby
payload = { key: [1, :two, true, nil] }
converted = PyCall.ruby_to_js(payload)
```

Python の整数が JS BigInt として返る場合は、精度を失わず Ruby の Integer に変換します。
Python complex と対応する NumPy の数値・真偽値スカラーも Ruby の値に変換します。
NaN・正負の Infinity・負のゼロは Float として保持します。

### 9. キーワード引数

Ruby のキーワード引数は位置引数と区別して、callable、コンストラクタ、import ヘルパー、NumPy に転送します。

```ruby
types = PyCall.import_module(:types)
ns = types.SimpleNamespace.new(answer: 42)
ns.answer # => 42
```

`fn.call({key: 1})` は位置引数の JS オブジェクトを、`fn.call(key: 1)` は Python のキーワード引数を渡します。
Hash をキーワード引数として渡す場合は `**options` を使います。

---

## pycall.rb との主な差分

- ネイティブの CPython 共有ライブラリではなく、Pyodide (WebAssembly) 内の Python を使います。
- Python callable の呼び出し記法は `obj.(...)` ではなく `obj.call(...)` が中心です。
- 位置引数の Hash は、Python のネイティブな dict ではなく JS オブジェクトとして渡します。
- `without_gvl` や Python 実行ファイル選択 (`PYTHON` 環境変数) は対象外です。

---

## エラーハンドリング

Python 側で発生した例外は、境界（`PyCall.import_module`、`PyObject#call`、動的メソッド呼び出し、`[]`/`[]=`）を越える際に自動的に `PyCall::PythonError` へ変換されます。

```ruby
require "pycall"

math = PyCall.import_module(:math)

begin
  math.sqrt(-1)
rescue PyCall::PythonError => e
  e.message          # => "ValueError: expected a nonnegative input, got -1.0\n" などの整形済みメッセージ
  e.type             # => Python 例外クラス (ValueError など)
  e.value            # => Python 例外インスタンス
  e.traceback        # => Python の traceback オブジェクト
  e.original_error   # => 変換前の元エラー
end
```

`PyCall::PythonError` ではない Ruby 由来のエラー（`raise "boom"` など）はそのまま再送出され、バックトレースも保持されます。

---

## 接続の有効範囲

Ruby VM の接続先は、最初に指定した Pyodide インスタンスに固定されます。同じ組み合わせでの
`setupPyCall` の再実行は可能です。同じ VM に別の Pyodide インスタンスを指定すると、接続を変更する前に
Error を送出します。別の Pyodide を使う場合は、新しい Ruby VM を作成してください。
異なる VM と Pyodide の組み合わせは併存できます。

## NumPy（v0.2.0）

### 準備と基本操作

クイックスタートの手順で `vm` と `pyodide` を作成し、埋め込みの Ruby ラッパーを require する前に
Python の NumPy パッケージを読み込みます。Ruby の `numpy` gem を別途インストールする必要はありません。

```js
await pyodide.loadPackage("numpy");
setupPyCall(vm, pyodide);
vm.eval(`
  require "numpy"
  a = Numpy.asarray([[1, 2], [3, 4]], dtype: :float64)
  JS.global[:numpyResult] = a[1, 0]
`);
console.log(globalThis.numpyResult); // => 3
```

```ruby
require "numpy"

a = Numpy.asarray([[1, 2], [3, 4]], dtype: :float64)
a.is_a?(Numpy::NDArray)          # => true
a[1, 0]                        # => 3.0
a[-1, -1]                      # => 4.0
a.to_a                         # => [[1.0, 2.0], [3.0, 4.0]]
Numpy.mean(a)                  # => 2.5
Numpy.mean(a, axis: 0).to_a      # => [2.0, 3.0]
Numpy.mean(a, dtype: :int32)     # => 2
Numpy.asscalar(Numpy.asarray([1], dtype: Numpy.float32)) # => 1.0
Numpy.zeros(shape: [2]).to_a     # => [0.0, 0.0]
Numpy::VERSION                  # Python NumPy のバージョン
```

その他の属性や関数は Python NumPy に委譲します。引数なしの関数は `a.tolist.call` のように `.call` で呼び出します。
不正な ndarray の添字は `PyCall::PythonError` になります。
Ruby の Range によるスライスや、numpy.rb の全 API との互換は保証していません。

### 配列の変換

Ruby の `require "numpy"` より先に、`await pyodide.loadPackage("numpy")` で NumPy を読み込んでください。
`Numpy::NDArray#to_a` は Python NumPy の `tolist()` に合わせ、1次元以上の配列では Ruby の配列（多次元なら入れ子）を返し、
0次元配列（形状 `()`）ではスカラー値を返します。一般的な Ruby の `to_a` と異なり、戻り値は常に Array とは限りません。
浮動小数点 dtype の値は Ruby の Float として保持します。

```ruby
require "numpy"

Numpy.asarray(1).to_a                      # => 1
Numpy.asarray(1, dtype: :float64).to_a     # => 1.0
Numpy.asarray([1]).to_a                    # => [1]
Numpy.asarray([[1, 2]]).to_a               # => [[1, 2]]
```

### 互換性の注意点

- 数値型が重要な場合は dtype を指定してください。Ruby の `1.0` は JS Number の `1` になるため、
  `Numpy.asarray([1.0])` は整数 dtype と推定される場合があります。Float を保持するには `dtype: :float64` を指定します。
- `Numpy.float64.call(2)` は、ラッパーが dtype を確認する前に Pyodide が JS Number に変換するため、
  Ruby の Integer になる場合があります。ndarray の添字アクセス、`asscalar`、`mean`、`to_a` では Float の補正を行います。
- `to_narray` が必要とするネイティブ拡張 `numo/narray` は同梱されておらず、この WebAssembly 構成では提供していません。
  依存ライブラリが読み込めない場合はエラーになります。Ruby の値への変換には `to_a` を使ってください。

## pandas

Pyodide の pandas パッケージを読み込むと、組み込みの `require "pandas"` で
[pandas.rb](https://github.com/red-data-tools/pandas.rb) と同じ書き方で表を操作できます。

```javascript
await pyodide.loadPackage("pandas");
setupPyCall(vm, pyodide);
pyodide.FS.writeFile("/scores.csv", "team,score\nred,2\nred,4\nblue,8\n");
vm.eval(`
  require "pandas"
  df = Pandas.read_csv("/scores.csv")
  stats = df.groupby(:team)[:score].describe
  puts stats.loc[:red, :mean]  # => 3
`);
```

```ruby
df = Pandas::DataFrame.new({team: ["red", "blue"], score: [2, 8]})
df[[:score, :team]]             # => Pandas::DataFrame
df.loc[0, :score] = 4           # 元の DataFrame を直接更新
df.iloc[0..1, 1].to_a           # => [4, 8]
df.index.to_a                   # => [0, 1]
Pandas::Series.new([2, 8]).to_a  # => [2, 8]
```

CSV のパスは Pyodide のファイルシステム上のパスです。
`loc` はラベル、`iloc` は位置で指定します。ラベル範囲は pandas と同じく終点を含みます。
位置範囲は Ruby と同じく `..` で終点を含み、`...` で除きます。
pandas 3 の挙動に従い、行を整数位置で選ぶ `df.iloc[0, [1, 0]]` は Series を返します。
`Pandas::VERSION` は読み込んだ Python pandas のバージョンです。

`==`、`!=`、`<`、`<=`、`>`、`>=` は、左辺の pandas オブジェクトを要素ごとに比較します。
DataFrame と Series の結果は元と同じ型です。通常の整数 Index では `Numpy::NDArray` を返します。
DataFrame や Series 全体が等しいかを単一の真偽値で確認するには `equals` を使います。

```ruby
mask = df[:score] >= 8
mask.to_a                      # => [false, true]
df.loc[mask, :team].to_a        # => ["blue"]
df.equals(df.copy)             # => true
```

### pandas の設定

`Pandas.options` から、`display.max_rows` などの設定を読み書きできます。
変更は同じ Pyodide インタープリター内の pandas に反映されます。

```ruby
Pandas.options.display.max_rows = 20
Pandas.get_option("display.max_rows")       # => 20
Pandas.set_option("display.max_rows", nil)  # 表示行数の上限を解除
Pandas.reset_option("display.max_rows")     # pandas の既定値に戻す
```

## テスト

JavaScript 側:

```bash
npm run test:npm
```

Ruby 視点 (RSpec):

```bash
npm run test:rspec
```

全体:

```bash
npm test
```

---

## 制約 / 注意点

- Ruby.wasm と Pyodide の制約をそのまま受けます。
- Python の全機能・全型の完全互換を保証するものではありません。
- 環境差 (ブラウザ / Node.js, バージョン差) により挙動差が出る可能性があります。

---

## ライセンス

MIT
