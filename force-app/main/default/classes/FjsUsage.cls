/**
 * Computes what one call of an external function uses of the limits, from the arguments of that call, for functions
 * whose use depends on them (for example, the DML rows of saving the records passed). Given to FjsSignature.uses.
 */
public interface FjsUsage {
    /**
     * args are the arguments as the external function receives them (after they are checked and converted).
     * Returns each resource name and the amount the call needs. The names are the budget policy's.
     */
    Map<String, Integer> estimate(List<Object> args);
}
