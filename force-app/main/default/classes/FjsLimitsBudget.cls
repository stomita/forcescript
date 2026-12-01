/**
 * The default budget policy. Reads the Apex governor limits (CPU time and heap) and runs within them, minus the
 * margin reserved for the host.
 */
public with sharing class FjsLimitsBudget implements FjsBudgetPolicy {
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
}
