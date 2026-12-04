/**
 * Implemented, along with FjsFunction, by an external function that uses governor limits (queries, DML rows, callouts
 * and so on). Before each call, the quota policy checks that what estimate returns is left; if not, the run stops as
 * when it runs out of quota, before the function is called. A function that always uses the same amounts returns the
 * same map every time; one whose use depends on the arguments (for example, the DML rows of saving the records passed)
 * computes it from them.
 */
public interface FjsUsage {
    /**
     * args and info are exactly what call receives: the arguments after they are checked and converted, and the call
     * information (info.isOmitted tells an omitted argument from one passed as null).
     * Returns each resource name and the amount the call needs, or null if it needs nothing. The names are the quota
     * policy's (the constants of FjsLimitsQuota for the default one).
     */
    Map<String, Integer> estimate(List<Object> args, FjsCallInfo info);
}
