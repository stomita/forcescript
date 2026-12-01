/**
 * A budget policy. The VM calls check every fixed number of instructions, before and after external functions,
 * inside long loops, and just before finishing normally.
 * When the budget is exceeded, it throws the exception returned by FjsBudget.exceeded(...) (scripts cannot catch it).
 * The default implementation is FjsLimitsBudget (it reads the Apex governor limits).
 */
public interface FjsBudgetPolicy {
    /** Called once at the start of a run. */
    void begin();
    /** Checks the budget. */
    void check();
    /**
     * Called before an external function that declares what it uses (FjsSignature.uses). needs maps each resource
     * name to the amount the call needs. Throws the exception returned by FjsBudget.exceeded(...) if any is not left.
     */
    void checkResources(String functionName, Map<String, Integer> needs);
}
