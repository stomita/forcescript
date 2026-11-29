@IsTest
private class FjsVmTest {
    /**
     * Compares ForceScript evaluation results with the expected values that tools/parser-fixtures computed
     * with Node.js (static resource FjsEvalFixtures).
     */
    @IsTest
    static void matchesNodeResults() {
        StaticResource res = [SELECT Body FROM StaticResource WHERE Name = 'FjsEvalFixtures' LIMIT 1];
        List<Object> fixtures = (List<Object>) JSON.deserializeUntyped(res.Body.toString());
        List<String> failures = new List<String>();
        FjsRuntime rt = new FjsRuntime();
        for (Object o : fixtures) {
            Map<String, Object> fx = (Map<String, Object>) o;
            String mode = (String) fx.get('mode');
            String src = (String) fx.get('src');
            Map<String, Object> inputs = (Map<String, Object>) fx.get('inputs');
            String expectedError = (String) fx.get('error');
            String label = mode + ' ' + JSON.serialize(src);
            Object actual;
            FjsException err = null;
            try {
                actual = mode == 'program' ? rt.run(src, inputs) : rt.evaluate(src, inputs);
            } catch (FjsException e) {
                err = e;
            } catch (Exception e) {
                failures.add(label + ': Apex exception ' + e.getTypeName() + ': ' + e.getMessage() + ' ' + e.getStackTraceString());
                continue;
            }
            if (expectedError != null) {
                if (err == null) {
                    failures.add(label + ': expected ' + expectedError + ', but returned ' + JSON.serialize(actual));
                } else if (err.errorKind != expectedError) {
                    failures.add(label + ': expected ' + expectedError + ', but got ' + err.errorKind + ': ' + err.getMessage());
                }
                continue;
            }
            if (err != null) {
                failures.add(label + ': error ' + err.errorKind + ': ' + err.getMessage());
                continue;
            }
            List<String> diffs = new List<String>();
            compare(actual, fx.get('result'), '$', diffs);
            if (!diffs.isEmpty()) {
                failures.add(label + ': ' + String.join(diffs, '; ') + ' actual: ' + JSON.serialize(actual));
            }
        }
        System.assert(fixtures.size() > 0, 'Expected values were not loaded');
        System.assert(failures.isEmpty(), failures.size() + ' mismatches:\n' + String.join(failures, '\n'));
    }

    private static Boolean isNumber(Object v) {
        return v instanceof Decimal;
    }

    private static void compare(Object a, Object b, String path, List<String> diffs) {
        if (diffs.size() >= 3) {
            return;
        }
        if (a == null || b == null) {
            if (a != null || b != null) {
                diffs.add(path + ': ' + JSON.serialize(a) + ' vs ' + JSON.serialize(b));
            }
            return;
        }
        if (isNumber(a) && isNumber(b)) {
            if ((Decimal) a != (Decimal) b) {
                diffs.add(path + ': ' + a + ' vs ' + b);
            }
            return;
        }
        if (a instanceof String && b instanceof String) {
            if (!((String) a).equals((String) b)) {
                diffs.add(path + ': ' + JSON.serialize(a) + ' vs ' + JSON.serialize(b));
            }
            return;
        }
        if (a instanceof Boolean && b instanceof Boolean) {
            if ((Boolean) a != (Boolean) b) {
                diffs.add(path + ': ' + a + ' vs ' + b);
            }
            return;
        }
        if (a instanceof List<Object> && b instanceof List<Object>) {
            List<Object> la = (List<Object>) a;
            List<Object> lb = (List<Object>) b;
            if (la.size() != lb.size()) {
                diffs.add(path + ': element count ' + la.size() + ' vs ' + lb.size());
                return;
            }
            for (Integer i = 0; i < la.size(); i++) {
                compare(la[i], lb[i], path + '[' + i + ']', diffs);
            }
            return;
        }
        if (a instanceof Map<String, Object> && b instanceof Map<String, Object>) {
            Map<String, Object> ma = (Map<String, Object>) a;
            Map<String, Object> mb = (Map<String, Object>) b;
            Set<String> keys = new Set<String>(ma.keySet());
            keys.addAll(mb.keySet());
            for (String k : keys) {
                if (!ma.containsKey(k) || !mb.containsKey(k)) {
                    diffs.add(path + '.' + k + ': only on one side');
                    continue;
                }
                compare(ma.get(k), mb.get(k), path + '.' + k, diffs);
            }
            return;
        }
        diffs.add(path + ': different kinds ' + JSON.serialize(a) + ' vs ' + JSON.serialize(b));
    }

    @IsTest
    static void reportsUncaughtErrorWithStack() {
        String src = 'const inner = () => { throw new TypeError("boom") }\nconst outer = () => inner()\nouter()';
        try {
            new FjsRuntime().run(src, null);
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assertEquals('TypeError', e.errorKind);
            System.assertEquals(1, e.line);
            System.assert(e.stackTrace.size() >= 3, String.valueOf(e.stackTrace));
            System.assert(e.stackTrace[0].startsWith('at inner (script:1:'), e.stackTrace[0]);
            System.assert(e.stackTrace[1].startsWith('at outer (script:2:'), e.stackTrace[1]);
            System.assert(e.formatStack().contains('TypeError: boom'), e.formatStack());
        }
    }

    @IsTest
    static void keepsOriginalStackThroughFinally() {
        String src = 'const inner = () => { throw new TypeError("boom") }\nconst log = []\ntry { inner() } finally { log.push(1) }';
        try {
            new FjsRuntime().run(src, null);
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assertEquals(1, e.line, 'The original throw position, even through finally');
            System.assert(e.stackTrace[0].startsWith('at inner (script:1:'), String.valueOf(e.stackTrace));
        }
    }

    @IsTest
    static void checksBudgetBeforeNormalCompletion() {
        FjsRuntime rt = new FjsRuntime();
        rt.maxSteps = 1;
        try {
            rt.run('return 1', null);
            System.assert(false, 'Expected the budget to run out');
        } catch (FjsException e) {
            System.assertEquals('BudgetExceeded', e.errorKind);
        }
    }

    @IsTest
    static void stopsAtStepBudget() {
        FjsRuntime rt = new FjsRuntime();
        rt.maxSteps = 5000;
        try {
            rt.run('let i = 0\ntry { while (true) { i++ } } finally { i = -1 }', null);
            System.assert(false, 'Expected the budget to run out');
        } catch (FjsException e) {
            System.assertEquals('BudgetExceeded', e.errorKind);
        }
    }

    @IsTest
    static void passesRecordsByReference() {
        Account acc = new Account(Name = 'Acme');
        Object result = new FjsRuntime().evaluate('[rec, rec]', new Map<String, Object>{ 'rec' => acc });
        List<Object> out = (List<Object>) result;
        System.assert(out[0] === acc, 'Records keep the same reference');
    }

    @IsTest
    static void cachesCompiledPrograms() {
        FjsProgram a = FjsScript.compile('return 1');
        FjsProgram b = FjsScript.compile('return 1');
        FjsProgram c = FjsScript.compileExpression('1');
        System.assert(a === b, 'The same source is returned from the cache');
        System.assert(a !== c, 'A different mode gives a different program');
        System.assertEquals(new Set<String>{ 'rows' }, FjsScript.compile('return rows.length').freeNames);
    }
}
