/**
 * The default quota policy. A run stops, with a QuotaExceeded that scripts cannot catch, at whichever comes first:
 * - the budget of the run (MAX_CPU_MS, MAX_HEAP_BYTES, MAX_STEPS), counted from the start of the run;
 * - the Apex governor limit of CPU time or heap minus what is reserved for the host (RESERVED_CPU_MS,
 *   RESERVED_HEAP_BYTES), so that the host can still finish its work after the run stops.
 * Before every external function call, checks that the governor limits named by the resource constants below have
 * what the function declares (FjsUsage) left, above what is reserved for the host (RESERVED_QUERIES and the like) and
 * within the budget of the run (MAX_QUERIES and the like). Right after the function returns, checks again that the
 * run is still within its budget and the reserves: a function that used more than it declared, or declared nothing,
 * stops the run there.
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

    // The budget of one run for each per-transaction resource, counted from the start of the run. Default: no budget.
    // Setting MAX_DML_STATEMENTS and MAX_DML_ROWS to 0 runs scripts read-only (see the quota documentation).
    public static final String MAX_QUERIES = 'maxQueries';
    public static final String MAX_QUERY_ROWS = 'maxQueryRows';
    public static final String MAX_DML_STATEMENTS = 'maxDmlStatements';
    public static final String MAX_DML_ROWS = 'maxDmlRows';
    public static final String MAX_CALLOUTS = 'maxCallouts';
    public static final String MAX_FUTURE_CALLS = 'maxFutureCalls';
    public static final String MAX_QUEUEABLE_JOBS = 'maxQueueableJobs';
    public static final String MAX_EMAIL_INVOCATIONS = 'maxEmailInvocations';
    // What is left for the host below the governor limit of each per-transaction resource. Default: 0.
    public static final String RESERVED_QUERIES = 'reservedQueries';
    public static final String RESERVED_QUERY_ROWS = 'reservedQueryRows';
    public static final String RESERVED_DML_STATEMENTS = 'reservedDmlStatements';
    public static final String RESERVED_DML_ROWS = 'reservedDmlRows';
    public static final String RESERVED_CALLOUTS = 'reservedCallouts';
    public static final String RESERVED_FUTURE_CALLS = 'reservedFutureCalls';
    public static final String RESERVED_QUEUEABLE_JOBS = 'reservedQueueableJobs';
    public static final String RESERVED_EMAIL_INVOCATIONS = 'reservedEmailInvocations';

    private static final List<String> TRANSACTION_RESOURCES = new List<String>{
        QUERIES, QUERY_ROWS, DML_STATEMENTS, DML_ROWS, CALLOUTS, FUTURE_CALLS, QUEUEABLE_JOBS, EMAIL_INVOCATIONS
    };
    private static final Map<String, String> MAX_KEYS = new Map<String, String>{
        MAX_QUERIES => QUERIES, MAX_QUERY_ROWS => QUERY_ROWS, MAX_DML_STATEMENTS => DML_STATEMENTS, MAX_DML_ROWS => DML_ROWS,
        MAX_CALLOUTS => CALLOUTS, MAX_FUTURE_CALLS => FUTURE_CALLS, MAX_QUEUEABLE_JOBS => QUEUEABLE_JOBS,
        MAX_EMAIL_INVOCATIONS => EMAIL_INVOCATIONS
    };
    private static final Map<String, String> RESERVED_KEYS = new Map<String, String>{
        RESERVED_QUERIES => QUERIES, RESERVED_QUERY_ROWS => QUERY_ROWS, RESERVED_DML_STATEMENTS => DML_STATEMENTS,
        RESERVED_DML_ROWS => DML_ROWS, RESERVED_CALLOUTS => CALLOUTS, RESERVED_FUTURE_CALLS => FUTURE_CALLS,
        RESERVED_QUEUEABLE_JOBS => QUEUEABLE_JOBS, RESERVED_EMAIL_INVOCATIONS => EMAIL_INVOCATIONS
    };

    private Integer maxCpuMs;
    private Integer maxHeapBytes;
    private Integer maxSteps = 5000000;
    private Integer reservedCpuMs = 1000;
    private Integer reservedHeapBytes = 1000000;
    // Per-transaction resource => budget of the run, reserve, and what was used before the run started
    private Map<String, Integer> maxByResource = new Map<String, Integer>();
    private Map<String, Integer> reservedByResource = new Map<String, Integer>();
    private Map<String, Integer> usedAtBegin = new Map<String, Integer>();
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
            Boolean known = MAX_CPU_MS.equals(key) || MAX_HEAP_BYTES.equals(key) || MAX_STEPS.equals(key) ||
                RESERVED_CPU_MS.equals(key) || RESERVED_HEAP_BYTES.equals(key) || MAX_KEYS.containsKey(key) ||
                RESERVED_KEYS.containsKey(key);
            if (known && (!(value instanceof Integer) || (Integer) value < 0)) {
                throw new FjsException('The quota setting ' + key + ' must be an integer of 0 or more (got ' + value + ')');
            }
            if (MAX_KEYS.containsKey(key)) {
                maxByResource.put(MAX_KEYS.get(key), (Integer) value);
            } else if (RESERVED_KEYS.containsKey(key)) {
                reservedByResource.put(RESERVED_KEYS.get(key), (Integer) value);
            } else if (MAX_CPU_MS.equals(key)) {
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
        usedAtBegin.clear();
        for (String resource : maxByResource.keySet()) {
            usedAtBegin.put(resource, used(resource));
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
            Integer need = needs.get(resource);
            if (CPU_MS.equals(resource) || HEAP_BYTES.equals(resource)) {
                Long left = CPU_MS.equals(resource) ? cpuDeadline - Limits.getCpuTime() : heapLimit - Limits.getHeapSize();
                if (need > left) {
                    throw FjsQuota.exceeded('Not enough ' + resource + ' left for external function ' + functionName + ' (it needs ' + need + ', ' + Math.max(left, 0) + ' left)');
                }
            } else if (TRANSACTION_RESOURCES.contains(resource)) {
                checkTransactionResource(resource, need, functionName);
            } else {
                throw new FjsException('External function ' + functionName + ' declares an unknown resource: ' + resource);
            }
        }
        // The budgets and reserves apply to every call, also to resources the function does not declare
        for (String resource : budgetedResources()) {
            if (!needs.containsKey(resource)) {
                checkTransactionResource(resource, 0, functionName);
            }
        }
    }

    public void checkAfterCall() {
        for (String resource : budgetedResources()) {
            Integer reserved = reservedByResource.get(resource);
            if (reserved != null && limitOf(resource) - used(resource) < reserved) {
                throw FjsQuota.exceeded('Used the ' + resource + ' reserved for the host (' + reserved + ')');
            }
            Integer max = maxByResource.get(resource);
            if (max != null && used(resource) - usedAtBegin.get(resource) > max) {
                throw FjsQuota.exceeded('Exceeded the ' + resource + ' quota of the run (' + max + ')');
            }
        }
    }

    // A call that needs `need` of the resource must leave the reserve and stay within the budget of the run
    private void checkTransactionResource(String resource, Integer need, String functionName) {
        Integer used = used(resource);
        Integer reserved = reservedByResource.get(resource);
        Integer left = limitOf(resource) - used - (reserved == null ? 0 : reserved);
        if (need > left) {
            throw FjsQuota.exceeded('Not enough ' + resource + ' left for external function ' + functionName + ' (it needs ' + need + ', ' + Math.max(left, 0) + ' left' + (reserved == null ? '' : ' above the ' + reserved + ' reserved for the host') + ')');
        }
        Integer max = maxByResource.get(resource);
        if (max != null && used - usedAtBegin.get(resource) + need > max) {
            throw FjsQuota.exceeded('External function ' + functionName + ' would exceed the ' + resource + ' quota of the run (' + max + ')');
        }
    }

    private Set<String> budgetedResources() {
        Set<String> resources = new Set<String>(maxByResource.keySet());
        resources.addAll(reservedByResource.keySet());
        return resources;
    }

    private static Integer used(String resource) {
        switch on resource {
            when 'queries' {
                return Limits.getQueries();
            }
            when 'queryRows' {
                return Limits.getQueryRows();
            }
            when 'dmlStatements' {
                return Limits.getDmlStatements();
            }
            when 'dmlRows' {
                return Limits.getDmlRows();
            }
            when 'callouts' {
                return Limits.getCallouts();
            }
            when 'futureCalls' {
                return Limits.getFutureCalls();
            }
            when 'queueableJobs' {
                return Limits.getQueueableJobs();
            }
            when else {
                return Limits.getEmailInvocations();
            }
        }
    }

    private static Integer limitOf(String resource) {
        switch on resource {
            when 'queries' {
                return Limits.getLimitQueries();
            }
            when 'queryRows' {
                return Limits.getLimitQueryRows();
            }
            when 'dmlStatements' {
                return Limits.getLimitDmlStatements();
            }
            when 'dmlRows' {
                return Limits.getLimitDmlRows();
            }
            when 'callouts' {
                return Limits.getLimitCallouts();
            }
            when 'futureCalls' {
                return Limits.getLimitFutureCalls();
            }
            when 'queueableJobs' {
                return Limits.getLimitQueueableJobs();
            }
            when else {
                return Limits.getLimitEmailInvocations();
            }
        }
    }
}
