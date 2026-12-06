@IsTest
private class FjsTransactionQuotaTest {
    // Inserts one account; declares what it uses only when declared is set
    private class InsertAccount implements FjsFunction {
        public Integer calls = 0;
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            calls++;
            insert new Account(Name = 'Quota ' + calls);
            return null;
        }
    }

    private class DeclaredInsert implements FjsFunction, FjsUsage {
        public Integer calls = 0;
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{ FjsLimitsQuota.DML_STATEMENTS => 1, FjsLimitsQuota.DML_ROWS => 1 };
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            calls++;
            insert new Account(Name = 'Declared');
            return null;
        }
    }

    // Runs one query, declaring it or not
    private class CountAccounts implements FjsFunction, FjsUsage {
        public Boolean declares = true;
        public FjsSignature signature() {
            return new FjsSignature().returns(FjsType.DECIMAL_VALUE);
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return declares ? new Map<String, Integer>{ FjsLimitsQuota.QUERIES => 1 } : null;
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return [SELECT COUNT() FROM Account];
        }
    }

    private class Explode implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            throw new ListException('broken');
        }
    }

    private class CountingPolicy implements FjsQuotaPolicy {
        public Integer before = 0;
        public Integer after = 0;
        public void begin() {
        }
        public void check(Integer instructions) {
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
            before++;
        }
        public void checkAfterCall() {
            after++;
        }
        public void end(Integer instructions) {
        }
    }

    private static FjsRuntime readOnly() {
        return new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{
            FjsLimitsQuota.MAX_DML_STATEMENTS => 0,
            FjsLimitsQuota.MAX_DML_ROWS => 0
        }));
    }

    private static FjsException runFailing(FjsRuntime rt, String src) {
        try {
            rt.run(src, null);
        } catch (FjsException e) {
            return e;
        }
        System.assert(false, 'Expected an error: ' + src);
        return null;
    }

    @IsTest
    static void aBudgetStopsADeclaredCallBeforeItRuns() {
        DeclaredInsert fn = new DeclaredInsert();
        FjsException e = runFailing(readOnly().register('save', fn), 'save()');
        System.assertEquals('QuotaExceeded', e.name);
        System.assert(e.getMessage().contains('save would exceed the dml'), e.getMessage());
        System.assertEquals(0, fn.calls, 'The function is not called');
        System.assertEquals(0, [SELECT COUNT() FROM Account]);
    }

    @IsTest
    static void undeclaredUseIsCaughtRightAfterTheCall() {
        InsertAccount fn = new InsertAccount();
        FjsException e = runFailing(readOnly().register('save', fn), 'save(); return "not reached"');
        System.assertEquals('QuotaExceeded', e.name);
        System.assert(e.getMessage().contains('quota of the run (0)'), e.getMessage());
        System.assertEquals(1, fn.calls);
        System.assertEquals(1, [SELECT COUNT() FROM Account], 'The DML has run; rolling it back is up to the host');
    }

    @IsTest
    static void theBudgetCountsFromTheStartOfEachRun() {
        insert new Account(Name = 'Before');
        FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_DML_STATEMENTS => 1 }))
            .register('save', new DeclaredInsert());
        rt.run('save()', null);
        rt.run('save()', null);
        FjsException e = runFailing(rt, 'save(); save()');
        System.assert(e.getMessage().contains('would exceed the dmlStatements quota of the run (1)'), e.getMessage());
    }

    @IsTest
    static void reservesAreLeftForTheHost() {
        Integer left = Limits.getLimitQueries() - Limits.getQueries();
        CountAccounts fn = new CountAccounts();
        FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.RESERVED_QUERIES => left - 1 }))
            .register('count', fn);
        rt.run('return count()', null);
        FjsException e = runFailing(rt, 'return count()');
        System.assert(e.getMessage().contains('Not enough queries left for external function count (it needs 1, 0 left above the ' + (left - 1) + ' reserved for the host)'), e.getMessage());

        // A function that declares nothing passes the check before the call, and is stopped right after it
        fn.declares = false;
        rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.RESERVED_QUERIES => left - 1 }))
            .register('count', fn);
        e = runFailing(rt, 'return count()');
        System.assert(e.getMessage().contains('Used the queries reserved for the host (' + (left - 1) + ')'), e.getMessage());
    }

    @IsTest
    static void thePolicyIsAskedAroundEveryCallInBothModes() {
        CountingPolicy policy = new CountingPolicy();
        FjsRuntime rt = new FjsRuntime(policy).register('save', new InsertAccount()).register('explode', new Explode());
        rt.run('save(); save()', null);
        System.assertEquals(2, policy.before, 'Also before a function without FjsUsage');
        System.assertEquals(2, policy.after);
        rt.evaluate('save()', null);
        System.assertEquals(3, policy.after, 'Expression mode too');
        runFailing(rt, 'explode()');
        System.assertEquals(4, policy.before);
        System.assertEquals(3, policy.after, 'Not after a function that throws');
    }

    @IsTest
    static void rejectsInvalidSettings() {
        try {
            new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.RESERVED_DML_ROWS => -1 });
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assert(e.getMessage().contains('reservedDmlRows must be an integer of 0 or more'), e.getMessage());
        }
    }
}
