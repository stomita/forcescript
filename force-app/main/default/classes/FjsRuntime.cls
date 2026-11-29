/**
 * A runtime. Holds settings (budgets and so on) and runs programs. It holds no state of an individual run.
 */
public with sharing class FjsRuntime {
    public Integer reserveCpuMs = 1000;
    public Integer maxSteps = 5000000;
    public Integer maxDepth = 200;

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
        Map<String, Object> hostNames = new Map<String, Object>();
        if (inputs != null) {
            for (String name : inputs.keySet()) {
                hostNames.put(name, FjsMarshal.toScript(inputs.get(name), 0));
            }
        }
        Long deadline = Limits.getLimitCpuTime() - reserveCpuMs;
        FjsVm vm = new FjsVm(program, hostNames, deadline, maxSteps, maxDepth);
        try {
            return FjsValues.toHost(vm.runMain());
        } catch (FjsError.ThrowException ex) {
            throw FjsException.uncaught(ex, program);
        }
    }
}
