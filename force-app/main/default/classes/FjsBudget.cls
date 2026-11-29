/**
 * Budget checks. The budget of the current run is kept in a transaction static. Besides VM instructions,
 * long loops inside builtins and conversions at the boundary also check every fixed number of items.
 * Running out of budget is an FjsException (errorKind 'BudgetExceeded') that scripts cannot catch.
 */
public with sharing class FjsBudget {
    public static final Integer INTERVAL = 1024;

    private static Boolean active = false;
    private static Long cpuDeadline;
    private static Long heapLimit;
    private static Integer counter = 0;
    // Whether this run has passed control to an external function at least once
    public static Boolean externalCalled = false;
    // The name of the external function currently running
    public static String currentExternal;

    public static void start(Integer reserveCpuMs, Integer reserveHeapBytes) {
        active = true;
        cpuDeadline = Limits.getLimitCpuTime() - reserveCpuMs;
        heapLimit = Limits.getLimitHeapSize() - reserveHeapBytes;
        counter = 0;
        externalCalled = false;
        currentExternal = null;
    }

    public static void stop() {
        active = false;
    }

    /** Records that n items of work were done, and checks the budget every fixed number of items. */
    public static void step(Integer n) {
        if (!active) {
            return;
        }
        counter += n;
        if (counter >= INTERVAL) {
            counter = 0;
            check();
        }
    }

    public static void check() {
        if (!active) {
            return;
        }
        if (Limits.getCpuTime() > cpuDeadline) {
            throw exceeded('Exceeded the CPU time budget');
        }
        if (Limits.getHeapSize() > heapLimit) {
            throw exceeded('Exceeded the heap budget');
        }
    }

    public static FjsException exceeded(String message) {
        FjsException e = new FjsException(message + (currentExternal != null ? ' (while running external function ' + currentExternal + ')' : ''));
        e.errorKind = 'BudgetExceeded';
        e.externalCalled = externalCalled;
        return e;
    }
}
