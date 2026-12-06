# Quota

This document describes how much a run may use, where it stops, and how a host changes that. How to create a runtime
is described in [Host API](host-api.md), and external functions in [Extending scripts](extending.md).

A script can be written by anyone, including a program, so it may loop forever or build values far larger than
intended. The quota normally makes such a script stop with an error the host can catch, before it reaches an Apex
governor limit, and leaves the reserve to the host. A governor limit ends the whole transaction with an exception
nobody can catch.

Stopping before a governor limit is not guaranteed. The quota is checked from time to time, not at every step, so a
script can pass a limit between two checks; see [What the quota cannot stop](#what-the-quota-cannot-stop).

## How a run stops

A runtime holds a quota policy (`FjsQuotaPolicy`). While a script runs, the runtime asks the policy whether the run may
go on, at these points:

- every 1,024 instructions of the virtual machine;
- inside builtins whose work grows with their input (sorting, string and array methods, regular expressions,
  `JSON.stringify`, `Object.keys` and so on), every 1,024 items of work;
- while converting values passed between the host and the script;
- before and after each call to an external function;
- just before the run finishes normally.

When the policy decides that the run has used up its quota, the run stops with an `FjsException` whose `name` is
`QuotaExceeded`. The script cannot catch it: no `catch` or `finally` in the script runs. If the run stopped while an
external function was running, the message names that function.

The exception's `externalCalled` is true if the run had passed control to an external function at least once before it
stopped. Side effects of external functions (DML, callouts and so on) may then already have happened, so running the
script again is not necessarily safe.

Compiling is within the quota too. For `rt.run` and `rt.evaluate`, the run includes compiling: the policy begins
once, before compiling, so a budget such as `MAX_CPU_MS` covers compiling and running together. A program that is
already in the compile cache is not compiled again. `rt.compile` and `rt.compileExpression` compile alone under the
runtime's policy, with a begin and an end of their own. `rt.execute` does not compile, so the run is
the execution alone.

## The default policy: FjsLimitsQuota

A runtime created without a policy uses `FjsLimitsQuota` with its default settings. While the script runs, it watches
CPU time, heap and the number of instructions. A run stops at whichever of these comes first:

- the budget of the run: the CPU time, heap and instructions one run may use, counted from the start of that run;
- the Apex governor limit of CPU time or heap, minus what is reserved for the host.

The other governor limits (queries, query rows, DML statements, DML rows, callouts, future calls, queueable jobs and
email invocations) are used only inside external functions, so `FjsLimitsQuota` checks them around each external
function call (see [External function calls](#external-function-calls)).

### Settings

The settings are given to the constructor as a map whose keys are constants of `FjsLimitsQuota`. Keys that are not
given keep their defaults.

```apex
FjsQuotaPolicy quota = new FjsLimitsQuota(new Map<String, Object>{
    FjsLimitsQuota.MAX_CPU_MS => 200,
    FjsLimitsQuota.RESERVED_CPU_MS => 2000
});
FjsRuntime rt = new FjsRuntime(quota);
```

| Key | Meaning | Default |
|---|---|---|
| `MAX_CPU_MS` | The CPU time (milliseconds) one run may use, compiling included for `rt.run` and `rt.evaluate` | No budget: only the reserve applies |
| `MAX_HEAP_BYTES` | How much one run may grow the heap (bytes) | No budget: only the reserve applies |
| `MAX_STEPS` | The number of instructions one run may execute | 5,000,000 |
| `RESERVED_CPU_MS` | How far below the governor limit of CPU time a run stops (milliseconds), left for the host | 1,000 |
| `RESERVED_HEAP_BYTES` | How far below the governor limit of heap a run stops (bytes), left for the host | 1,000,000 |
| `MAX_QUERIES`, `MAX_QUERY_ROWS`, `MAX_DML_STATEMENTS`, `MAX_DML_ROWS`, `MAX_CALLOUTS`, `MAX_FUTURE_CALLS`, `MAX_QUEUEABLE_JOBS`, `MAX_EMAIL_INVOCATIONS` | How much of that governor limit one run may use, counted from the start of the run | No budget |
| `RESERVED_QUERIES`, `RESERVED_QUERY_ROWS`, `RESERVED_DML_STATEMENTS`, `RESERVED_DML_ROWS`, `RESERVED_CALLOUTS`, `RESERVED_FUTURE_CALLS`, `RESERVED_QUEUEABLE_JOBS`, `RESERVED_EMAIL_INVOCATIONS` | How much of that governor limit is left for the host | 0 |

Each value must be an `Integer` of 0 or more. A key that is not a setting is an `FjsException` (`Unknown quota setting:
...`), and so is a value that is not an `Integer` of 0 or more.

The budget (`MAX_*`) and the reserve (`RESERVED_*`) answer different questions:

- The budget says how much one run may use, wherever the transaction is. Use it when the host runs many scripts, or
  the same expression many times, and no single run should take long. For example, a trigger that evaluates a formula
  for each record can give each evaluation `MAX_CPU_MS => 50`, so that one bad formula stops on the first record
  instead of using the transaction's time.
- The reserve says how much of the transaction the host keeps for itself, however much the host used before the run
  started. Use a larger reserve when the host has more to do after the script stops, such as saving an error record or
  sending a notification.

With the default settings, a synchronous transaction (CPU limit 10,000 ms) stops a script when the transaction's CPU
time passes 9,000 ms.

### External function calls

Before every external function call, whether or not the function implements `FjsUsage`, `FjsLimitsQuota` checks each
governor limit the function declares, and each one that has a budget or a reserve: what the function declares (0 if
it declares nothing) must fit within the budget of the run and leave the reserve. Otherwise the run stops with
`QuotaExceeded` and the function is not called.

Right after the function returns, it checks again: the run must still be within each budget and above each reserve.
A function can use more than it declares, or declare nothing, so this is where such a call is caught. The call has
already done its work by then; the run stops before the script goes on. A single call can still reach a governor limit
inside the function, which no check can prevent.

To run scripts read-only, set `MAX_DML_STATEMENTS` and `MAX_DML_ROWS` to 0:

```apex
FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{
    FjsLimitsQuota.MAX_DML_STATEMENTS => 0,
    FjsLimitsQuota.MAX_DML_ROWS => 0
}));
```

A function that declares DML is then stopped before the call. A function that does DML without declaring it is caught
right after the call, when the DML has already run; to undo it, the host runs the script inside a savepoint (see
[Transactions in Host API](host-api.md#transactions)). DML done by triggers and flows that the function's DML starts
counts too.

### What the reserve covers

The reserve has to cover two things:

- the work the host does after the run stops;
- the work done between two checks. The policy can only stop a run when it is asked, so a run passes its limit by up to
  that much before it stops.

Every builtin checks as it goes, so the work between two checks is short compared with the default reserve.

External functions are not covered by the CPU and heap reserves. The runtime cannot stop the host's code while it
runs. An external function that uses much CPU time or heap declares it with `FjsUsage` (`CPU_MS`, `HEAP_BYTES`, below),
so that the run stops before the call when not enough is left.

The heap is checked less often than CPU time: reading the heap size is slow when the heap holds many objects, so the
policy reads it only when CPU time has advanced at least 10 ms (or ten times the cost of the last heap read) since the
last read. A script can allocate far more than the reserve in that time; see below.

### What the quota cannot stop

The checks make a run normally stop before a governor limit. They cannot make it certain:

- A script that allocates a lot of heap very quickly can pass the heap limit before a check reads the heap. Building
  or keeping many large strings does this: doubling a string to about 10 million characters takes a few milliseconds
  of CPU time, during which the heap is not read. The transaction then ends with Apex's `System.LimitException`, which
  nobody can catch.
- Work inside an external function, and inside a single native Apex call that a builtin makes, is not interrupted.

What a host can do:

- Keep `RESERVED_CPU_MS` and `RESERVED_HEAP_BYTES` generous, and set `MAX_*` budgets so that a run stops long before
  the limits.
- Keep heavy work in external functions that declare it with `FjsUsage`.
- Run the script in a transaction of its own, as with any Apex code that may reach a governor limit, so that a failure
  does not take the caller's transaction with it.

## Passing a policy to the runtime

The policy is given when the runtime is created, and it does not change afterwards:

```apex
new FjsRuntime(quota)                    // the given policy, the default settings and plugins
new FjsRuntime(config, quota, plugins)   // all three; null means the default for that argument
```

`new FjsRuntime()` uses `new FjsLimitsQuota()`. A policy object may be shared by several runtimes; the policy's
`begin` is called at the start of every run, and `end` when it finishes.

## Writing a policy

A host that needs other limits implements `FjsQuotaPolicy`:

| Method | When it is called | What it does |
|---|---|---|
| `void begin()` | Once at the start of each run (for `rt.run` and `rt.evaluate`, before compiling), and once for each `rt.compile` or `rt.compileExpression` | Records where the run starts (for example the CPU time now, to count a budget from) |
| `void check(Integer instructions)` | At every check point listed in [How a run stops](#how-a-run-stops) | Decides whether the run may go on. `instructions` is the number of instructions the run has executed, as of the virtual machine's last check point: up to 1,024 behind, and 0 while compiling |
| `void checkResources(String functionName, Map<String, Integer> needs)` | Before every call to an external function. `needs` is what the function declares with `FjsUsage`, and empty if it declares nothing | Decides whether the call may go ahead |
| `void checkAfterCall()` | Right after an external function returns normally (not when it throws) | Decides whether the run may go on after what the call used |
| `void end(Integer instructions)` | Once when the run finishes, whether it returns a result or ends with an error | Records what the run used. `instructions` is the exact number of instructions the run executed |

### Instructions

The runtime compiles a script into instructions, which the virtual machine executes one at a time. Reading or writing a
variable, an arithmetic or comparison operation, a call and a jump each count as one. As a rough size, `x = a + b` is
about 4 instructions, one iteration of a loop doing `s += i` about 12, and one iteration that calls a function about 21.

The work inside a builtin (sorting, `JSON.stringify` and the like) and inside an external function counts as the one
instruction that calls it. A function passed to a builtin, such as the callback of `map` or the comparator of `sort`,
is counted as it runs. Unlike CPU time, the count does not depend on how busy the org is, so the same script on the
same input always executes the same number of instructions. Counts can change between versions of ForceScript.

### Ending a run

`end` is called once for every `begin`, after the run has finished in any way: a result, a script error, the quota, or
an error of the host. A run started from inside an external function has its own `begin` and `end`.

If `end` throws after a run that returned a result, the run ends with `ExternalError` (or `QuotaExceeded`, if it throws
the exception `FjsQuota.exceeded` returns), and the result is not returned. If the run had already ended with an error,
what `end` throws is ignored and the host gets the original error. A run that passes an Apex governor limit ends the
whole transaction, and `end` is not called.

### Examples

To stop the run, throw the exception that `FjsQuota.exceeded(message)` returns:

```apex
public class InstructionsOnly implements FjsQuotaPolicy {
    public void begin() {
    }

    public void check(Integer instructions) {
        if (instructions > 100000) {
            throw FjsQuota.exceeded('Exceeded 100,000 instructions');
        }
    }

    public void checkResources(String functionName, Map<String, Integer> needs) {
    }

    public void checkAfterCall() {
    }

    public void end(Integer instructions) {
    }
}
```

A budget that spans runs keeps its total outside the policy and adds to it in `end`. In this example the host keeps how
many instructions a user has used today, and each run may use only what is left:

```apex
public class DailyInstructions implements FjsQuotaPolicy {
    private Integer usedBefore;   // what the user had used before this run
    private Integer dailyLimit;

    public DailyInstructions(Integer usedBefore, Integer dailyLimit) {
        this.usedBefore = usedBefore;
        this.dailyLimit = dailyLimit;
    }

    public Integer usedAfter { get; private set; }

    public void begin() {
        usedAfter = usedBefore;
    }

    public void check(Integer instructions) {
        if (usedBefore + instructions > dailyLimit) {
            throw FjsQuota.exceeded('Used up today\'s instructions');
        }
    }

    public void checkResources(String functionName, Map<String, Integer> needs) {
    }

    public void checkAfterCall() {
    }

    public void end(Integer instructions) {
        usedAfter = usedBefore + instructions;
    }
}
```

After the run, the host saves `usedAfter`, whether the run succeeded or not.

`FjsQuota.exceeded` gives the exception the `QuotaExceeded` kind, sets `externalCalled`, and names the external
function that was running, if any. `check` is called often, so it should be cheap: `Limits.getCpuTime()` takes about
2 µs, while `Limits.getHeapSize()` can take tens of milliseconds when the heap is large.

A policy written this way does not protect against the governor limits unless it watches them. `FjsLimitsQuota` is the
policy that does.

## FjsUsage

An external function that uses governor limits also implements `FjsUsage`. Before each call, after the arguments are
checked, the quota policy checks that what `estimate` returns is left. If it is not, the run stops with
`QuotaExceeded` and the function is not called. A function that does not declare what it uses is checked only after
the call, when it has already used it (see [External function calls](#external-function-calls)).

```apex
public class SaveRecords implements FjsFunction, FjsUsage {
    public FjsSignature signature() {
        return new FjsSignature().param('records', FjsType.SOBJECT_LIST);
    }

    public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
        return new Map<String, Integer>{
            FjsLimitsQuota.DML_STATEMENTS => 1,
            FjsLimitsQuota.DML_ROWS => ((List<SObject>) args[0]).size()
        };
    }

    public Object call(List<Object> args, FjsCallInfo info) {
        update as user (List<SObject>) args[0];
        return null;
    }
}
```

- `estimate` receives the arguments as `call` will receive them. A function that always uses the same amounts returns
  the same map every time. Returning `null` means it needs nothing.
- An amount that is negative or `null` is a `HostContractViolation`.
- The resource names are the quota policy's. The default policy, `FjsLimitsQuota`, knows `QUERIES`, `QUERY_ROWS`,
  `DML_STATEMENTS`, `DML_ROWS`, `CALLOUTS`, `FUTURE_CALLS`, `QUEUEABLE_JOBS`, `EMAIL_INVOCATIONS`, `CPU_MS` and
  `HEAP_BYTES`. An unknown name is an error.

## Errors a script cannot catch

These kinds of error stop a run without running the script's `catch` or `finally` (see
[Errors in Host API](host-api.md#errors) for all kinds):

- `QuotaExceeded`: the run used up its quota, or an external function needs more than is left.
- `HostContractViolation`: the host or an external function broke its contract, for example a return value that does
  not match the signature, or an `FjsUsage` amount that is negative.
- `ResultError`: the result does not match its declaration or cannot be passed to the host.
- `ExternalError`: host code (an external function, a host object, a host constructor or the quota policy) threw an
  exception that is not a business error.
- `InternalError`: an unexpected Apex exception inside ForceScript itself.

After any of them, the host's transaction is still alive, and the host can go on with the reserve. What the script
changed through external functions is not undone unless the host rolls it back (see
[Transactions in Host API](host-api.md#transactions)); check `externalCalled` before running the script again. A run that
passes a governor limit instead (see [What the quota cannot stop](#what-the-quota-cannot-stop)) does not reach the host
at all: the transaction ends.
