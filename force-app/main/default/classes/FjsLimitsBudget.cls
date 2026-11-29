/**
 * The default budget policy. Reads the Apex governor limits (CPU time and heap) and runs within them, minus the
 * margin reserved for the host.
 */
public with sharing class FjsLimitsBudget implements FjsBudgetPolicy {
    public Integer reserveCpuMs;
    public Integer reserveHeapBytes;
    private Long cpuDeadline;
    private Long heapLimit;
    // Limits.getHeapSize() takes about 0.5ms per call when the heap is large (getCpuTime takes about 2µs).
    // The heap is checked only when CPU time has advanced this much since the last heap check. Carried over across runs
    public static final Integer HEAP_CHECK_INTERVAL_MS = 10;
    private Integer lastHeapCheckCpu;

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
        if (lastHeapCheckCpu != null && cpu - lastHeapCheckCpu < HEAP_CHECK_INTERVAL_MS) {
            return;
        }
        lastHeapCheckCpu = cpu;
        if (Limits.getHeapSize() > heapLimit) {
            throw FjsBudget.exceeded('Exceeded the heap budget');
        }
    }
}
