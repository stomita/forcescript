/**
 * A quota policy. The VM calls check every fixed number of instructions, before and after external functions,
 * inside long loops, and just before finishing normally.
 * When the quota is exceeded, it throws the exception returned by FjsQuota.exceeded(...) (scripts cannot catch it).
 * The default implementation is FjsLimitsQuota (it reads the Apex governor limits).
 */
public interface FjsQuotaPolicy {
    /** Called once at the start of a run. */
    void begin();
    /**
     * Checks the quota. instructions is the number of VM instructions this run has executed so far (0 while
     * compiling); the VM reports it at its check points, so it can be up to a check interval behind.
     */
    void check(Integer instructions);
    /**
     * Called before an external function that implements FjsUsage. needs maps each resource
     * name to the amount the call needs. Throws the exception returned by FjsQuota.exceeded(...) if any is not left.
     */
    void checkResources(String functionName, Map<String, Integer> needs);
}
