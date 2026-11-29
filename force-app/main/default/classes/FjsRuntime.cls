/**
 * A runtime. Holds settings (budgets and so on) and runs programs. It holds no state of an individual run.
 */
public with sharing class FjsRuntime {
    public Integer reserveCpuMs = 1000;
    public Integer reserveHeapBytes = 1000000;
    public Integer maxSteps = 5000000;
    public Integer maxDepth = 200;
    // The budget policy. If null, FjsLimitsBudget is used with reserveCpuMs and reserveHeapBytes
    public FjsBudgetPolicy budgetPolicy;
    private Map<String, FjsMarshal.HostFn> functions = new Map<String, FjsMarshal.HostFn>();
    private Map<String, Object> definitions = new Map<String, Object>();
    private List<FjsHostAdapter> adapters = new List<FjsHostAdapter>();

    /** A runtime with the Salesforce components (FjsSalesforce) installed. */
    public FjsRuntime() {
        FjsSalesforce.install(this);
    }

    private FjsRuntime(Boolean withSalesforce) {
        if (withSalesforce) {
            FjsSalesforce.install(this);
        }
    }

    /** A runtime with only the language core and the standard builtins such as Math and JSON. */
    public static FjsRuntime core() {
        return new FjsRuntime(false);
    }

    /** Replaces the budget policy. */
    public FjsRuntime budget(FjsBudgetPolicy policy) {
        budgetPolicy = policy;
        return this;
    }

    /** Registers a host object adapter. Adapters registered earlier take precedence. */
    public FjsRuntime hostAdapter(FjsHostAdapter adapter) {
        adapters.add(adapter);
        return this;
    }

    /** Defines a value that scripts see by name (a host name whose value is not a function). */
    public FjsRuntime define(String name, Object value) {
        checkName(name);
        definitions.put(name, value);
        return this;
    }

    private static void checkName(String name) {
        if (name == null || !Pattern.matches('[A-Za-z_$][A-Za-z0-9_$]*', name)) {
            throw new FjsException('Invalid name: ' + name);
        }
        if (FjsBuiltins.globals().containsKey(name)) {
            throw new FjsException('The name "' + name + '" clashes with a builtin name');
        }
    }

    /** Registers an external function under a name that scripts can call. */
    public FjsRuntime register(String name, FjsFunction fn) {
        checkName(name);
        FjsSignature sig = fn.signature();
        if (sig == null) {
            throw new FjsException('The external function "' + name + '" has no signature');
        }
        functions.put(name, new FjsMarshal.HostFn(name, fn, sig));
        return this;
    }

    /** Strict reads of records. Reading a field that was not queried, or a name that does not exist, is an error. */
    public FjsRuntime strictRecordRead(Boolean value) {
        for (FjsHostAdapter a : adapters) {
            if (a instanceof FjsSObjectAdapter) {
                ((FjsSObjectAdapter) a).strictRead = value;
            }
        }
        return this;
    }

    public FjsRuntime reserveCpuMs(Integer ms) {
        reserveCpuMs = ms;
        return this;
    }

    /** Compiles in program mode (using the cache) and runs. */
    public Object run(String source, Map<String, Object> inputs) {
        return FjsScript.compile(source).run(this, inputs);
    }

    /** Compiles in expression mode (using the cache) and evaluates. */
    public Object evaluate(String expression, Map<String, Object> inputs) {
        return FjsScript.compileExpression(expression).run(this, inputs);
    }

    public Object execute(FjsProgram program, Map<String, Object> inputs) {
        FjsBudgetPolicy policy = budgetPolicy != null ? budgetPolicy : new FjsLimitsBudget(reserveCpuMs, reserveHeapBytes);
        FjsBudget.State previousBudget = FjsBudget.begin(policy);
        List<FjsHostAdapter> previousAdapters = FjsValues.adapters;
        FjsValues.adapters = adapters;
        try {
            Map<String, Object> hostNames = new Map<String, Object>(definitions);
            for (String fnName : functions.keySet()) {
                hostNames.put(fnName, functions.get(fnName));
            }
            if (inputs != null) {
                for (String name : inputs.keySet()) {
                    if (hostNames.containsKey(name)) {
                        throw new FjsException('The input name "' + name + '" clashes with a registered external function or a defined name');
                    }
                    hostNames.put(name, FjsMarshal.toScript(inputs.get(name), 0));
                }
            }
            FjsVm vm = new FjsVm(program, hostNames, maxSteps, maxDepth);
            Object result = vm.runMain();
            Object out = FjsValues.toHost(result);
            vm.checkBudgetNow();
            return out;
        } catch (FjsError.ThrowException ex) {
            throw FjsException.uncaught(ex, program);
        } finally {
            FjsBudget.restore(previousBudget);
            FjsValues.adapters = previousAdapters;
        }
    }
}
