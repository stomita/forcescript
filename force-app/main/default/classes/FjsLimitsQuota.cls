/**
 * The default quota policy. A run stops, with a QuotaExceeded that scripts cannot catch, at whichever comes first:
 * - the budget of the run (MAX_CPU_MS, MAX_HEAP_BYTES, MAX_STEPS), counted from the start of the run;
 * - the Apex governor limit of CPU time or heap minus what is reserved for the host (RESERVED_CPU_MS,
 *   RESERVED_HEAP_BYTES), so that the host can still finish its work after the run stops.
 * Before an external function that declares what it uses (FjsUsage), checks that the governor limits named by the
 * resource constants below have that much left.
 *
 *   new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_CPU_MS => 2000 })
 */
public with sharing class FjsLimitsQuota implements FjsQuotaPolicy {
    // Resource names that FjsUsage.estimate returns
    public static final String QUERIES = 'queries';
    public static final String QUERY_ROWS = 'queryRows';
    public static final String DML_STATEMENTS = 'dmlStatements';
    public static final String DML_ROWS = 'dmlRows';
    public static final String CALLOUTS = 'callouts';
    public static final String FUTURE_CALLS = 'futureCalls';
    public static final String QUEUEABLE_JOBS = 'queueableJobs';
    public static final String EMAIL_INVOCATIONS = 'emailInvocations';
    // Within the quota, that is, minus the margins reserved for the host
    public static final String CPU_MS = 'cpuMs';
    public static final String HEAP_BYTES = 'heapBytes';

    // ---- Settings (the keys of the config map). Each value is a non-negative Integer ----

    /** The CPU time (ms) one run may use. Default: no budget (only the reserve applies). */
    public static final String MAX_CPU_MS = 'maxCpuMs';
    /** How much one run may grow the heap (bytes). Default: no budget (only the reserve applies). */
    public static final String MAX_HEAP_BYTES = 'maxHeapBytes';
    /** The number of VM instructions one run may execute. Default: 5,000,000. */
    public static final String MAX_STEPS = 'maxSteps';
    /** The CPU time (ms) left for the host below the governor limit. Default: 1,000. */
    public static final String RESERVED_CPU_MS = 'reservedCpuMs';
    /** The heap (bytes) left for the host below the governor limit. Default: 1,000,000. */
    public static final String RESERVED_HEAP_BYTES = 'reservedHeapBytes';

    private Integer maxCpuMs;
    private Integer maxHeapBytes;
    private Integer maxSteps = 5000000;
    private Integer reservedCpuMs = 1000;
    private Integer reservedHeapBytes = 1000000;
    private Long cpuDeadline;
    private Long heapLimit;
    // Limits.getHeapSize() takes longer as the heap grows: about 0.5ms with 200KB, and 66ms with 3MB of syntax tree
    // (getCpuTime takes about 2µs). The heap is checked only when CPU time has advanced this much, or ten times the
    // cost of the last heap check if that is more, since the last heap check. This keeps the heap checks under about a
    // tenth of the CPU time. Carried over across runs
    public static final Integer HEAP_CHECK_INTERVAL_MS = 10;
    private Integer lastHeapCheckCpu;
    private Integer heapCheckIntervalMs = HEAP_CHECK_INTERVAL_MS;

    /** The default settings. */
    public FjsLimitsQuota() {
        this(new Map<String, Object>());
    }

    /** The given settings (keys such as MAX_CPU_MS); the others keep their defaults. */
    public FjsLimitsQuota(Map<String, Object> config) {
        for (String key : config == null ? new Set<String>() : config.keySet()) {
            Object value = config.get(key);
            if (!(value instanceof Integer) || (Integer) value < 0) {
                if (MAX_CPU_MS.equals(key) || MAX_HEAP_BYTES.equals(key) || MAX_STEPS.equals(key) || RESERVED_CPU_MS.equals(key) || RESERVED_HEAP_BYTES.equals(key)) {
                    throw new FjsException('The quota setting ' + key + ' must be an integer of 0 or more (got ' + value + ')');
                }
            }
            if (MAX_CPU_MS.equals(key)) {
                maxCpuMs = (Integer) value;
            } else if (MAX_HEAP_BYTES.equals(key)) {
                maxHeapBytes = (Integer) value;
            } else if (MAX_STEPS.equals(key)) {
                maxSteps = (Integer) value;
            } else if (RESERVED_CPU_MS.equals(key)) {
                reservedCpuMs = (Integer) value;
            } else if (RESERVED_HEAP_BYTES.equals(key)) {
                reservedHeapBytes = (Integer) value;
            } else {
                throw new FjsException('Unknown quota setting: ' + key);
            }
        }
    }

    public void begin() {
        cpuDeadline = Limits.getLimitCpuTime() - reservedCpuMs;
        if (maxCpuMs != null) {
            cpuDeadline = Math.min(cpuDeadline, (Long) Limits.getCpuTime() + maxCpuMs);
        }
        heapLimit = Limits.getLimitHeapSize() - reservedHeapBytes;
        if (maxHeapBytes != null) {
            heapLimit = Math.min(heapLimit, (Long) Limits.getHeapSize() + maxHeapBytes);
        }
    }

    public void check(Integer instructions) {
        if (instructions > maxSteps) {
            throw FjsQuota.exceeded('Exceeded the instruction limit (' + maxSteps + ')');
        }
        Integer cpu = Limits.getCpuTime();
        if (cpu > cpuDeadline) {
            throw FjsQuota.exceeded('Exceeded the CPU time quota');
        }
        if (lastHeapCheckCpu != null && cpu - lastHeapCheckCpu < heapCheckIntervalMs) {
            return;
        }
        Integer heap = Limits.getHeapSize();
        lastHeapCheckCpu = Limits.getCpuTime();
        heapCheckIntervalMs = Math.max(HEAP_CHECK_INTERVAL_MS, (lastHeapCheckCpu - cpu) * 10);
        if (heap > heapLimit) {
            throw FjsQuota.exceeded('Exceeded the heap quota');
        }
    }

    // Keeps nothing across runs
    public void end(Integer instructions) {
    }

    public void checkResources(String functionName, Map<String, Integer> needs) {
        for (String resource : needs.keySet()) {
            Long left = left(resource, functionName);
            Integer need = needs.get(resource);
            if (need > left) {
                throw FjsQuota.exceeded('Not enough ' + resource + ' left for external function ' + functionName + ' (it needs ' + need + ', ' + Math.max(left, 0) + ' left)');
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
