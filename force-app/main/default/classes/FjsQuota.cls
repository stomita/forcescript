/**
 * The entry point for quota checks. The actual decision is delegated to the FjsQuotaPolicy passed by the runtime.
 * Besides VM instructions, long loops inside builtins and conversions at the boundary also check every fixed number
 * of items.
 * Running out of quota is an FjsException (name 'QuotaExceeded') that scripts cannot catch.
 */
public with sharing class FjsQuota {
    public static final Integer INTERVAL = 1024;

    // Per-run state. Can be nested with save and restore, in case an external function starts another run
    public class State {
        FjsQuotaPolicy policy;
        Integer counter = 0;
        // VM instructions executed so far in this run, as last reported by the VM
        Integer instructions = 0;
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
    public static State begin(FjsQuotaPolicy policy) {
        State previous = current;
        current = new State();
        current.policy = policy;
        if (policy != null) {
            try {
                policy.begin();
            } catch (Exception e) {
                current = previous;
                throw policyError(e);
            }
        }
        return previous;
    }

    /** Whether a run (or a compilation) is checking a quota now. */
    public static Boolean isActive() {
        return current != null;
    }

    public static void restore(State previous) {
        current = previous;
    }

    /** Records the exact number of VM instructions the run has executed (the VM reports it when it stops). */
    public static void recordInstructions(Integer instructions) {
        if (current != null) {
            current.instructions = instructions;
        }
    }

    /**
     * Ends a run that produced its result: calls the policy's end with the run's instructions, then restores the
     * previous state. What end throws (other than ForceScript's own errors) ends the run as ExternalError.
     */
    public static void end(State previous) {
        try {
            if (current != null && current.policy != null) {
                try {
                    current.policy.end(current.instructions);
                } catch (Exception e) {
                    throw policyError(e);
                }
            }
        } finally {
            current = previous;
        }
    }

    /**
     * Ends a run that is already failing: calls the policy's end with the run's instructions, then restores the
     * previous state. What end throws is ignored, so that the host gets the error that ended the run.
     */
    public static void endAfterFailure(State previous) {
        try {
            if (current != null && current.policy != null) {
                try {
                    current.policy.end(current.instructions);
                } catch (Exception e) {
                    // The run's own error is reported instead
                }
            }
        } finally {
            current = previous;
        }
    }

    /** Records that n items of work were done, and checks the quota every fixed number of items. */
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

    /** Checks, before an external function call, that the call may go ahead (needs: what it declares in FjsUsage). */
    public static void checkResources(String functionName, Map<String, Integer> needs) {
        if (current != null && current.policy != null) {
            try {
                current.policy.checkResources(functionName, needs);
            } catch (Exception e) {
                throw policyError(e);
            }
        }
    }

    /** Checks right after an external function returns normally. */
    public static void checkAfterCall() {
        if (current != null && current.policy != null) {
            try {
                current.policy.checkAfterCall();
            } catch (Exception e) {
                throw policyError(e);
            }
        }
    }

    public static void check() {
        if (current != null && current.policy != null) {
            try {
                current.policy.check(current.instructions);
            } catch (Exception e) {
                throw policyError(e);
            }
        }
    }

    /** Called by the VM at its check points: records how many instructions the run has executed, and checks. */
    public static void checkInstructions(Integer instructions) {
        if (current != null) {
            current.instructions = instructions;
        }
        check();
    }

    // A quota policy is host code: what it throws (other than ForceScript's own errors) ends the run as ExternalError
    private static Exception policyError(Exception e) {
        return FjsException.isOwn(e) ? e : FjsException.externalError('The quota policy', e);
    }

    public static FjsException exceeded(String message) {
        String ext = currentExternal;
        FjsException e = new FjsException(message + (ext != null ? ' (while running external function ' + ext + ')' : ''));
        e.name = 'QuotaExceeded';
        e.externalCalled = externalCalled;
        return e;
    }
}
