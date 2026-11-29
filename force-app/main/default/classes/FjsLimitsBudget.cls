/**
 * The default budget policy. Reads the Apex governor limits (CPU time and heap) and runs within them, minus the
 * margin reserved for the host.
 */
public with sharing class FjsLimitsBudget implements FjsBudgetPolicy {
    public Integer reserveCpuMs;
    public Integer reserveHeapBytes;
    private Long cpuDeadline;
    private Long heapLimit;

    public FjsLimitsBudget(Integer reserveCpuMs, Integer reserveHeapBytes) {
        this.reserveCpuMs = reserveCpuMs;
        this.reserveHeapBytes = reserveHeapBytes;
    }

    public void begin() {
        cpuDeadline = Limits.getLimitCpuTime() - reserveCpuMs;
        heapLimit = Limits.getLimitHeapSize() - reserveHeapBytes;
    }

    public void check() {
        if (Limits.getCpuTime() > cpuDeadline) {
            throw FjsBudget.exceeded('Exceeded the CPU time budget');
        }
        if (Limits.getHeapSize() > heapLimit) {
            throw FjsBudget.exceeded('Exceeded the heap budget');
        }
    }
}
