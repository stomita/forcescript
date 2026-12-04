# The ForceScript language

ForceScript scripts are written in a subset of JavaScript. This document describes what a script can use and where the
results differ from JavaScript (ECMAScript). How a host runs scripts is described in [Host API](host-api.md), and how
much a run may use in [Quota](quota.md).

The aim is that people and AI models can write scripts with the JavaScript they already know. Where JavaScript behaves in
a way that is costly to reproduce in Apex or that often causes mistakes in data processing, ForceScript raises an error
instead of guessing (for example, `"5" * 2` is a `TypeError`). Behaviors that ForceScript shares with JavaScript are
checked against Node.js by the test suite.

## Programs and expressions

A host runs source code in one of two modes.

- Program mode: the source is the body of a function. It can declare variables and functions, use statements, and
  `return` a result. Without `return`, the result is `undefined`.
- Expression mode: the source is a single expression, such as `rec.Amount * rate` or
  `{ Name: rec.Name, Total: rec.Amount * rate }`. Statements, a trailing semicolon and several expressions are syntax
  errors. A leading `{` starts an object literal. This mode is meant for mappings, conditions and formulas.

## Names

A name is looked up in this order:

1. Declarations in the script (`let`, `const`, `function`, parameters, `catch` variables).
2. Builtin names (see [Builtins](#builtins)).
3. Names the host provides: inputs, external functions, and defined values. A runtime also provides `SObject`,
   `isRecord` and `sobjectType` unless the host leaves out its default plugin (see [Records](#records)).

Reading a name that none of these provide is a `ReferenceError` (`typeof name` gives `"undefined"`). There is no global
object (`globalThis` is not defined).

Only variables declared with `let` in the script, function declarations, parameters and `catch` variables can be
assigned. Assigning to a `const`, a builtin name or a name the host provides is a compile error.

## Syntax

### Statements

`let`, `const`, `if`/`else`, `while`, `do`...`while`, `for (;;)`, `for`...`of`, `switch`, `break`, `continue`,
`return`, blocks, `try`/`catch`/`finally` (the `catch` binding can be omitted), `throw`, function declarations and
expression statements.

- `let` and `const` are block scoped, as in JavaScript. Using a variable before its declaration is a `ReferenceError`.
  `for (let ...)` and `for (const x of ...)` create a new variable for each iteration.
- `switch` compares with `===`, falls through without `break`, and accepts `default` anywhere.
- `for`...`of` iterates arrays, strings (by code point), `Map` (as `[key, value]` pairs) and `Set`.

### Expressions

- Assignment: `=`, the compound assignments (`+=`, `**=` and so on), `??=`, `||=`, `&&=`.
- The operators in [Operators](#operators).
- Property access: `.`, `[]` and optional chaining `?.` (including `f?.()` and `o?.[k]`).
- Calls, `new`, spread in arrays, objects and arguments, template literals, array and object literals (including
  shorthand properties, computed keys and method shorthand).
- Number literals: decimal, fractions, exponents, hexadecimal (`0x`), octal (`0o`), binary (`0b`) and the separator
  `_` (`1_000`). String literals with `'...'` or `"..."` and the usual escapes.
- `delete obj.key` and `delete obj[key]` remove a property of a plain object. On an array, the element becomes
  `undefined` and the length does not change.

### Functions

- Arrow functions (`x => x * 2`, `(a, b) => { ... }`), function declarations and function expressions all behave like
  arrow functions: there is no `this` and no `arguments`, and calling one with `new` is a `TypeError`. Function
  declarations are hoisted to the start of their block. The name of a named function expression is visible only inside
  it.
- Parameters can have default values (`(x, y = 1) =>`) and a rest parameter (`(...args) =>`).
- Builtin functions, constructors and external functions are values like any other function. They can be stored in
  variables and passed to array methods (`xs.map(String)`).

### Destructuring

Destructuring is available in `let` and `const` declarations, parameters, `for`...`of` variables and `catch`
variables. It supports array and object patterns, nesting, default values (used when the value is `undefined`), holes
(`[a, , b]`), rest elements (`[a, ...rest]`, `{ a, ...others }`) and computed keys. Array patterns accept any iterable
value. Destructuring `null` or `undefined` is a `TypeError`. Assignment without a declaration (`[a, b] = [b, a]`) is not
supported.

### Semicolons

Semicolons at the end of statements are optional and follow JavaScript's automatic insertion rules, with one exception:
when a line starts with `(`, `[` or a template literal and the previous statement could end before it, the parser
reports a syntax error and asks for a semicolon. JavaScript would continue the previous expression, which is rarely what
was meant.

### Not supported

These are syntax errors: `class`, `this`, `var`, `with`, `void`, the comma operator, labeled statements, `for`...`in`,
tagged templates, BigInt literals, bitwise operators, `async` and `await`, generators, getters and setters, and
destructuring assignment without a declaration.

## Values

| Type | Values |
|---|---|
| number | Numbers are decimal (see [Numbers](#numbers)), plus `Infinity`, `-Infinity` and `NaN` |
| string | Strings, measured and indexed in UTF-16 code units. Salesforce Ids are strings |
| boolean | `true`, `false` |
| null, undefined | As in JavaScript. The host receives `undefined` as `null` |
| object | Plain objects, records, `Map`, `Set`, errors, regular expressions, dates, and the builtin namespaces |
| function | Script functions, builtin functions and constructors, and external functions |

### Numbers

- Finite numbers are Apex `Decimal` values, not binary floating point numbers. `0.1 + 0.2` is `0.3`. Division that
  does not come out even is rounded to the precision of `Decimal` (`10 / 3` is `3.33333333333333333333333333333333`).
- Numbers beyond the range of a double stay finite instead of becoming `Infinity`.
- Zero has no sign (`1 / -0` is `Infinity`).
- `Infinity`, `-Infinity` and `NaN` come from division by zero and failed conversions (`Number("abc")`), as in
  JavaScript. They cannot be passed to the host.
- Converting a number to a string never uses exponent notation (`String(1e21)` is `"1000000000000000000000"`).
- Functions other than `Math.trunc`, `Math.sign` and `Math.pow` (and `**`) compute with doubles, so their last digit
  can differ from JavaScript.

### Arrays

- Arrays have no holes. Writing past the end, or increasing `length`, fills the gap with `undefined`.
- Arrays have only indexes and `length`. Assigning any other property is a `TypeError`.
- Array methods iterate up to the length the array had when the method started, as in JavaScript.
- `sort` and `toSorted` are stable. With a comparator they use a merge sort that calls the comparator for each
  comparison. Without one they compare the elements as strings, by UTF-16 code units as JavaScript does; `undefined`
  goes last.

### Plain objects

- Plain objects have no prototype: `"toString" in {}` is `false`, and conversions never call a `toString` or `valueOf`
  the script defined.
- Properties are kept in the order they were added, including names that look like array indexes.

### Map and Set

`Map` and `Set` follow JavaScript, with keys compared by SameValueZero. Their `keys`, `values` and `entries` return an
array with a copy of the current contents instead of an iterator. Looking up an object key takes time proportional to the
number of object keys.

### Dates

ForceScript has no JavaScript `Date` object. It uses the Apex `Date` (a calendar date), `Datetime` (an instant) and
`Time` (a time of day) as immutable values, which are also the types of Salesforce date fields.

- Creating: `Date.today()`, `Date.parse("2026-11-29")`, `Date.of(2026, 11, 29)`, `Datetime.now()`,
  `Datetime.parse("2026-11-29T12:00:00+09:00")` (the time zone is required), `Time.parse("09:00")`, `Time.of(9, 0)`.
  An invalid date, such as February 30, is a `RangeError`. `new Date()` is a `TypeError`.
- Properties: a `Date` has `year`, `month` (1 to 12) and `day`. A `Time` has `hour`, `minute`, `second` and
  `millisecond`. A `Datetime` has none, because they depend on the time zone; convert it with `toDate()` first.
- Methods: `Date` has `addDays`, `addMonths`, `addYears` and `daysBetween`. `Datetime` has `addDays`, `addHours`,
  `addMinutes`, `addSeconds` and `toDate(timeZone)` (without an argument, the running user's time zone).
- Comparison: dates of the same kind compare by value (`===`, `<` and so on). Comparing different kinds with `<` is a
  `TypeError`, and `===` is `false`. Arithmetic on dates is a `TypeError`.
- As strings (`String(d)`, template literals, `JSON.stringify`): `2026-11-29` for a `Date`, the UTC form
  `2026-11-29T03:00:00.000Z` for a `Datetime`, and `09:04:05.006` for a `Time`.

### Errors

`Error`, `TypeError`, `RangeError`, `ReferenceError` and `SyntaxError` can be created and thrown. They have `name` and
`message`, but no `stack`. Any value can be thrown. An external function can throw a business error that the script
catches as an `Error` with the name, message and extra properties (such as `e.code`) the function chose.

## Operators

| Operator | Accepts | Otherwise |
|---|---|---|
| `+` | Two numbers (addition), or a string on either side (concatenation) | `TypeError` |
| `-`, `*`, `/`, `%`, `**`, unary `-` and `+`, `++`, `--` | Numbers | `TypeError` |
| `<`, `>`, `<=`, `>=` | Two numbers, two strings (UTF-16 code unit order), or two dates of the same kind | `TypeError` |
| `===`, `!==` | Anything: numbers by value (`1 === 1.0`), strings and dates by value, everything else by reference | |
| `==`, `!=` | Anything: `null` and `undefined` are equal to each other; otherwise the same as `===` and `!==` | |
| `!`, `&&`, `\|\|`, `??`, `? :`, `typeof`, `in` | Anything, as in JavaScript | |
| `instanceof` | A value and a builtin constructor (`Array`, `Map`, `Set`, `Error` and its kinds, `RegExp`, `Object`, the date types) or a constructor the host provides, such as `SObject.Account` | `TypeError` |

Truthiness is as in JavaScript: `false`, `0`, `NaN`, `""`, `null` and `undefined` are false.

## Builtins

| Name | Members |
|---|---|
| Globals | `undefined`, `Infinity`, `NaN`, `parseInt`, `parseFloat`, `Number`, `String`, `Boolean`, `Object`, `Array`, `Map`, `Set`, `RegExp`, `JSON`, `Math`, `Date`, `Datetime`, `Time`, `Error`, `TypeError`, `RangeError`, `ReferenceError`, `SyntaxError` |
| `Number` | `Number(x)`, `Number.isNaN`, `Number.isFinite`, `Number.isInteger`, `Number.isSafeInteger`, `Number.parseInt`, `Number.parseFloat` |
| Number methods | `toFixed`, `toString(radix)`, `toLocaleString()` |
| `String` | `String(x)`, `String.fromCharCode` |
| String methods | `length`, `at`, `charAt`, `charCodeAt`, `codePointAt`, `concat`, `endsWith`, `includes`, `indexOf`, `lastIndexOf`, `match`, `matchAll`, `padEnd`, `padStart`, `repeat`, `replace`, `replaceAll`, `search`, `slice`, `split`, `startsWith`, `substring`, `toLowerCase`, `toUpperCase`, `trim`, `trimEnd`, `trimStart` |
| `Array` | `Array.isArray`, `Array.from`, `Array.of` |
| Array methods | `length`, `at`, `concat`, `entries`, `every`, `fill`, `filter`, `find`, `findIndex`, `findLast`, `findLastIndex`, `flat`, `flatMap`, `forEach`, `includes`, `indexOf`, `join`, `keys`, `lastIndexOf`, `map`, `pop`, `push`, `reduce`, `reduceRight`, `reverse`, `shift`, `slice`, `some`, `sort`, `splice`, `toReversed`, `toSorted`, `unshift`, `values` |
| `Object` | `Object.keys`, `Object.values`, `Object.entries`, `Object.fromEntries`, `Object.assign`, `Object.groupBy`, `Object.isFrozen` |
| `Map` | `new Map(entries)`, `Map.groupBy`, `size`, `get`, `set`, `has`, `delete`, `clear`, `forEach`, `keys`, `values`, `entries` |
| `Set` | `new Set(values)`, `size`, `add`, `has`, `delete`, `clear`, `forEach`, `keys`, `values`, `entries` |
| `JSON` | `JSON.stringify(value, null, indent)`, `JSON.parse(text)` |
| `Math` | `abs`, `acos`, `acosh`, `asin`, `asinh`, `atan`, `atan2`, `atanh`, `cbrt`, `ceil`, `cos`, `cosh`, `exp`, `expm1`, `floor`, `hypot`, `log`, `log10`, `log1p`, `log2`, `max`, `min`, `pow`, `random`, `round`, `sign`, `sin`, `sinh`, `sqrt`, `tan`, `tanh`, `trunc`, and the constants `E`, `LN2`, `LN10`, `LOG2E`, `LOG10E`, `PI`, `SQRT1_2`, `SQRT2` |
| `RegExp` | Literals `/.../flags`, `RegExp(pattern, flags)`, `RegExp.escape`, `test`, `toString`, `source`, `flags`, `global`, `ignoreCase`, `multiline`, `dotAll` |
| Dates | See [Dates](#dates) |

Notes:

- Nothing depends on the locale. There is no `localeCompare` or `Intl`, and `toLocaleString()` takes no arguments and
  always formats like `1,234.568`. The same script with the same inputs gives the same result for every user.
- `toFixed` rounds the decimal value half away from zero (`(1.005).toFixed(2)` is `"1.01"`; JavaScript gives `"1.00"`).
- `trim`, `trimStart` and `trimEnd` remove the whitespace JavaScript removes, including the ideographic space U+3000.
- `JSON.stringify` does not accept a replacer, and `JSON.parse` does not accept a reviver. Values nested more than 100
  levels are a `TypeError` in `JSON.stringify` and a `RangeError` in `JSON.parse`.
- Using a builtin in a way not listed here, such as `new Number(1)` or an array method on a value that is not an array,
  is a `TypeError`.

### Regular expressions

ForceScript accepts a subset of JavaScript regular expressions, chosen so that matching always finishes within a known
amount of work.

- Supported: characters, character classes, `\d`, `\w`, `\s`, `.`, `^`, `$`, `\b`, groups `(...)` and `(?:...)`,
  alternation, quantifiers including lazy ones, and the flags `g`, `i`, `m` and `s`.
- Syntax errors: back references, lookahead and lookbehind, named groups, `\p` and `\P`, octal escapes, the flags `u`,
  `y`, `d` and `v`, and a repeated part that can match the same text in more than one way (such as `(a+)+`).
- A regular expression has no state: there is no `lastIndex` and no `exec`. The arrays from `match` have no `index` or
  `input` property (use `search` for the position), and `matchAll` returns an array.
- `replace` and `replaceAll` expand `$1`, `$&`, `$$` and so on as JavaScript does. A replacement function receives the
  match, the groups (`undefined` for a group that did not match), the position and the whole string.
- A string too long to match safely is a `RangeError`.
- After `)`, a `/` is always division, so `if (x) /a/.test(s)` does not parse. Use a block.

## Records

Scripts can read Salesforce records (SObjects) passed as inputs or returned by external functions. Reading records is
part of the language. The names `SObject`, `isRecord` and `sobjectType` come from the plugin a runtime applies by default
(`FjsSObjectPlugin`, see [Host API](host-api.md)); a host can create a runtime without them.

- Property names are matched case-sensitively, in this order: field names (`Name`), parent relationships (`Owner`),
  child relationships (`Contacts`).
- A field that was queried or set reads as its value (`null` if empty). A field that was not queried reads as
  `undefined`. A parent relationship that was queried but is empty reads as `null`.
- A child relationship that was queried reads as an array that cannot be modified (empty if there are no children). It
  is a new array each time it is read.
- `Object.keys(rec)` and spread return the fields that were queried or set and the parent relationships that have a
  record. `JSON.stringify` writes the same keys, without `attributes`.
- Scripts cannot modify records: assignment is a `TypeError`, and `Object.isFrozen(rec)` is `true`. Changes made by the
  host or by external functions are visible the next time the record is read.
- The host can turn on strict record reads (the `STRICT_RECORD_READS` setting), which make reading a field or
  relationship that was not queried, or a name that does not exist, a `TypeError` instead of `undefined`.
- `new SObject.Account({ Name: "Acme" })` creates a record in memory (no DML). `new SObject.Account(acc, { Name: "x" })`
  copies `acc` (keeping its Id) and overrides the given fields. `new SObject[typeName](...)` takes the type at run time.
  Unknown field names are a `TypeError`. Fields that cannot be set, such as formulas, are skipped, and so are
  properties whose value is `undefined` (a copy keeps the field of the original). Date fields accept date values or the
  strings `Date.parse` accepts.
- To update only some fields, create a record with just the Id and those fields
  (`new SObject.Account({ Id: acc.Id, Name: "x" })`), so that the other queried fields are not written back.
- `isRecord(x)` tells whether a value is a record, and `sobjectType(x)` gives its SObject type name (`"Account"`), or
  `null` for a value that is not a record.

## Limits

These limits are fixed. The host cannot change them.

| Limit | Value | When it is exceeded |
|---|---|---|
| Length of the source | 200,000 characters | `SyntaxError` |
| Number of tokens in the source | 50,000 | `SyntaxError` |
| Nesting of brackets, blocks, functions and expressions inside one another (some constructs, such as a function with its body, count more than one level) | 100 levels | `SyntaxError` (`Nested too deeply`) |
| Depth of function calls | 200 | `RangeError` |
| Nesting of the text given to `JSON.parse` | 100 levels | `RangeError` |
| Nesting of a value given to `JSON.stringify` | 100 levels | `TypeError` |
| Nesting of a value passed to or from the host | 50 levels | `TypeError` for an argument of an external function; for an input or the result, the run stops (see [Errors in Host API](host-api.md#errors)) |
| Length of a regular expression pattern | 1,000 characters | `SyntaxError` |
| Repeat count in a regular expression (`{n,m}`) | 1,000 | `SyntaxError` |
| A string too long for a regular expression to match safely | depends on the pattern | `RangeError` |
| Length of a string built by `+` (also `+=` and the like) or `repeat` | 10,000,000 characters | `RangeError` (`Invalid string length`) |

Chains of operators, property accesses and calls, such as `a + b + c` or `a.b().c`, do not count as nesting and have no
limit beyond the length of the source.

How much CPU time, heap and how many instructions a run may use is set by the host (see [Quota](quota.md)). A run
that uses too much normally stops with `QuotaExceeded`, but a script that allocates a lot of memory very quickly can
reach the Apex heap limit first, which ends the host's transaction.

## Errors a script can catch

Errors from `throw`, language errors (`TypeError`, `RangeError`, `ReferenceError`, `SyntaxError`), strict record reads,
invalid arguments to external functions, and business errors thrown by external functions can be caught with
`try`/`catch`, and `finally` runs. Running out of the quota (see [Quota](quota.md)) and the errors of the host
(`HostContractViolation`, `ResultError`, see [Errors in Host API](host-api.md#errors)) stop the run: no `catch` or `finally` in
the script runs.

## Differences from JavaScript

| Topic | ForceScript | JavaScript |
|---|---|---|
| Numbers | Decimal (`0.1 + 0.2` is `0.3`), no negative zero, no exponent notation in strings | Double precision floating point |
| Arithmetic and comparison with non-numbers (`"5" * 2`, `null + 1`, `1 < "2"`) | `TypeError` | Converts the values |
| `==` and `!=` | Same as `===` and `!==`, except that `null` and `undefined` are equal | Converts the values |
| Assigning to a `const` or to a name the script did not declare | Compile error | Error when it runs, or creates a global |
| `this`, `arguments`, classes, prototypes | Not available. Plain objects have no prototype | Available |
| A line starting with `(`, `[` or a template literal | Syntax error when it could continue the previous line | Continues the previous expression |
| Array holes and non-index properties | No holes (filled with `undefined`); other properties are a `TypeError` | Allowed |
| Order of object properties | Insertion order | Index-like names first, in numeric order |
| `Map` and `Set` `keys`, `values`, `entries` | Arrays (copies) | Iterators |
| Dates | Apex `Date`, `Datetime` and `Time` values, compared by value | Mutable `Date` objects, compared by reference |
| Regular expressions | A subset, without state | Full syntax, with `lastIndex` |
| Locale-dependent functions | Not available | Available |
| `toUpperCase` and `toLowerCase` | Apex case mapping without a locale; a few characters can map differently from JavaScript | Unicode default case mapping |
| Error `stack` | Not available to scripts; the host receives the script stack trace | Available in most engines |
| Running out of the quota | Stops the run without running `catch` or `finally` | Not applicable |
| Arrays and objects passed to or from the host | Copied, so identity is not kept | Not applicable |
