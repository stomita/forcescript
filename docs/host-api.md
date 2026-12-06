# Host API

This document describes how a host (Apex code) creates a runtime and runs ForceScript scripts. The language itself is
described in [The ForceScript language](language.md). Two more documents cover the parts a host can add or change:

- [Extending scripts](extending.md): giving scripts capabilities with external functions, host objects, host constructors
  and plugins.
- [Quota](quota.md): how much a run may use, where it stops, and how to change that.

## Running a script

```apex
FjsRuntime rt = new FjsRuntime(new Map<String, Object>{ FjsRuntime.STRICT_RECORD_READS => true })
    .register('findAccounts', new FindAccounts());

// Program mode: the source is the body of a function
Object result = rt.run(source, new Map<String, Object>{ 'rows' => opportunities, 'threshold' => 1000 });

// Expression mode: the source is a single expression
Object v = rt.evaluate('rec.Amount * rate', new Map<String, Object>{ 'rec' => opp, 'rate' => 1.1 });
```

- `rt.run(source, inputs)` compiles the source in program mode and runs it. `rt.evaluate(expression, inputs)` does the
  same in expression mode.
- Inputs are a `Map<String, Object>` of names and values. They are not registered: each run gets its own inputs, and
  the inputs of one run are not visible in the next.
- The result is returned as an Apex value. Arrays become `List<Object>`, plain objects and `Map`s whose keys are all
  strings become `Map<String, Object>`, `Set`s become `List<Object>`, `undefined` becomes `null` (a key whose value is
  `undefined` is left out, as `JSON.stringify` does), and records are
  returned as the same SObject references.
- Errors are thrown as `FjsException` (see [Errors](#errors)).

### Compiling once and running many times

```apex
FjsProgram expr = rt.compileExpression('rec.Amount * rate');
for (Opportunity opp : opportunities) {
    Object v = rt.execute(expr, new Map<String, Object>{ 'rec' => opp, 'rate' => 1.1 });
}
```

- `rt.compile(source)` compiles in program mode and `rt.compileExpression(source)` in expression mode, under the
  runtime's quota policy, without running anything. Both return an `FjsProgram`, which can be run any number of times
  with `rt.execute(program, inputs)`.
- A program depends only on its source, not on the runtime that compiled it or the inputs, so one program can be run
  by different runtimes.
- Compiled programs are cached within the transaction, keyed by the source and the mode (up to 100 programs).
  `rt.run` and `rt.evaluate` use the same cache.
- A runtime reuses its virtual machine across runs, so evaluating the same expression for each record in a loop costs
  little beyond the evaluation itself.

## FjsRuntime

A runtime holds the external functions, the defined values, the settings, the quota policy and the plugins. It holds no
state of an individual run. The settings, the quota policy and the plugins are fixed when the runtime is created.

| Member | Description |
|---|---|
| `new FjsRuntime()` | A runtime with the default settings, the default quota policy and the default plugin (`FjsSObjectPlugin`) |
| `new FjsRuntime(Map<String, Object> config)` | A runtime with the given settings (below) |
| `new FjsRuntime(FjsQuotaPolicy quota)` | A runtime with the given quota policy (see [Quota](quota.md)) |
| `new FjsRuntime(List<FjsPlugin> plugins)` | A runtime with the given plugins only. An empty list applies none (see [Plugins](extending.md#plugins)) |
| `new FjsRuntime(Map<String, Object> config, FjsQuotaPolicy quota, List<FjsPlugin> plugins)` | All three. An argument that is `null` takes its default: the default settings, the default quota policy, the default plugin |
| `register(String name, FjsFunction fn)` | Registers an external function that scripts call by name (see [External functions](extending.md#external-functions)) |
| `define(String name, Object value)` | Defines a value that scripts see by name. It is converted like an input once, when the first run starts, and shared by every run, so the arrays, plain objects and `Set`s in it are read-only. Host objects and host constructors can be defined (see [Host objects](extending.md#host-objects)) |
| `run`, `evaluate`, `execute` | Run a script (see above). Each has an overload that takes an `FjsSignature` declaring the inputs and the result |

Names given to `register` and `define` must be valid identifiers and must not clash with builtin names. An input with
the same name as a registered function or a defined value is an error. Functions registered and values defined after a
run take effect from the next run.

### Settings

The settings are given to the constructor as a map whose keys are constants of `FjsRuntime`. A key that is not a
setting, or a value of the wrong type, is an `FjsException`.

| Key | Value | Default |
|---|---|---|
| `FjsRuntime.STRICT_RECORD_READS` | `true`: reading a record field or relationship that was not queried, or a name that does not exist, is a `TypeError` instead of `undefined` | `false` |

## Declaring the inputs and the result of a script

A host can declare the types of a script's inputs and result with an `FjsSignature`, used in the opposite direction of an
external function: the parameters are the inputs, and the return type is the result.

```apex
FjsSignature io = new FjsSignature()
    .param('accounts', FjsType.SOBJECT_LIST, 'Account')
    .param('rate', FjsType.DECIMAL_VALUE).optional()
    .returns(FjsType.ID_SET);
Set<Id> ids = (Set<Id>) rt.run(source, inputs, io);
```

- Inputs are checked and converted like the return values of external functions (see
  [FjsType](extending.md#fjstype)). A missing input that is not optional,
  `null` for an input that is not nullable, an input of the wrong type, and an input that is not declared are all a
  `HostContractViolation`. An optional input that is not given is `undefined` in the script.
- The result is checked and converted like an argument of an external function, so `SOBJECT_LIST` returns a typed list
  such as `List<Account>` and `ID_SET` a `Set<Id>`. A result that does not match is a `ResultError`. With `NONE`, the
  result is `null`.
- Without a declaration, inputs and the result are converted by the kind of each value, as `ANY_VALUE` is. A result
  that cannot be passed to the host (a function, an error value, `Infinity` and so on) is a `ResultError`.

## Errors

Everything that ends a run without a result is thrown to the host as an `FjsException`.

| Member | Description |
|---|---|
| `name` | The name of the error (below) |
| `getMessage()` | The message, followed by the source position as `(line:column)` when there is one |
| `line`, `col` | The source position, when there is one |
| `stackTrace` | The script stack trace, as lines like `at f (script:3:5)` |
| `formatStack()` | The message followed by the stack trace |
| `thrownValue` | For a value the script threw and did not catch, the value |
| `getCause()` | For `ExternalError` and `InternalError`, the original Apex exception |
| `externalCalled` | Whether the run passed control to an external function at least once. If true, side effects of external functions other than DML in program mode (callouts, and DML in expression mode) may already have happened, so running the script again is not necessarily safe |

| `name` | Meaning |
|---|---|
| `SyntaxError` | The source does not compile, or a regular expression literal is invalid |
| `TypeError`, `RangeError`, `ReferenceError`, `SyntaxError`, `Error` and other error names | The script threw, or caused, an error and did not catch it. For a thrown value that is not an error, `Error` |
| `QuotaExceeded` | The run used up its quota, normally before an Apex governor limit (see [Quota](quota.md)) |
| `HostContractViolation` | The host or an external function broke its contract: an input or a return value does not match its declaration, or an `FjsUsage` returned an invalid amount |
| `ResultError` | The result does not match its declaration, cannot be passed to the host, or is nested too deeply |
| `ExternalError` | Host code threw an exception that is not a business error: an external function, its `FjsUsage` estimate, a host object, a host constructor or the quota policy. The message names the host code and includes the original message; `getCause()` is the original exception. The script cannot catch it and does not see its message |
| `InternalError` | An unexpected Apex exception inside ForceScript itself. `getCause()` is the original exception |

The script's `catch` and `finally` do not run for `QuotaExceeded`, `HostContractViolation`, `ResultError`,
`ExternalError` and `InternalError`: the run ends at once. To get back the exception an external function threw, use
`getCause()`.

An `FjsException` without a `name` reports a mistake in how the host uses the API, such as an invalid name given
to `register`.

### Rolling back DML

In program mode (`rt.run`, and programs from `rt.compile`), a run that ends with an `FjsException` leaves no DML
behind: the DML that external functions did during the run is rolled back before the exception reaches the host. A run
that produces its result keeps its DML, and so does an error the script catches.

- The run sets a savepoint just before its first external function call, and releases it when the run ends. Setting,
  rolling back to and releasing a savepoint each count as a DML statement, so a program-mode run that calls an
  external function uses two DML statements when it succeeds and three when it fails, besides what its functions do.
  The quota checks that they are left before each call.
- An active savepoint makes callouts fail. Before calling an external function that declares callouts in its
  `FjsUsage`, the run releases its savepoint unless a function that may do DML has been called since it was set, and
  sets it again before the next function that does not declare callouts. A function may do DML unless its `FjsUsage`
  declares its usage with no DML statements and no DML rows; a function without `FjsUsage` may. When such a function
  has been called, the savepoint is kept and the callout fails, which Apex would require after DML in any case, and
  the run's DML can still be rolled back. DML done by a function that declares callouts is not rolled back unless the
  savepoint was kept before it.
- What a rollback does not undo: static variables keep their values, records inserted during the run keep the Ids
  they were given, and callouts and anything sent outside Salesforce are not taken back.
- An external function that rolls back to, or releases, a savepoint that the host set before the run also removes the
  run's savepoint, and the run's DML can then no longer be rolled back.
- A savepoint the host set before the run stays valid: the run rolls back only to its own.
- Expression mode (`rt.evaluate`, and programs from `rt.compileExpression`) sets no savepoint, uses no DML statements
  for it, and does not roll back DML.

A run can also end the whole transaction instead of throwing an `FjsException`: when it reaches an Apex governor limit
before the quota stops it, Apex throws `System.LimitException`, which nobody can catch. The quota normally prevents
this, but not always, for example when a script allocates a lot of heap very quickly (see
[What the quota cannot stop in Quota](quota.md#what-the-quota-cannot-stop)).
