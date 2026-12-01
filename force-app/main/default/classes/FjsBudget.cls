/**
 * The entry point for budget checks. The actual decision is delegated to the FjsBudgetPolicy passed by the runtime.
 * Besides VM instructions, long loops inside builtins and conversions at the boundary also check every fixed number
 * of items.
 * Running out of budget is an FjsException (errorKind 'BudgetExceeded') that scripts cannot catch.
 */
public with sharing class FjsBudget {
    public static final Integer INTERVAL = 1024;

    // Per-run state. Can be nested with save and restore, in case an external function starts another run
    public class State {
        FjsBudgetPolicy policy;
        Integer counter = 0;
        Boolean externalCalled = false;
        String currentExternal;
    }

    private static State current;

    // Whether this run has passed control to an external function at least once
    public static Boolean externalCalled {
        get {
            return current != null && current.externalCalled;
        }
        set {
            if (current != null) {
                current.externalCalled = value;
            }
        }
    }

    // The name of the external function currently running
    public static String currentExternal {
        get {
            return current == null ? null : current.currentExternal;
        }
        set {
            if (current != null) {
                current.currentExternal = value;
            }
        }
    }

    /** Starts a run. Returns the previous state, to be passed to restore when done. */
    public static State begin(FjsBudgetPolicy policy) {
        State previous = current;
        current = new State();
        current.policy = policy;
        if (policy != null) {
            policy.begin();
        }
        return previous;
    }

    /** Whether a run (or a compilation) is checking a budget now. */
    public static Boolean isActive() {
        return current != null;
    }

    public static void restore(State previous) {
        current = previous;
    }

    /** Records that n items of work were done, and checks the budget every fixed number of items. */
    public static void step(Integer n) {
        if (current == null) {
            return;
        }
        current.counter += n;
        if (current.counter >= INTERVAL) {
            current.counter = 0;
            check();
        }
    }

    /** Checks that what an external function needs is left (see FjsSignature.uses). */
    public static void checkResources(String functionName, Map<String, Integer> needs) {
        if (current != null && current.policy != null && !needs.isEmpty()) {
            current.policy.checkResources(functionName, needs);
        }
    }

    public static void check() {
        if (current != null && current.policy != null) {
            current.policy.check();
        }
    }

    public static FjsException exceeded(String message) {
        String ext = currentExternal;
        FjsException e = new FjsException(message + (ext != null ? ' (while running external function ' + ext + ')' : ''));
        e.errorKind = 'BudgetExceeded';
        e.externalCalled = externalCalled;
        return e;
    }
}
