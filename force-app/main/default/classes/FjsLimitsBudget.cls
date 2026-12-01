/**
 * The default budget policy. Reads the Apex governor limits (CPU time and heap) and runs within them, minus the
 * margin reserved for the host. Before an external function that declares what it uses, checks that the governor
 * limits named by the constants below have that much left.
 */
public with sharing class FjsLimitsBudget implements FjsBudgetPolicy {
    // Resource names for FjsSignature.uses
    public static final String QUERIES = 'queries';
    public static final String QUERY_ROWS = 'queryRows';
    public static final String DML_STATEMENTS = 'dmlStatements';
    public static final String DML_ROWS = 'dmlRows';
    public static final String CALLOUTS = 'callouts';
    public static final String FUTURE_CALLS = 'futureCalls';
    public static final String QUEUEABLE_JOBS = 'queueableJobs';
    public static final String EMAIL_INVOCATIONS = 'emailInvocations';
    // Within the budget, that is, minus the margins reserved for the host
    public static final String CPU_MS = 'cpuMs';
    public static final String HEAP_BYTES = 'heapBytes';

    public Integer reserveCpuMs;
    public Integer reserveHeapBytes;
    private Long cpuDeadline;
    private Long heapLimit;
    // Limits.getHeapSize() takes longer as the heap grows: about 0.5ms with 200KB, and 66ms with 3MB of syntax tree
    // (getCpuTime takes about 2µs). The heap is checked only when CPU time has advanced this much, or ten times the
    // cost of the last heap check if that is more, since the last heap check. This keeps the heap checks under about a
    // tenth of the CPU time. Carried over across runs
    public static final Integer HEAP_CHECK_INTERVAL_MS = 10;
    private Integer lastHeapCheckCpu;
    private Integer heapCheckIntervalMs = HEAP_CHECK_INTERVAL_MS;

    public FjsLimitsBudget(Integer reserveCpuMs, Integer reserveHeapBytes) {
        this.reserveCpuMs = reserveCpuMs;
        this.reserveHeapBytes = reserveHeapBytes;
    }

    public void begin() {
        cpuDeadline = Limits.getLimitCpuTime() - reserveCpuMs;
        heapLimit = Limits.getLimitHeapSize() - reserveHeapBytes;
    }

    public void check() {
        Integer cpu = Limits.getCpuTime();
        if (cpu > cpuDeadline) {
            throw FjsBudget.exceeded('Exceeded the CPU time budget');
        }
        if (lastHeapCheckCpu != null && cpu - lastHeapCheckCpu < heapCheckIntervalMs) {
            return;
        }
        Integer heap = Limits.getHeapSize();
        lastHeapCheckCpu = Limits.getCpuTime();
        heapCheckIntervalMs = Math.max(HEAP_CHECK_INTERVAL_MS, (lastHeapCheckCpu - cpu) * 10);
        if (heap > heapLimit) {
            throw FjsBudget.exceeded('Exceeded the heap budget');
        }
    }

    public void checkResources(String functionName, Map<String, Integer> needs) {
        for (String resource : needs.keySet()) {
            Long left = left(resource, functionName);
            Integer need = needs.get(resource);
            if (need > left) {
                throw FjsBudget.exceeded('Not enough ' + resource + ' left for external function ' + functionName + ' (it needs ' + need + ', ' + Math.max(left, 0) + ' left)');
            }
        }
    }

    private Long left(String resource, String functionName) {
        switch on resource {
            when 'queries' {
                return Limits.getLimitQueries() - Limits.getQueries();
            }
            when 'queryRows' {
                return Limits.getLimitQueryRows() - Limits.getQueryRows();
            }
            when 'dmlStatements' {
                return Limits.getLimitDmlStatements() - Limits.getDmlStatements();
            }
            when 'dmlRows' {
                return Limits.getLimitDmlRows() - Limits.getDmlRows();
            }
            when 'callouts' {
                return Limits.getLimitCallouts() - Limits.getCallouts();
            }
            when 'futureCalls' {
                return Limits.getLimitFutureCalls() - Limits.getFutureCalls();
            }
            when 'queueableJobs' {
                return Limits.getLimitQueueableJobs() - Limits.getQueueableJobs();
            }
            when 'emailInvocations' {
                return Limits.getLimitEmailInvocations() - Limits.getEmailInvocations();
            }
            when 'cpuMs' {
                return cpuDeadline - Limits.getCpuTime();
            }
            when 'heapBytes' {
                return heapLimit - Limits.getHeapSize();
            }
        }
        throw new FjsException('External function ' + functionName + ' declares an unknown resource: ' + resource);
    }
}
