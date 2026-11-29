/**
 * A runtime. Holds settings (budgets and so on) and runs programs. It holds no state of an individual run.
 */
public with sharing class FjsRuntime {
    public Integer reserveCpuMs = 1000;
    public Integer reserveHeapBytes = 1000000;
    public Integer maxSteps = 5000000;
    public Integer maxDepth = 200;
    public Boolean strictRecordRead = false;
    private Map<String, FjsMarshal.HostFn> functions = new Map<String, FjsMarshal.HostFn>();

    /** Registers an external function under a name that scripts can call. */
    public FjsRuntime register(String name, FjsFunction fn) {
        if (name == null || !Pattern.matches('[A-Za-z_$][A-Za-z0-9_$]*', name)) {
            throw new FjsException('Invalid external function name: ' + name);
        }
        if (FjsBuiltins.globals().containsKey(name)) {
            throw new FjsException('The external function name "' + name + '" clashes with a builtin name');
        }
        FjsSignature sig = fn.signature();
        if (sig == null) {
            throw new FjsException('The external function "' + name + '" has no signature');
        }
        functions.put(name, new FjsMarshal.HostFn(name, fn, sig));
        return this;
    }

    /** Strict reads of records. Reading a field that was not queried, or a name that does not exist, is an error. */
    public FjsRuntime strictRecordRead(Boolean value) {
        strictRecordRead = value;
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
        FjsBudget.start(reserveCpuMs, reserveHeapBytes);
        try {
            FjsRecords.strictRead = strictRecordRead;
            Map<String, Object> hostNames = new Map<String, Object>();
            for (String fnName : functions.keySet()) {
                hostNames.put(fnName, functions.get(fnName));
            }
            if (inputs != null) {
                for (String name : inputs.keySet()) {
                    if (functions.containsKey(name)) {
                        throw new FjsException('The input name "' + name + '" clashes with the name of a registered external function');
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
            FjsBudget.stop();
        }
    }
}
