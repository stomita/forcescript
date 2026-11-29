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
}
