// Test cases for ForceScript evaluation. The expected values are the results of running them in Node.js.
// expect: the expected value for cases whose result differs from ECMAScript. { result } or { error: kind }.
const p = (src, inputs = {}, opts = {}) => ({ mode: 'program', src, inputs, ...opts });
const e = (src, inputs = {}, opts = {}) => ({ mode: 'expression', src, inputs, ...opts });

export const evalCases = [
  // Numbers and operators
  p('return 1 + 2 * 3'),
  p('return [7 / 2, 7 % 3, -7 % 3, 2 ** 10, 2 ** -1, (-2) ** 3]'),
  p('return 10 / 4 * 2'),
  p('return 0.1 + 0.2', {}, { expect: { result: 0.3 } }),
  p('return "5" * 2', {}, { expect: { error: 'TypeError' } }),
  p('return null + 1', {}, { expect: { error: 'TypeError' } }),
  p('return 1 < "2"', {}, { expect: { error: 'TypeError' } }),
  p('return ["n" + 1.5, "a" + true, `${null}-${undefined}`]'),
  p('return [1 / 0 === Infinity, -1 / 0 === -Infinity, Number.isNaN(0 / 0), Number.isNaN(Number("abc"))]'),
  p('return [Math.min() === Infinity, Math.max() === -Infinity, NaN === NaN]'),
  p('return [Math.max(1, 5, 3), Math.min(4, 2), Math.round(2.5), Math.round(-2.5), Math.floor(-1.5), Math.ceil(1.2), Math.abs(-3)]'),
  p('return [Math.trunc(4.7), Math.trunc(-4.7), Math.sign(-3), Math.sign(0), Math.sign(2.5), Math.pow(2, 10), Math.pow(2, -1), Math.pow(4, 0.5), Math.pow("3", 2)]'),
  p('return [Math.PI, Math.E, Math.LN2, Math.LN10, Math.LOG2E, Math.LOG10E, Math.SQRT2, Math.SQRT1_2]'),
  p('return [Math.exp(0), Math.log(1), Math.log10(1000), Math.log2(8), Math.log2(1024), Math.cbrt(27), Math.cbrt(-8), Math.hypot(3, 4), Math.hypot(), Math.sin(0), Math.cos(0), Math.atan2(0, 1), Math.expm1(0), Math.log1p(0)]'),
  p('return [Math.exp(1), Math.log(10), Math.sin(1), Math.cos(1), Math.tan(1), Math.asin(0.5), Math.acos(0.5), Math.atan(1), Math.atan2(1, 1), Math.sinh(1), Math.tanh(1)]'),
  p('return [Math.cosh(1), Math.asinh(1), Math.asinh(-2), Math.acosh(2), Math.atanh(0.5), Math.expm1(1e-10), Math.log1p(1e-10), Math.log2(10)].map(x => Math.round(x * 1e12))'),
  p('const show = x => Number.isNaN(x) ? "NaN" : x\nreturn [Math.sqrt(-1), Math.asin(2), Math.acos(-2), Math.acosh(0.5), Math.atanh(2), Math.log(-1), Math.log(0) === -Infinity, Math.atanh(1) === Infinity, Math.atanh(-1) === -Infinity, Math.hypot(Infinity, NaN) === Infinity, Math.hypot(1, NaN), Math.pow(NaN, 0), NaN ** 0, Math.sign(-Infinity), Math.sign(NaN), Math.trunc(-Infinity) === -Infinity, Math.exp(1000) === Infinity].map(show)'),
  p('const r = Math.random()\nreturn [typeof r, r >= 0 && r < 1, typeof Math.PI]'),
  p('return [Number("12.5") + 1, Number(""), Number(" 7 "), Number(true), Number(null)]'),
  p('return [2147483647 + 1, -2147483648 - 1, 46341 * 46341]'),

  // Comparison and kinds
  p('return ["a" < "b", "B" < "a", 2 >= 2, null == undefined, null === undefined, 0 === -0, 1 === 1.0]'),
  p('return [typeof 1, typeof "s", typeof true, typeof null, typeof undefined, typeof {}, typeof [], typeof (() => 1), typeof Math.max, typeof foo]'),
  p('const o = { a: undefined }\nreturn ["a" in o, "b" in o, 0 in [1], "length" in []]'),
  p('return [[] instanceof Array, [] instanceof Object, 1 instanceof Object, new Error("x") instanceof Error]'),
  p('return [!0, !!"x", !null, ![] ]'),

  // Variables and scopes
  p('let x = 1\nx += 2\nx *= 3\nreturn x'),
  p('let i = 1\nconst a = i++\nconst b = ++i\nreturn [a, b, i]'),
  p('{ x\n  let x = 1 }'),
  p('return foo'),
  p('const a = 1\na = 2', {}, { expect: { error: 'SyntaxError' } }),
  p('b = 2', {}, { expect: { error: 'SyntaxError' } }),
  p('let rows = 1\nreturn rows', { rows: [1, 2] }),
  p('const f = () => x\nlet r\ntry { f() } catch (e) { r = e.name }\nlet x = 1\nreturn r'),

  // Control flow
  p('let s = 0\nfor (let i = 0; i < 10; i++) s += i\nreturn s'),
  p('let i = 0, s = 0\nwhile (true) { i++; if (i > 10) break; if (i % 2) continue; s += i }\nreturn s'),
  p('let s = 0\nfor (const x of [1, 2, 3]) s += x\nreturn s'),
  p('const out = []\nfor (const [k, v] of Object.entries({ a: 1, b: 2 })) out.push(k + v)\nreturn out'),
  p('const out = []\nfor (const c of "héllo") out.push(c)\nreturn out'),
  p('const out = []\nfor (const x of [1, 2, 3]) { for (const y of [10, 20]) { if (y === 20) continue; out.push(x * y) } if (x === 2) break }\nreturn out'),
  p('let x\nconst out = []\nfor (x of [1, 2]) out.push(x)\nreturn [out, x]'),
  p('let x = [1]\nfor (let x of x) {}\nreturn 1'),
  p('const a = []\na.push(a)\nreturn a', {}, { expect: { error: 'ResultError' } }),
  p('return 1 ? "a" : "b"'),
  p('if (0) return "a"\nelse if ("") return "b"\nelse return "c"'),
  p('let r = 0\nfor (;;) { r++; if (r === 3) break }\nreturn r'),
  p('const f = x => { switch (x) { case 1: return "one"; case "1": return "string one"; case null: return "null"; default: return "other" } }\nreturn [f(1), f("1"), f(null), f(undefined), f(2)]'),
  p('const out = []\nfor (const x of [1, 2, 3, 4]) { switch (x) { case 1: out.push("a"); case 2: out.push("b"); break; default: out.push("d"); case 4: out.push("e") } }\nreturn out'),
  p('const out = []\nfor (const x of [1, 2, 3]) { switch (x) { case 2: continue; default: out.push(x) } out.push("after") }\nreturn out'),
  p('const log = []\nconst t = v => { log.push(v); return v }\nswitch (t(2)) { case t(1): log.push("one"); break; default: log.push("default"); break; case t(2): log.push("two"); case t(3): log.push("three") }\nreturn log'),
  p('const fs = []\nswitch (1) { case 1: let x = 10; fs.push(() => x); x++ }\nreturn fs[0]()'),
  p('switch (2) { case 1: let x = 1; break; case 2: return x }'),
  p('switch (2) { case 1: let x = 1; break; case 2: x = 5; return x }'),
  p('let r\nswitch (NaN) { case NaN: r = "nan"; break; default: r = "default" }\nreturn r'),
  p('const k = { a: 1 }\nlet r = []\nswitch (k) { case { a: 1 }: r.push("literal"); break; case k: r.push("same") }\nreturn r'),
  p('const f = () => { switch (1) { case 1: try { return "t" } finally { log.push("f") } } }\nconst log = []\nreturn [f(), log]'),

  // Lambdas and closures
  p('const make = () => { let n = 0; return () => ++n }\nconst c = make()\nc(); c()\nreturn c()'),
  p('const fs = []\nfor (let i = 0; i < 3; i++) fs.push(() => i)\nreturn fs.map(f => f())'),
  p('const fs = []\nfor (const x of [1, 2, 3]) fs.push(() => x)\nreturn fs.map(f => f())'),
  p('const fact = n => n <= 1 ? 1 : n * fact(n - 1)\nreturn fact(10)'),
  p('const add = a => b => a + b\nreturn add(2)(3)'),
  p('const f = (a, b) => [a, b]\nreturn [f(1), f(1, 2, 3)]'),
  p('const f = n => f(n + 1)\nreturn f(0)'),
  p('let total = 0\nconst add = x => { total += x }\n[1, 2, 3].forEach(add)\nreturn total'),
  p('return [1, 2, 3].map(String)'),

  // Objects and arrays
  p('const o = { a: 1, b: { c: 2 } }\no.d = 3\nreturn [o.a, o.b.c, o.d, o.e]'),
  p('const a = [1, 2]\nconst o = { x: 1 }\nreturn { arr: [...a, 3], obj: { ...o, y: 2 }, s: [..."ab"] }'),
  p('const k = "key"\nreturn { [k]: 1, [k + 2]: 2, 3: "three" }'),
  p('const name = "n"\nreturn { name }'),
  p('const o = { n: 1 }\no.n += 2\no.n++\n++o.n\nreturn o.n'),
  p('const a = [1, 2]\na[0]++\na[1] *= 10\nreturn a'),
  p('const xs = [10, 20]\nlet i = 0\nxs[i++]++\nreturn [xs, i]'),
  p('const o = { a: null, b: 0, c: 1 }\no.a ??= 5\no.b ||= 6\no.c &&= 7\nreturn o'),
  p('let a = null\na ??= 5\nlet b = 1\nb &&= 2\nlet c = 0\nc ||= 3\nreturn [a, b, c]'),
  p('const o = { a: null, f: null }\nreturn [o.a?.b, o.x?.y.z, o.f?.(), o?.a, [1]?.[0]]'),
  p('const a = []\na[2] = 1\nreturn a'),
  p('const a = [1, 2, 3]\na.length = 1\nreturn a'),
  p('return null.x'),
  p('const u = undefined\nreturn u.x'),
  p('const n = 1\nreturn n()'),

  // Strings
  p('return ["abc".toUpperCase(), "XYZ".toLowerCase(), "  x ".trim(), "ab".padStart(5, "-"), "ab".padEnd(4)]'),
  p('return ["a,b,c".split(","), "abc".split(""), "a-b-c".replaceAll("-", "+"), "a-b".replace("-", "+")]'),
  p('return ["hello".slice(1, 3), "hello".slice(-3), "hello".substring(3, 1), "abc".includes("b"), "abc".indexOf("c"), "abc".startsWith("ab"), "abc".endsWith("bc")]'),
  p('return ["x".length, "abc"[1], "abc"[5]]'),
  p('return "a.b".split(".")'),
  p('const n = 3\nreturn `n=${n} ok ${[1, 2]}`'),

  // Array methods
  p('const xs = [3, 1, 2]\nreturn [xs.map(x => x * 2), xs.filter(x => x > 1), xs.reduce((a, b) => a + b, 0), xs.reduce((a, b) => a * b)]'),
  p('const xs = [1, 2, 3, 4]\nreturn [xs.find(x => x > 2), xs.findIndex(x => x > 2), xs.some(x => x > 3), xs.every(x => x > 0), xs.find(x => x > 9)]'),
  p('return [[1, 2].concat([3], 4), [1, 2, 3].slice(-2), [1, 2, 3].join("-"), [1, [2]].flatMap(x => x), [1, 2].includes(2), [1, 2].indexOf(3)]'),
  p('return [[3, 1, 10, 2].sort((a, b) => a - b), ["b", "a", "c"].sort(), [10, 9, 1].sort()]'),
  p('const a = [1]\nconst n = a.push(2, 3)\nconst last = a.pop()\nreturn [n, last, a]'),
  p('return [Array.isArray([]), Array.isArray("x"), Array.from("abc"), Array.from([1, 2], x => x * 2)]'),
  p('return [Object.keys({ a: 1, b: 2 }), Object.values({ a: 1 }), Object.entries({ a: 1 })]'),
  p('return [String(12), String(null), Boolean(""), Boolean("x"), String([1, [2, 3]])]'),
  p('return [].reduce((a, b) => a + b)'),

  // JSON
  p('return JSON.stringify({ a: [1, "x", null, true], b: undefined, c: () => 1 })'),
  p('return JSON.stringify([undefined, 1])'),
  p('return JSON.parse(\'{"a":[1,2.5,"x"]}\')'),
  p('return JSON.parse("{")'),
  p('return JSON.stringify({ a: 1, b: [1] }, null, 2)'),

  // Exceptions
  p('try { null.x } catch (e) { return e.name }'),
  p('const log = []\nconst f = () => { try { log.push(1); return "r" } finally { log.push(2) } }\nconst r = f()\nreturn [r, log]'),
  p('const log = []\nfor (const x of [1, 2, 3]) { try { if (x === 2) break; log.push(x) } finally { log.push("f" + x) } }\nreturn log'),
  p('const log = []\ntry { try { throw 1 } catch (e) { throw 2 } finally { log.push("f") } } catch (e) { log.push(e) }\nreturn log'),
  p('const f = () => { try { return 1 } finally { return 2 } }\nreturn f()'),
  p('const log = []\nfor (let i = 0; i < 3; i++) { try { if (i === 1) continue; log.push(i) } finally { log.push("f") } }\nreturn log'),
  p('try { throw new RangeError("bad") } catch (e) { return [e.name, e.message, e instanceof RangeError, e instanceof Error, e instanceof TypeError, String(e)] }'),
  p('try { [1].map(x => { throw new Error("in map") }) } catch (e) { return e.message }'),
  p('try { throw { code: 42 } } catch (e) { return e.code }'),
  p('try { throw 1 } catch { return "caught" }'),
  p('const log = []\ntry { log.push("t") } finally { log.push("f") }\nreturn log'),
  p('throw new TypeError("boom")'),
  p('const e = new Error("m")\ne.code = 7\nreturn [e.message, e.code]'),


  // Map and Set
  p('const m = new Map()\nm.set("a", 1).set("b", 2)\nm.set("a", 3)\nreturn [m.size, m.get("a"), m.get("x"), m.has("b"), m.delete("b"), m.has("b"), m.size]'),
  p('const m = new Map([[1, "num"], ["1", "str"], [true, "bool"], [null, "null"], [undefined, "undef"]])\nreturn [m.get(1), m.get("1"), m.get(true), m.get(null), m.get(undefined), m.size]'),
  p('const m = new Map([[NaN, "nan"]])\nreturn [m.get(NaN), new Set([NaN, NaN, 0, -0]).size]'),
  p('const k1 = {}\nconst k2 = {}\nconst m = new Map([[k1, "a"]])\nreturn [m.get(k1), m.get(k2), m.has({})]'),
  p('const m = new Map([["x", 1], ["y", 2]])\nconst out = []\nfor (const [k, v] of m) out.push(k + v)\nreturn [out, [...m.keys()], [...m.values()], [...m.entries()], Array.from(m)]'),
  p('const s = new Set([3, 1, 3, 2, 1])\nreturn [s.size, [...s], s.has(2), s.has(4), Array.from(s.values()), s.add(9) === s]'),
  p('const s = new Set([1, 2])\nconst seen = []\ns.forEach(x => { seen.push(x); if (x === 1) { s.delete(2); s.add(3) } })\nreturn seen'),
  p('const m = new Map([["a", 1], ["b", 2]])\nconst seen = []\nfor (const [k] of m) { seen.push(k); if (k === "a") m.set("c", 3) }\nreturn seen'),
  p('const m = new Map([["a", 1]])\nconst out = []\nm.forEach((v, k, mm) => out.push([k, v, mm === m]))\nreturn out'),
  p('return [typeof new Map(), new Map() instanceof Map, new Set() instanceof Set, new Map() instanceof Set, String(new Map()), String(new Set()), JSON.stringify(new Map([["a", 1]]))]'),
  p('return [new Map(null).size, new Set(undefined).size, new Set("aab").size, Object.keys(new Map([["a", 1]]))]'),
  p('const m = new Map([["a", 1]])\nm.clear()\nreturn [m.size, m.get("a")]'),
  p('return Map()'),
  p('return [...new Set(["b", "a", "b"])].sort()'),
  // sort with a comparator (a merge sort run in a dedicated iteration frame)
  p('const rows = [5, 3, 5, 1, 3, 9, 1, 5, 2, 8, 3, 7, 0, 5, 6, 4, 2, 9, 1, 3, 8].map((k, id) => ({ k, id }))\nreturn rows.sort((a, b) => a.k - b.k).map(r => r.k + ":" + r.id)'),
  p('const a = [3, undefined, 1, undefined, 2]\nconst seen = []\nconst r = a.sort((x, y) => { seen.push(x === undefined || y === undefined); return x - y })\nreturn [r === a, a, seen.includes(true)]'),
  p('return [[].sort((a, b) => a - b), [1].sort((a, b) => a - b), [3, 1, 2].sort(() => NaN), [3, 1, 2].sort((a, b) => b - a), ["b", "c", "a"].sort((a, b) => a < b ? -1 : a > b ? 1 : 0)]'),
  p('try {\n  [2, 1].sort(() => { throw new Error("cmp") })\n} catch (e) {\n  return e.message\n}'),
  p('const groups = [[3, 1], [2, 2, 1]]\nreturn groups.map(g => g.sort((a, b) => a - b)).sort((a, b) => a.length - b.length || a[0] - b[0])'),
  p('const a = [0.5, -1.5, 2.25, -0.75]\nreturn a.sort((x, y) => x - y)'),
  // The path that moves to the next element with the callback frame still pushed (map, filter, reduce, forEach)
  p('return [1, 2, 3].map((x, i, arr, extra) => { const before = extra; extra = x * 10; return [before, extra, i, arr.length] })'),
  p('return [1, 2, 3].reduce((acc, x, i, arr, extra) => { const seen = extra; extra = 1; return acc + (seen === undefined ? x : 100) }, 0)'),
  p('const a = [1, 2, 3, 4, 5]\nconst seen = []\na.forEach((x) => { seen.push(x); if (x === 2) a.length = 3 })\nreturn [seen, a.map(x => { if (x === 1) a.pop(); return x * 2 }), a]'),
  p('return [[1, 2], [3, 4, 5]].map(row => row.filter(x => x % 2 === 1).map(x => [1, 2].reduce((s, y) => s + x * y, 0)))'),
  p('const out = []\ntry {\n  [1, 2, 3].map(x => { if (x === 2) throw new Error("at " + x); out.push(x); return x })\n} catch (e) {\n  out.push(e.message)\n}\nreturn [out, [4, 5].map(x => x + 1)]'),
  p('const r = [3, 0, "", null, "a", 1].filter(x => x)\nconst fs = [1, 2, 3].map(x => () => x * 2)\nreturn [r, fs.map(f => f())]'),
  p('const r = [1, 2, 3].map(x => { for (const y of [x]) { if (y === 2) return "two" } return x })\nreturn r'),
  // Fast paths for builtin methods with a fixed argument count (Map get and set, string slice, String)
  p('const m = new Map()\nconst k = {}\nm.set(k, 1).set("1", 2).set(1, 3).set(NaN, 4)\nreturn [m.get(k), m.get({}), m.get("1"), m.get(1), m.get(NaN), m.get("x"), m.size, m.get()]'),
  p('const s = "abcdefg"\nreturn [s.slice(0, 7), s.slice(-3, -1), s.slice(5, 2), s.slice(2, 100), s.slice(-100, 2), s.slice(1.5, 3), s.slice(2), "".slice(0, 1)]'),
  p('return [String(1), String(null), String(undefined), String([1, [2, 3]]), String({}), String(true), String(), String(1, 2)]'),
  p('const date = { a: 1 }\nreturn [date.a < 2 && "lt", 0 && "x", "" || "fallback", null ?? "n"]'),

  // Host inputs
  p('return rows.filter(r => r.amount > threshold).map(r => r.name)', {
    rows: [{ name: 'a', amount: 5 }, { name: 'b', amount: 15 }],
    threshold: 10,
  }),
  p('return typeof missing'),

  // Expression mode
  e('rec.Amount > 1000', { rec: { Amount: 1500 } }),
  e('{ Name: rec.Name, Total: rec.Amount * rate }', { rec: { Name: 'X', Amount: 100 }, rate: 2 }),
  e('`${rec.FirstName} ${rec.LastName}`', { rec: { FirstName: 'Ada', LastName: 'L' } }),
  e('rows.map(r => r.v).reduce((a, b) => a + b, 0)', { rows: [{ v: 1 }, { v: 2 }] }),
  e('rows.filter(r => { const ok = r.v > 1; return ok }).length', { rows: [{ v: 1 }, { v: 2 }] }),
];
