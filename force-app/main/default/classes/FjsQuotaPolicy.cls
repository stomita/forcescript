/**
 * A quota policy: decides how much a run may use. The runtime calls begin once when a run starts (for rt.run and
 * rt.evaluate, before compiling), check at fixed points while it runs, checkResources before every external function
 * call, checkAfterCall right after an external function returns, and end once when the run finishes in any way.
 * To stop a run, throw the exception returned by FjsQuota.exceeded(...): the run ends with QuotaExceeded, which
 * scripts cannot catch. The default implementation is FjsLimitsQuota (it reads the Apex governor limits).
 *
 * Instructions: the runtime compiles a script into instructions that the VM executes one at a time. Reading or
 * writing a variable, an arithmetic or comparison operation, a call and a jump each count as one. As a rough size,
 * x = a + b is about 4 instructions, one iteration of a loop doing s += i about 12, and one iteration that calls a
 * function about 21. The work inside a builtin (sorting, JSON.stringify and the like) and inside an external function
 * counts as the single instruction that calls it; a function passed to a builtin (the callback of map, the comparator
 * of sort) is counted as it runs. Counts can change between ForceScript versions for the same script.
 */
public interface FjsQuotaPolicy {
    /** Called once at the start of a run. */
    void begin();
    /**
     * Called every 1,024 instructions, before and after external functions, inside long builtins and just before the
     * result is returned. instructions is the number of instructions the run has executed as of the VM's last check
     * point, so it can be up to 1,024 behind; it is 0 while compiling.
     */
    void check(Integer instructions);
    /**
     * Called before every external function call. needs maps each resource name to the amount the call declares
     * (FjsUsage); it is empty for a function that does not implement FjsUsage. Throws the exception returned by
     * FjsQuota.exceeded(...) if the call may not go ahead.
     */
    void checkResources(String functionName, Map<String, Integer> needs);
    /**
     * Called right after an external function returns normally (not when it throws), in program and expression mode.
     * A function can use more than it declares, or declare nothing, so this is where a policy sees what the call
     * actually used. Throws the exception returned by FjsQuota.exceeded(...) to stop the run.
     */
    void checkAfterCall();
    /**
     * Called once when the run finishes, whether it returns a result or ends with an error (a script error, the quota,
     * an error of the host). instructions is the exact number of instructions the run executed. What end throws after
     * a run that returned a result ends that run with ExternalError (or QuotaExceeded, if it throws that); after a run
     * that ended with an error, it is ignored and the host gets the original error. A run that passes an Apex governor
     * limit ends the transaction, and end is not called.
     */
    void end(Integer instructions);
}
