@IsTest
private class FjsRollbackTest {
    // Whether the run's savepoint was active when Callout was called
    private static Boolean savepointWasActive;

    private static FjsRuntime runtime() {
        return new FjsRuntime()
            .register('save', new Save())
            .register('saveUndeclared', new SaveUndeclared())
            .register('explode', new Explode())
            .register('callout', new Callout())
            .register('upper', new Upper());
    }

    private static Integer saved() {
        return [SELECT COUNT() FROM Account WHERE Name LIKE 'Rollback %'];
    }

    private static String errorNameOf(FjsRuntime rt, String script) {
        try {
            rt.run(script, null);
        } catch (FjsException e) {
            return e.name;
        }
        return null;
    }

    @IsTest
    static void keepsDmlWhenTheRunSucceeds() {
        Integer before = Limits.getDmlStatements();
        runtime().run('save([new SObject.Account({ Name: "Rollback A" })])', null);
        System.assertEquals(1, saved());
        // The insert, plus setting and releasing the savepoint
        System.assertEquals(3, Limits.getDmlStatements() - before);
    }

    @IsTest
    static void keepsDmlWhenTheScriptCatchesTheError() {
        runtime().run('save([new SObject.Account({ Name: "Rollback A" })]); try { null.x } catch (e) {}', null);
        System.assertEquals(1, saved());
    }

    @IsTest
    static void rollsBackWhenTheScriptFails() {
        FjsRuntime rt = runtime();
        System.assertEquals('Error', errorNameOf(rt, 'save([new SObject.Account({ Name: "Rollback A" })]); save([new SObject.Account({ Name: "Rollback B" })]); throw new Error("x")'));
        System.assertEquals(0, saved());
        // The savepoint is released: a later run that makes a callout is not blocked
        System.assertEquals(null, errorNameOf(rt, 'callout()'));
    }

    @IsTest
    static void rollsBackOnQuotaAndExternalErrors() {
        FjsRuntime limited = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_STEPS => 2000 }))
            .register('save', new Save());
        try {
            limited.run('save([new SObject.Account({ Name: "Rollback A" })]); while (true) {}', null);
            System.assert(false, 'expected QuotaExceeded');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
        System.assertEquals('ExternalError', errorNameOf(runtime(), 'save([new SObject.Account({ Name: "Rollback B" })]); explode()'));
        System.assertEquals(0, saved());
    }

    @IsTest
    static void keepsTheHostSavepoint() {
        Savepoint hostSavepoint = Database.setSavepoint();
        insert new Account(Name = 'Rollback Host');
        System.assertEquals('Error', errorNameOf(runtime(), 'save([new SObject.Account({ Name: "Rollback A" })]); throw new Error("x")'));
        System.assertEquals(1, saved());
        Database.rollback(hostSavepoint);
        System.assertEquals(0, saved());
    }

    @IsTest
    static void rollsBackDmlOfFunctionsWithoutUsage() {
        System.assertEquals('Error', errorNameOf(runtime(), 'saveUndeclared("Rollback A"); throw new Error("x")'));
        System.assertEquals(0, saved());
    }

    @IsTest
    static void releasesAnUnusedSavepointBeforeCallouts() {
        // The savepoint set before upper() is released before the callout, since upper() declares no DML
        System.assertEquals(null, errorNameOf(runtime(), 'upper("a"); callout()'));
        System.assertEquals(false, savepointWasActive);
    }

    @IsTest
    static void keepsTheSavepointBeforeCalloutsAfterAFunctionThatMayDoDml() {
        // saveUndeclared() has no FjsUsage, so it may do DML: the savepoint stays, and the run can still roll back
        System.assertEquals('Error', errorNameOf(runtime(), 'saveUndeclared("Rollback A"); callout(); throw new Error("x")'));
        System.assertEquals(true, savepointWasActive);
        System.assertEquals(0, saved());
    }

    @IsTest
    static void expressionModeSetsNoSavepoint() {
        FjsRuntime rt = runtime();
        Integer before = Limits.getDmlStatements();
        for (Integer i = 0; i < 20; i++) {
            System.assertEquals('AB', rt.evaluate('upper(s)', new Map<String, Object>{ 's' => 'ab' }));
        }
        rt.evaluate('save([new SObject.Account({ Name: "Rollback A" })])', null);
        System.assertEquals(1, Limits.getDmlStatements() - before);
        try {
            rt.evaluate('save([new SObject.Account({ Name: "Rollback B" })]) ?? null.x', null);
        } catch (FjsException e) {
            System.assertEquals('TypeError', e.name);
        }
        System.assertEquals(2, saved());
    }

    // ---- External functions ----

    private class Save implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature().param('records', FjsType.SOBJECT_LIST);
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            Integer n = ((List<SObject>) args[0]).size();
            return new Map<String, Integer>{ FjsLimitsQuota.DML_STATEMENTS => n == 0 ? 0 : 1, FjsLimitsQuota.DML_ROWS => n };
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            List<SObject> records = (List<SObject>) args[0];
            if (!records.isEmpty()) {
                insert records;
            }
            return null;
        }
    }

    private class SaveUndeclared implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('name', FjsType.STRING_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            insert new Account(Name = (String) args[0]);
            return null;
        }
    }

    private class Explode implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            throw new IllegalArgumentException('boom');
        }
    }

    // Stands in for a function that makes a callout: records whether the run's savepoint was active when called
    private class Callout implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{ FjsLimitsQuota.CALLOUTS => 1 };
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            savepointWasActive = FjsQuota.savepointStatementsNeeded() < FjsQuota.SAVEPOINT_DML_STATEMENTS;
            return null;
        }
    }

    // Declares its usage without DML, so it does not keep the savepoint before a callout
    private class Upper implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature().param('s', FjsType.STRING_VALUE).returns(FjsType.STRING_VALUE);
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return ((String) args[0]).toUpperCase();
        }
    }
}
