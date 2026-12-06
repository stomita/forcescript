# Extending scripts

This document describes how a host gives scripts capabilities: external functions, host objects, host constructors
and plugins. How to create a runtime and run scripts is described in [Host API](host-api.md).

Scripts can do nothing outside the script (no SOQL, DML, callouts or Apex calls) except through the external functions
the host registers. Host objects, host constructors and plugins only give scripts values and names.

## External functions

An external function is an Apex class that implements `FjsFunction`. Register it with `rt.register(name, fn)`.

```apex
public class FindAccounts implements FjsFunction, FjsUsage {
    public FjsSignature signature() {
        return new FjsSignature()
            .param('ids', FjsType.ID_SET)
            .param('limit', FjsType.DECIMAL_VALUE).optional()
            .returns(FjsType.SOBJECT_LIST, 'Account');
    }

    public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
        return new Map<String, Integer>{ FjsLimitsQuota.QUERIES => 1, FjsLimitsQuota.QUERY_ROWS => limitOf(args, info) };
    }

    public Object call(List<Object> args, FjsCallInfo info) {
        Set<Id> ids = (Set<Id>) args[0];
        Integer lim = limitOf(args, info);
        return [SELECT Id, Name FROM Account WHERE Id IN :ids WITH USER_MODE LIMIT :lim];
    }

    private Integer limitOf(List<Object> args, FjsCallInfo info) {
        return info.isOmitted(1) ? 100 : ((Decimal) args[1]).intValue();
    }
}
```

- `signature()` declares the types of the parameters and of the return value. It is read once, when the function is
  registered.
- `call(args, info)` receives exactly as many arguments as the signature declares, already checked and converted to the
  declared Apex types. An argument the script omitted, or passed as `undefined`, is `null`, and `info.isOmitted(index)`
  is true for it. Extra arguments are not passed.
- Sharing and field-level security are up to the function. Use user mode (`WITH USER_MODE`, `AccessLevel.USER_MODE`)
  when the script should act with the running user's permissions.
- Records are passed as the same SObject references, so a record the function inserts has its Id when the script reads
  it again. Arrays and plain objects are passed as new collections.
- A function that uses governor limits (queries, DML, callouts and so on) declares what it uses by also implementing
  `FjsUsage`, so that the run stops before the call when not enough is left (see [FjsUsage in Quota](quota.md#fjsusage)).
  A function that makes callouts declares them (`CALLOUTS`): the run releases its savepoint before calling it, since an
  active savepoint makes callouts fail.
- In program mode, DML done by external functions is rolled back if the run ends with an error (see
  [Rolling back DML in Host API](host-api.md#rolling-back-dml)).

### FjsSignature

| Method | Description |
|---|---|
| `param(String name, FjsType type)` | Adds a parameter |
| `param(String name, FjsType type, String sobjectType)` | Adds a parameter of type `SOBJECT_VALUE` or `SOBJECT_LIST` restricted to one SObject type, such as `'Account'` |
| `optional()` | Lets the preceding parameter be omitted |
| `nullable()` | Lets the preceding parameter be `null` |
| `returns(FjsType type)`, `returns(FjsType type, String sobjectType)` | Declares the type of the return value. Without it, the function returns nothing and the script gets `undefined` |
| `returnsNullable()` | Lets the return value be `null` |

### FjsType

| Type | Script values accepted as an argument | Apex type the function receives | Script value of a return value |
|---|---|---|---|
| `STRING_VALUE` | string | `String` | string |
| `ID_VALUE` | a string that is a valid Id (15 or 18 characters) | `Id` | a string (the 18-character Id) |
| `DECIMAL_VALUE` | finite number | `Decimal` | number |
| `BOOLEAN_VALUE` | boolean | `Boolean` | boolean |
| `DATE_VALUE`, `DATETIME_VALUE`, `TIME_VALUE` | a date of the same kind (strings are not accepted) | `Date`, `Datetime`, `Time` | the date |
| `SOBJECT_VALUE` | a record (of the given SObject type, if any) | the same `SObject` | the record |
| `SOBJECT_LIST` | an array of records (of the given SObject type, if any) | a typed list such as `List<Account>`, holding the same records | an array of the records |
| `OBJECT_MAP` | a plain object, or a `Map` whose keys are all strings | `Map<String, Object>` (a new map) | a plain object |
| `OBJECT_LIST`, `STRING_LIST`, `DECIMAL_LIST` | an array or a `Set` | `List<Object>`, `List<String>`, `List<Decimal>` | an array |
| `STRING_SET`, `ID_SET`, `DECIMAL_SET` | a `Set` or an array | `Set<String>`, `Set<Id>`, `Set<Decimal>` | a `Set` |
| `ANY_VALUE` | any value that can be passed to the host (below) | converted by the value's kind | converted like an input |
| `NONE` | (return values only; the default) | | `undefined` |

- An argument of the wrong type is a `TypeError` that the script can catch. The message names the function, the
  argument and, for collections, the element.
- `ANY_VALUE` passes arrays and `Set`s as `List<Object>`, plain objects and string-keyed `Map`s as
  `Map<String, Object>` (leaving out keys whose value is `undefined`), and records, primitives, dates and host objects
  as they are. Functions, error values, builtin
  objects, `Map`s with keys that are not strings, `Infinity` and `NaN` cannot be passed to the host.
- A return value that does not match the signature is the host's mistake: the run stops with a
  `HostContractViolation` that the script cannot catch.

### Business errors

To report an error the script may see and handle, throw an `FjsBusinessException`:

```apex
throw FjsBusinessException.create('ValidationError', 'The amount must be positive').detail('code', 'AMOUNT');
```

The script catches it as an `Error` with `e.name === 'ValidationError'`, `e.message` and `e.code`. Detail values must be
strings, numbers, booleans or `null`. Any other exception thrown by an external function ends the run and reaches the
host as an `FjsException` with `name` `ExternalError`, whose `getCause()` is the original exception. The script
cannot catch it, its `finally` blocks do not run, and its message is not shown to the script.

## Host objects

An instance of a host Apex class can be passed to a script (as an input, a defined value or a return value) only if its
class implements `FjsHostObject` or `FjsHostConstructor`. Any other instance is rejected. To pass the data of a class
that implements neither, convert it to a `Map<String, Object>` first.

A class that implements `FjsHostObject` lets scripts read its instances by name:

| `FjsHostObject` method | Description |
|---|---|
| `Object get(String name)` | The property `name`, or `FjsValues.UNDEFINED` if there is none. The result is converted like an input |
| `Boolean has(String name)` | The result of `name in value` |
| `List<String> keys()` | The names returned by `Object.keys`, spread and `JSON.stringify` |

Scripts cannot modify host objects: assignment and `delete` are a `TypeError`. The same instance is passed back when a
script returns it or passes it to an external function.

A class that implements `FjsHostConstructor` lets scripts create values with `new` (give an instance to scripts with
`define`, an input or a plugin):

| `FjsHostConstructor` method | Description |
|---|---|
| `String constructorName()` | The name used in error messages |
| `Object construct(List<Object> args)` | Creates the value. The arguments are converted like an `ANY_VALUE` argument. The result is converted like an input |
| `Boolean isInstance(Object value)` | The result of `value instanceof` this constructor |

The methods of host objects and host constructors are called from inside the run, without the checks of an external
function: no signature and no quota estimate (`FjsUsage`). They must only read values and build values in memory.
Anything that touches the outside, such as queries, DML and callouts, belongs in an external function.

An exception thrown by a method of a host object or a host constructor ends the run in the same way as one thrown by an
external function: the host gets an `FjsException` with `name` `ExternalError` and the original exception as
`getCause()`.

## Plugins

A plugin (`FjsPlugin`) gives scripts a set of names. Its only method, `apply(FjsRuntime runtime)`, calls the runtime's
`define` and `register`, so a plugin adds nothing a host could not add itself. The plugins are applied when the runtime
is created.

The default plugin, `FjsSObjectPlugin`, provides `SObject` (record constructors), `isRecord` and `sobjectType` (see
[Records in The ForceScript language](language.md#records)). Reading records does not depend on it.

A plugin is passed to the runtime when it is created (`new FjsRuntime(plugins)`, see [FjsRuntime in Host API](host-api.md#fjsruntime)).
Without plugins given, a runtime applies `FjsSObjectPlugin`. A list of plugins replaces the default, so to add a plugin
and keep the record constructors, list both:

```apex
FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>{ new FjsSObjectPlugin(), new ProductPlugin() });
```
