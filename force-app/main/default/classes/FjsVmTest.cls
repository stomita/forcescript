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
                } else if (err.name != expectedError) {
                    failures.add(label + ': expected ' + expectedError + ', but got ' + err.name + ': ' + err.getMessage());
                }
                continue;
            }
            if (err != null) {
                failures.add(label + ': error ' + err.name + ': ' + err.getMessage());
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
            System.assertEquals('TypeError', e.name);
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
    static void checksQuotaBeforeNormalCompletion() {
        FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_STEPS => 1 }));
        try {
            rt.run('return 1', null);
            System.assert(false, 'Expected the quota to run out');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
    }

    @IsTest
    static void stopsAtStepQuota() {
        FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_STEPS => 5000 }));
        try {
            rt.run('let i = 0\ntry { while (true) { i++ } } finally { i = -1 }', null);
            System.assert(false, 'Expected the quota to run out');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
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
        FjsProgram a = new FjsRuntime().compile('return 1');
        FjsProgram b = new FjsRuntime().compile('return 1');
        FjsProgram c = new FjsRuntime().compileExpression('1');
        System.assert(a === b, 'The same source is returned from the cache');
        System.assert(a !== c, 'A different mode gives a different program');
        System.assertEquals(new Set<String>{ 'rows' }, new FjsRuntime().compile('return rows.length').freeNames);
    }

    // ---- Replaceable components ----

    private class StepOnlyQuota implements FjsQuotaPolicy {
        public void end(Integer instructions) {
        }
        public Integer checks = 0;
        public Integer limitChecks;
        StepOnlyQuota(Integer limitChecks) {
            this.limitChecks = limitChecks;
        }
        public void begin() {
            checks = 0;
        }
        public void check(Integer instructions) {
            checks++;
            if (checks > limitChecks) {
                throw FjsQuota.exceeded('Exceeded the custom quota');
            }
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
        }
        public void checkAfterCall() {
        }
    }

    // Counts how often the runtime begins the quota
    private class BeginCounter implements FjsQuotaPolicy {
        public void end(Integer instructions) {
        }
        public Integer begins = 0;
        public Integer maxInstructions = 0;
        public void begin() {
            begins++;
        }
        public void check(Integer instructions) {
            maxInstructions = Math.max(maxInstructions, instructions);
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
        }
        public void checkAfterCall() {
        }
    }

    // Records begin and end, and passes checks on to a wrapped policy (or none)
    private class EndRecorder implements FjsQuotaPolicy {
        public List<String> events = new List<String>();
        public List<Integer> ends = new List<Integer>();
        public Integer lastCheck = 0;
        public Boolean throwInEnd = false;
        FjsQuotaPolicy wrapped;
        EndRecorder(FjsQuotaPolicy wrapped) {
            this.wrapped = wrapped;
        }
        public void begin() {
            events.add('begin');
            if (wrapped != null) {
                wrapped.begin();
            }
        }
        public void check(Integer instructions) {
            lastCheck = instructions;
            if (wrapped != null) {
                wrapped.check(instructions);
            }
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
            if (wrapped != null) {
                wrapped.checkResources(functionName, needs);
            }
        }
        public void checkAfterCall() {
            if (wrapped != null) {
                wrapped.checkAfterCall();
            }
        }
        public void end(Integer instructions) {
            events.add('end');
            ends.add(instructions);
            if (throwInEnd) {
                throw new MathException('end failed');
            }
        }
    }

    // An external function that throws a plain Apex exception
    private class Boom implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            throw new DmlException('boom');
        }
    }

    // An external function that starts another run on the same runtime
    private class NestedRunFn implements FjsFunction {
        public FjsRuntime rt;
        public FjsSignature signature() {
            return new FjsSignature().returns(FjsType.DECIMAL_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return rt.run('let t = 0; for (let i = 0; i < 10; i++) t += i; return t', null);
        }
    }

    private static String errorNameOf(FjsRuntime rt, String src) {
        try {
            rt.run(src, null);
            return null;
        } catch (FjsException e) {
            return e.name;
        }
    }

    @IsTest
    static void endsEveryRunOnceWithItsInstructions() {
        String loopSrc = 'let s = 0; for (let i = 0; i < 1000; i++) s += i; ';
        // A normal run: end gets the exact final count, which the last check also saw
        EndRecorder rec = new EndRecorder(null);
        FjsRuntime rt = new FjsRuntime(rec);
        System.assertEquals(499500, rt.run(loopSrc + 'return s', null));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
        System.assert(rec.ends[0] > 12000, String.valueOf(rec.ends[0]));
        System.assertEquals(rec.lastCheck, rec.ends[0], 'the check just before the result sees the final count');
        // A script error
        rec = new EndRecorder(null);
        rt = new FjsRuntime(rec);
        System.assertEquals('Error', errorNameOf(rt, loopSrc + 'throw new Error("x")'));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
        System.assert(rec.ends[0] > 12000, String.valueOf(rec.ends[0]));
        // A syntax error while compiling: begin and end, with 0 instructions
        rec = new EndRecorder(null);
        rt = new FjsRuntime(rec);
        System.assertEquals('SyntaxError', errorNameOf(rt, 'let = ;'));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
        System.assertEquals(0, rec.ends[0]);
        // The instruction limit of the default policy
        rec = new EndRecorder(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_STEPS => 5000 }));
        rt = new FjsRuntime(rec);
        System.assertEquals('QuotaExceeded', errorNameOf(rt, 'while (true) {}'));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
        System.assert(rec.ends[0] > 5000, String.valueOf(rec.ends[0]));
        // A CPU budget of the default policy
        rec = new EndRecorder(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_CPU_MS => 50 }));
        rt = new FjsRuntime(rec);
        System.assertEquals('QuotaExceeded', errorNameOf(rt, 'let n = 0; while (true) { n++ }'));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
        System.assert(rec.ends[0] > 0);
        // An external function that throws
        rec = new EndRecorder(null);
        rt = new FjsRuntime(rec).register('boom', new Boom());
        System.assertEquals('ExternalError', errorNameOf(rt, loopSrc + 'boom()'));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
        System.assert(rec.ends[0] > 12000, String.valueOf(rec.ends[0]));
    }

    @IsTest
    static void endsNestedRunsInPairs() {
        EndRecorder rec = new EndRecorder(null);
        FjsRuntime rt = new FjsRuntime(rec);
        NestedRunFn fn = new NestedRunFn();
        fn.rt = rt;
        rt.register('inner', fn);
        System.assertEquals(46, rt.run('return inner() + 1', null));
        System.assertEquals(new List<String>{ 'begin', 'begin', 'end', 'end' }, rec.events);
        System.assert(rec.ends[0] > 0 && rec.ends[1] > 0);
    }

    @IsTest
    static void reportsWhatEndThrows() {
        // After a run that returned a result: ExternalError with the cause
        EndRecorder rec = new EndRecorder(null);
        rec.throwInEnd = true;
        FjsRuntime rt = new FjsRuntime(rec);
        try {
            rt.run('return 1', null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('ExternalError', e.name);
            System.assert(e.getCause() instanceof MathException);
        }
        // After a run that already failed: the original error
        rec = new EndRecorder(null);
        rec.throwInEnd = true;
        rt = new FjsRuntime(rec);
        System.assertEquals('TypeError', errorNameOf(rt, 'null.x'));
        System.assertEquals(new List<String>{ 'begin', 'end' }, rec.events);
    }

    @IsTest
    static void compilesAndRunsWithinOneQuota() {
        BeginCounter counter = new BeginCounter();
        FjsRuntime rt = new FjsRuntime(counter);
        String src = 'let s = 0; for (let i = 0; i < 3000; i++) s += i; return s // begin count test';
        System.assertEquals(4498500, rt.run(src, null));
        System.assertEquals(1, counter.begins, 'run compiles and runs within one begin');
        System.assert(counter.maxInstructions > 0, 'the run reports its instructions');
        System.assertEquals(4498500, rt.run(src, null));
        System.assertEquals(2, counter.begins, 'a cached program also takes one begin');
        System.assertEquals(7, rt.evaluate('3 + 4 /* begin count test */', null));
        System.assertEquals(3, counter.begins, 'evaluate takes one begin');
        FjsProgram program = rt.compile('return 1 // compile begin count test');
        System.assertEquals(4, counter.begins, 'compile takes one begin of its own');
        rt.execute(program, null);
        System.assertEquals(5, counter.begins, 'execute takes one begin');
    }

    /** An example adapter that exposes instances of a host Apex class as read-only objects. */
    // A host class that lets scripts read its instances
    public class Point implements FjsHostObject {
        public Integer x;
        public Integer y;
        Point(Integer x, Integer y) {
            this.x = x;
            this.y = y;
        }
        public Object get(String name) {
            if (name.equals('x')) {
                return x;
            }
            if (name.equals('y')) {
                return y;
            }
            if (name.equals('both')) {
                return new List<Object>{ x, y };
            }
            return FjsValues.UNDEFINED;
        }
        public Boolean has(String name) {
            return name.equals('x') || name.equals('y') || name.equals('both');
        }
        public List<String> keys() {
            return new List<String>{ 'x', 'y' };
        }
    }

    // A host class that implements neither FjsHostObject nor FjsHostConstructor
    public class Opaque {
    }

    // A plugin that adds one value and one function
    private class GreetingPlugin implements FjsPlugin {
        public void apply(FjsRuntime runtime) {
            runtime.define('greeting', 'hello');
            runtime.register('shout', new Shout());
        }
    }

    private class Shout implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('s', FjsType.STRING_VALUE).returns(FjsType.STRING_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return ((String) args[0]).toUpperCase();
        }
    }

    @IsTest
    static void appliesTheGivenPlugins() {
        String src = 'return [typeof SObject, typeof isRecord, typeof sobjectType, typeof greeting, typeof shout, typeof Math]';
        System.assertEquals(
            new List<Object>{ 'object', 'function', 'function', 'undefined', 'undefined', 'object' },
            new FjsRuntime().run(src, null),
            'The default plugin is FjsSObjectPlugin'
        );
        System.assertEquals(
            new List<Object>{ 'undefined', 'undefined', 'undefined', 'undefined', 'undefined', 'object' },
            new FjsRuntime(new List<FjsPlugin>()).run(src, null)
        );
        System.assertEquals(
            new List<Object>{ 'undefined', 'undefined', 'undefined', 'string', 'function', 'object' },
            new FjsRuntime(new List<FjsPlugin>{ new GreetingPlugin() }).run(src, null)
        );
        System.assertEquals('HELLO', new FjsRuntime(new Map<String, Object>(), null, new List<FjsPlugin>{ new GreetingPlugin() }).run('return shout(greeting)', null));
    }

    @IsTest
    static void usesTheDefaultForEachArgumentNotGiven() {
        String src = 'return typeof SObject';
        System.assertEquals('object', new FjsRuntime(null, null, null).run(src, null), 'null plugins means the default plugin');
        System.assertEquals('undefined', new FjsRuntime(null, null, new List<FjsPlugin>()).run(src, null), 'An empty list applies none');
        System.assertEquals('object', new FjsRuntime(new Map<String, Object>{ FjsRuntime.STRICT_RECORD_READS => true }).run(src, null));
        InstructionLimit limiter = new InstructionLimit();
        limiter.max = 10;
        for (FjsRuntime rt : new List<FjsRuntime>{ new FjsRuntime(limiter), new FjsRuntime(null, limiter, null) }) {
            System.assertEquals('object', rt.run(src, null), 'The default plugin is applied');
            try {
                rt.run('let i = 0\nwhile (true) { i++ }', null);
                System.assert(false);
            } catch (FjsException e) {
                System.assertEquals('QuotaExceeded', e.name);
                System.assert(e.getMessage().startsWith('Exceeded 10 instructions'), e.getMessage());
            }
        }
        try {
            new FjsRuntime(new Map<String, Object>{ 'typo' => true }, null, null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('Unknown setting: typo', e.getMessage());
        }
    }

    @IsTest
    static void rejectsBadQuotaSettings() {
        Map<Map<String, Object>, String> cases = new Map<Map<String, Object>, String>{
            new Map<String, Object>{ 'maxCpu' => 1 } => 'Unknown quota setting: maxCpu',
            new Map<String, Object>{ FjsLimitsQuota.MAX_CPU_MS => '100' } => 'The quota setting maxCpuMs must be an integer of 0 or more (got 100)',
            new Map<String, Object>{ FjsLimitsQuota.MAX_STEPS => 1.5 } => 'The quota setting maxSteps must be an integer of 0 or more (got 1.5)',
            new Map<String, Object>{ FjsLimitsQuota.RESERVED_CPU_MS => -1 } => 'The quota setting reservedCpuMs must be an integer of 0 or more (got -1)',
            new Map<String, Object>{ FjsLimitsQuota.RESERVED_HEAP_BYTES => null } => 'The quota setting reservedHeapBytes must be an integer of 0 or more (got null)'
        };
        for (Map<String, Object> config : cases.keySet()) {
            try {
                new FjsLimitsQuota(config);
                System.assert(false, String.valueOf(config));
            } catch (FjsException e) {
                System.assertEquals(cases.get(config), e.getMessage());
            }
        }
    }

    @IsTest
    static void stopsAtTheCpuBudgetOfEachRun() {
        FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_CPU_MS => 100 }));
        for (Integer run = 0; run < 2; run++) {
            Integer t0 = Limits.getCpuTime();
            try {
                rt.run('let s = 0\nwhile (true) { s++ }', null);
                System.assert(false);
            } catch (FjsException e) {
                System.assertEquals('QuotaExceeded', e.name);
                System.assert(e.getMessage().startsWith('Exceeded the CPU time quota'), e.getMessage());
            }
            Integer used = Limits.getCpuTime() - t0;
            System.assert(used >= 100 && used < 1000, 'The budget is counted from the start of each run: ' + used + 'ms');
        }
        System.assertEquals(3, rt.run('return 1 + 2', null), 'A short run after an exhausted budget gets a new budget');
    }

    @IsTest
    static void rejectsUnknownSettings() {
        Map<Map<String, Object>, String> cases = new Map<Map<String, Object>, String>{
            new Map<String, Object>{ 'strictRecordRead' => true } => 'Unknown setting: strictRecordRead',
            new Map<String, Object>{ 'STRICTRECORDREADS' => true } => 'Unknown setting: STRICTRECORDREADS',
            new Map<String, Object>{ FjsRuntime.STRICT_RECORD_READS => 'true' } => 'The setting strictRecordReads must be true or false (got true)',
            new Map<String, Object>{ FjsRuntime.STRICT_RECORD_READS => null } => 'The setting strictRecordReads must be true or false (got null)'
        };
        for (Map<String, Object> config : cases.keySet()) {
            try {
                new FjsRuntime(config);
                System.assert(false, String.valueOf(config));
            } catch (FjsException e) {
                System.assertEquals(cases.get(config), e.getMessage());
            }
        }
    }

    @IsTest
    static void usesCustomQuotaPolicy() {
        StepOnlyQuota policy = new StepOnlyQuota(3);
        FjsRuntime rt = new FjsRuntime(null, policy, new List<FjsPlugin>());
        System.assertEquals(3, rt.run('return 1 + 2', null));
        try {
            rt.run('let i = 0\nwhile (true) { i++ }', null);
            System.assert(false, 'Expected the quota to run out');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
            System.assert(e.getMessage().contains('custom quota'), e.getMessage());
        }
    }

    @IsTest
    static void countsRegexWorkInTheQuota() {
        // The script runs only a few instructions; the checks come from the matching work
        StepOnlyQuota policy = new StepOnlyQuota(3);
        FjsRuntime rt = new FjsRuntime(null, policy, new List<FjsPlugin>());
        String src = 'return s.replace(/a/g, "b").length';
        System.assertEquals(500, rt.run(src, new Map<String, Object>{ 's' => 'a'.repeat(500) }));
        try {
            rt.run(src, new Map<String, Object>{ 's' => 'a'.repeat(20000) });
            System.assert(false, 'Expected the quota to run out');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
    }

    @IsTest
    static void countsCompilationInTheQuota() {
        // A large source that runs only a few instructions; the checks come from compiling it
        String src = 'let x = 0;\n' + 'x = x + 1;\n'.repeat(2000) + 'return x';
        StepOnlyQuota policy = new StepOnlyQuota(3);
        try {
            new FjsRuntime(null, policy, new List<FjsPlugin>()).run(src, null);
            System.assert(false, 'Expected the quota to run out');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
        System.assert(!FjsQuota.isActive());
        // Compiling alone counts against the runtime's quota too
        try {
            new FjsRuntime(null, new StepOnlyQuota(3), new List<FjsPlugin>()).compile(src);
            System.assert(false, 'Expected the quota to run out while compiling');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
        System.assert(!FjsQuota.isActive());
        System.assertNotEquals(null, new FjsRuntime().compile(src));
        System.assert(!FjsQuota.isActive());
        System.assertEquals(2000, new FjsRuntime(new List<FjsPlugin>()).run(src, null));
    }

    @IsTest
    static void limitsTheDepthOfJsonParse() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>());
        String src = 'try { return JSON.parse(s).length } catch (e) { return e.name + ": " + e.message }';
        Integer ok = FjsJson.MAX_PARSE_DEPTH;
        System.assertEquals(1, rt.run(src, new Map<String, Object>{ 's' => '['.repeat(ok) + '1' + ']'.repeat(ok) }));
        // Apex can parse this depth; the limit is the same as stringify's
        Object r = rt.run(src, new Map<String, Object>{ 's' => '['.repeat(2000) + ']'.repeat(2000) });
        System.assertEquals('RangeError: The JSON is nested too deeply (the limit is ' + ok + ' levels)', r);
        // What stringify accepts, parse accepts
        System.assertEquals(true, rt.run('let v = 1; for (let i = 0; i < ' + ok + '; i++) { v = [v] } return JSON.stringify(JSON.parse(JSON.stringify(v))) === JSON.stringify(v)', null));
    }

    @IsTest
    static void handlesValuesNestedThousandsOfLevelsDeep() {
        // Apex's instanceof on a bare List or Map can walk its contents, and on a value this deep that stops the
        // transaction with an error nobody can catch. Arrays and objects are FjsArray and FjsObject, so it never does
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>());
        String build = 'let o = {}\nfor (let i = 0; i < 3000; i++) o = { next: o }\nlet a = []\nfor (let i = 0; i < 3000; i++) a = [a]\n';
        System.assertEquals(
            new List<Object>{ 3000, 3000, true, 1, 1, 2, 0, true },
            rt.run(
                build +
                'let n = 0, x = o\nwhile (x.next) { x = x.next; n++ }\n' +
                'let m = 0, y = a\nwhile (y.length) { y = y[0]; m++ }\n' +
                'return [n, m, [o, a].includes(a), Object.keys({ ...o }).length, [...a].length, new Set([o, a, o]).size, a.flat(Infinity).length, Array.isArray(a)]',
                null
            )
        );
        System.assertEquals('RangeError', rt.run(build + 'try { return String(a) } catch (e) { return e.name }', null));
        System.assertEquals('TypeError', rt.run(build + 'try { return JSON.stringify(o) } catch (e) { return e.name }', null));
        try {
            rt.run(build + 'return o', null);
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assertEquals('ResultError', e.name);
        }
    }

    @IsTest
    static void countsJsonWorkInTheQuota() {
        // The script runs only a few instructions; the checks come from converting the values
        StepOnlyQuota policy = new StepOnlyQuota(3);
        FjsRuntime rt = new FjsRuntime(null, policy, new List<FjsPlugin>());
        String small = '[' + '1,'.repeat(499) + '1]';
        String large = '[' + '1,'.repeat(19999) + '1]';
        System.assertEquals(500, rt.run('return JSON.parse(s).length', new Map<String, Object>{ 's' => small }));
        System.assertEquals(1001, rt.run('return JSON.stringify(JSON.parse(s)).length', new Map<String, Object>{ 's' => small }));
        for (String src : new List<String>{ 'return JSON.parse(s).length', 'return JSON.stringify(a).length' }) {
            try {
                rt.run(src, new Map<String, Object>{ 's' => large, 'a' => JSON.deserializeUntyped(large) });
                System.assert(false, 'Expected the quota to run out: ' + src);
            } catch (FjsException e) {
                System.assertEquals('QuotaExceeded', e.name);
            }
        }
    }

    // An external function used as a sort comparator
    private class ByNumber implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('a', FjsType.DECIMAL_VALUE).param('b', FjsType.DECIMAL_VALUE).returns(FjsType.DECIMAL_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return (Decimal) args[0] - (Decimal) args[1];
        }
    }

    @IsTest
    static void sortsWithAndWithoutAComparator() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>())
            .register('byNumber', new ByNumber())
            .define('frozen', new List<Object>{ 3, 1, 2 });
        String mixed = 'const xs = [10, "9", undefined, "10", 1, "b", "B", 2]\n';
        List<Object> mixedSorted = new List<Object>{ 1, 10, '10', 2, '9', 'B', 'b', null };
        System.assertEquals(mixedSorted, rt.run(mixed + 'xs.sort(); return xs', null), 'String order, undefined last, and 10 stays before "10"');
        System.assertEquals(
            new List<Object>{ mixedSorted, 10 },
            rt.run(mixed + 'const ys = xs.toSorted(); return [ys, xs[0]]', null),
            'toSorted leaves the array as it was'
        );
        String recs = 'const rs = [{ k: 1, v: "a" }, { k: 0, v: "b" }, { k: 1, v: "c" }, { k: 0, v: "d" }]\n';
        Map<String, String> comparators = new Map<String, String>{
            'a lambda' => '(x, y) => x.k - y.k',
            'a lambda with a rest parameter' => '(...p) => p[0].k - p[1].k',
            'a function declaration' => 'byKey'
        };
        for (String what : comparators.keySet()) {
            String src = recs + 'function byKey(x, y) { return x.k - y.k }\n' +
                'const t = rs.toSorted(' + comparators.get(what) + ').map(o => o.v).join("")\n' +
                'const before = rs.map(o => o.v).join("")\n' +
                'rs.sort(' + comparators.get(what) + ')\n' +
                'return [t, before, rs.map(o => o.v).join("")]';
            System.assertEquals(new List<Object>{ 'bdac', 'abcd', 'bdac' }, rt.run(src, null), 'Stable, with ' + what);
        }
        System.assertEquals(
            new List<Object>{ new List<Object>{ 1, 3, 5, 8 }, new List<Object>{ 1, 3, 5, 8 } },
            rt.run('const xs = [5, 3, 8, 1]; const t = xs.toSorted(byNumber); xs.sort(byNumber); return [t, xs]', null),
            'An external function as the comparator'
        );
        System.assertEquals(
            new List<Object>{ new List<Object>{ 1, 2, 3 }, new List<Object>{ 3, 2, 1 }, new List<Object>{ 3, 2, 1 }, new List<Object>{ 1, 2, 3 }, new List<Object>{ 3, 1, 2 } },
            rt.run('return [frozen.toSorted(), frozen.toSorted((a, b) => b - a), frozen.toSorted((...p) => p[1] - p[0]), frozen.toSorted(byNumber), frozen]', null),
            'toSorted works on a read-only array'
        );
        for (String src : new List<String>{ 'frozen.sort()', 'frozen.sort((a, b) => a - b)', 'frozen.sort((...p) => p[0] - p[1])', 'frozen.sort(byNumber)' }) {
            try {
                rt.run(src, null);
                System.assert(false, src);
            } catch (FjsException e) {
                System.assertEquals('TypeError', e.name, src);
            }
        }
        System.assertEquals(
            'k0k999',
            rt.run('const a = []; for (let i = 0; i < 3000; i++) a.push("k" + ((i * 7919) % 3000)); a.sort(); return a[0] + a[2999]', null)
        );
    }

    @IsTest
    static void countsSortWorkInTheQuota() {
        List<Object> items = new List<Object>();
        for (Integer i = 0; i < 4000; i++) {
            items.add('k' + Math.mod(i * 7919, 4000));
        }
        Map<String, Object> inputs = new Map<String, Object>{ 'a' => items };
        StepOnlyQuota policy = new StepOnlyQuota(1000000);
        FjsRuntime rt = new FjsRuntime(null, policy, new List<FjsPlugin>());
        rt.run('return a.length', inputs);
        Integer base = policy.checks;
        rt.run('a.sort(); return a.length', inputs);
        System.assert(policy.checks - base >= 3, 'Sorting 4,000 elements without a comparator checks the quota as it goes (' + (policy.checks - base) + ' more checks)');
    }

    // How many more quota checks the script makes than a script that only receives the same inputs
    private static Integer extraChecks(String src, Map<String, Object> inputs) {
        StepOnlyQuota policy = new StepOnlyQuota(1000000);
        FjsRuntime rt = new FjsRuntime(null, policy, new List<FjsPlugin>());
        rt.run('return 1', inputs);
        Integer base = policy.checks;
        rt.run(src, inputs);
        return policy.checks - base;
    }

    @IsTest
    static void countsBuiltinWorkInTheQuota() {
        Integer n = 4000;
        // A string this long takes the split loop instead of the native split
        FjsBuiltins.nativeSplitMaxLength = 1000;
        List<Object> nums = new List<Object>();
        Map<String, Object> obj = new Map<String, Object>();
        List<Object> rows = new List<Object>();
        for (Integer i = 0; i < n; i++) {
            nums.add(i);
            obj.put('k' + i, i);
        }
        for (Integer i = 0; i < n / 4; i++) {
            rows.add(new Map<String, Object>{ 'id' => i });
        }
        Map<String, Object> inputs = new Map<String, Object>{
            'csv' => 'a,'.repeat(5000),
            'ab' => 'ab'.repeat(n),
            'nums' => nums,
            'obj' => obj,
            'rows' => rows
        };
        // The least number of extra checks each operation must make: one per 1,024 items or so (one for a single native copy).
        // The cases take the paths that loop: split of a string too long for the native split, replaceAll with a $ pattern,
        // includes of a number, Object.entries
        Map<String, Integer> cases = new Map<String, Integer>{
            'return csv.split(",").length' => 3,
            'return nums.includes(-1)' => 3,
            'return nums.slice().length' => 3,
            'return [...ab.matchAll(/a/g)].length' => 5,
            'return ab.replaceAll("a", "$&").length' => 5,
            'return Object.entries(obj).length' => 3,
            'const [h, ...r] = nums; return r.length' => 3,
            'return JSON.stringify(rows).length' => 2,
            'const m = new Map(nums.map(i => [i, i])); const before = m.size; m.clear(); return before' => 3,
            'return Object.entries({ ...obj }).length' => 4
        };
        for (String src : cases.keySet()) {
            // Only the input the case uses, so that receiving the others does not take time in every run
            Map<String, Object> used = new Map<String, Object>();
            for (String name : inputs.keySet()) {
                if (src.contains(name)) {
                    used.put(name, inputs.get(name));
                }
            }
            Integer extra = extraChecks(src, used);
            System.assert(extra >= cases.get(src), src + ': ' + extra + ' extra checks');
        }
    }

    @IsTest
    static void trimsTheWhitespaceOfJavaScript() {
        String ideo = String.fromCharArray(new List<Integer>{ 12288 });
        String pair = String.fromCharArray(new List<Integer>{ 55357, 56832 });
        String lead = ' ' + ideo + ' ' + ideo + '\t';
        String trail = ideo + ' ' + ideo + '\n' + String.fromCharArray(new List<Integer>{ 160, 65279 });
        String core = 'a' + pair + ' ' + ideo + 'b';
        String blank = ' ' + ideo + '\n' + String.fromCharArray(new List<Integer>{ 8232 });
        // Every whitespace and line terminator of ECMAScript, and two characters outside that set
        String allWs = String.fromCharArray(new List<Integer>{
            9, 10, 11, 12, 13, 32, 160, 5760, 8192, 8193, 8194, 8195, 8196, 8197, 8198, 8199, 8200, 8201, 8202,
            8232, 8233, 8239, 8287, 12288, 65279
        });
        String kept = String.fromCharArray(new List<Integer>{ 6158 }) + 'w' + String.fromCharArray(new List<Integer>{ 8203 });
        // input => [trim, trimStart, trimEnd]
        Map<String, List<String>> cases = new Map<String, List<String>>{
            lead + core + trail => new List<String>{ core, core + trail, lead + core },
            blank => new List<String>{ '', '', '' },
            '' => new List<String>{ '', '', '' },
            core => new List<String>{ core, core, core },
            lead + core => new List<String>{ core, core, lead + core },
            core + trail => new List<String>{ core, core + trail, core },
            allWs + 'w' + allWs => new List<String>{ 'w', 'w' + allWs, allWs + 'w' },
            allWs + kept + allWs => new List<String>{ kept, kept + allWs, allWs + kept }
        };
        FjsRuntime rt = new FjsRuntime();
        for (String input : cases.keySet()) {
            List<Object> r = (List<Object>) rt.run('return [s.trim(), s.trimStart(), s.trimEnd()]', new Map<String, Object>{ 's' => input });
            for (Integer k = 0; k < 3; k++) {
                System.assert(((String) r[k]).equals(cases.get(input)[k]), 'case ' + input.escapeJava() + ' #' + k + ': ' + String.valueOf(r[k]).escapeJava());
            }
        }
        System.assertEquals(new List<Object>{ 42, 1.5 }, rt.run('return [parseInt(s + "42"), parseFloat(s + "1.5")]', new Map<String, Object>{ 's' => blank }));
    }

    @IsTest
    static void splitsStrings() {
        String src =
            'const e = String.fromCharCode(55357, 56832)\n' +
            'return [\n' +
            '  "a,b,,c,".split(","), ",a".split(","), "".split(","), "abc".split("abcd"), "a.b.c".split("."), "a|b".split("|"),\n' +
            '  "a$b".split("$"), ("x" + e + "y" + e).split(e), "a,b,c".split(",", 2), "a,b".split(",", 0), "a, b, c".split(", "),\n' +
            '  "abc".split(""), "".split(""), ("a" + e).split("").map(x => x.charCodeAt(0)), "abc".split("", 2), "abc".split()]';
        String expected = '[["a","b","","c",""],["","a"],[""],["abc"],["a","b","c"],["a","b"],["a","b"],["x","y",""],["a","b"],[],["a","b","c"],' +
            '["a","b","c"],[],[97,55357,56832],["a","b"],["abc"]]';
        FjsRuntime rt = new FjsRuntime();
        System.assertEquals(expected, JSON.serialize(rt.run(src, null)));
        // Strings longer than the native split handles take the loop, with the same results (the limit is lowered here)
        FjsBuiltins.nativeSplitMaxLength = 1000;
        System.assertEquals(
            new List<Object>{ 401, '', 'a', 1601, '', 'a', 3, 2800, 1400 },
            rt.run(
                'const s = "a,b,,c,".repeat(100), l = "a,b,,c,".repeat(400)\n' +
                'const p = s.split(","), q = l.split(",")\n' +
                'return [p.length, p[p.length - 1], p[0], q.length, q[q.length - 1], q[0], l.split(",", 3).length, l.split("").length, "ab".repeat(700).split("").length]',
                null
            )
        );
    }

    @IsTest
    static void replacesAllOccurrencesOfAString() {
        System.assertEquals(
            '["axcaxc","-a-b-c-",[45,97,45,55357,45,56832,45],"ba","abbc","a$c","abc","aXc"]',
            JSON.serialize(new FjsRuntime().run(
                'const e = String.fromCharCode(55357, 56832)\n' +
                'return ["abcabc".replaceAll("b", "x"), "abc".replaceAll("", "-"), ("a" + e).replaceAll("", "-").split("").map(x => x.charCodeAt(0)),\n' +
                '  "aaa".replaceAll("aa", "b"), "abc".replaceAll("b", "$&$&"), "abc".replaceAll("b", "$$"), "abc".replaceAll("x", "y"), "abc".replaceAll("b", () => "X")]',
                null
            ))
        );
    }

    @IsTest
    static void findsStringsAndBooleansInArrays() {
        // includes(t) and indexOf(t) without a start index take a native path for strings and booleans; with a start
        // index of 0 they take the loop. Both must agree
        Id someId = Id.valueOf('001000000000001AAA');
        Map<String, Object> inputs = new Map<String, Object>{ 'ids' => new List<Object>{ someId } };
        List<Object> r = (List<Object>) new FjsRuntime().run(
            'const arr = ["a", "A", 1, true, "1", null, undefined, "true", 1.5, ids[0], [], {}]\n' +
            'const targets = ["a", "A", "B", "1", "true", true, false, "001000000000001AAA", "001000000000001", ""]\n' +
            'return targets.map(t => [arr.includes(t), arr.includes(t, 0), arr.indexOf(t), arr.indexOf(t, 0)])',
            inputs
        );
        List<Object> expected = new List<Object>{
            new List<Object>{ true, true, 0, 0 },
            new List<Object>{ true, true, 1, 1 },
            new List<Object>{ false, false, -1, -1 },
            new List<Object>{ true, true, 4, 4 },
            new List<Object>{ true, true, 7, 7 },
            new List<Object>{ true, true, 3, 3 },
            new List<Object>{ false, false, -1, -1 }
        };
        for (Integer i = 0; i < expected.size(); i++) {
            System.assertEquals(expected[i], r[i], 'target #' + i);
        }
        for (Integer i = 7; i < r.size(); i++) {
            List<Object> row = (List<Object>) r[i];
            System.assertEquals(row[1], row[0], 'includes, target #' + i);
            System.assertEquals(row[3], row[2], 'indexOf, target #' + i);
        }
        System.assertEquals(
            new List<Object>{ 2, true, false, 1 },
            new FjsRuntime().run('const a = ["x", "y", "x"]; return [a.indexOf("x", 1), [1, true].includes(true), [1].includes("1"), [1, "1"].indexOf("1")]', null)
        );
    }

    @IsTest
    static void listsTheKeysAndValuesOfObjects() {
        System.assertEquals(
            new List<Object>{ new List<Object>{ 'b', 'a', '2' }, new List<Object>{ 1, null, 3 }, 0, 0 },
            new FjsRuntime().run('const o = { b: 1, a: undefined, 2: 3 }; return [Object.keys(o), Object.values(o), Object.keys({}).length, Object.values({}).length]', null)
        );
        System.assertEquals(true, new FjsRuntime().run('const o = { x: 1 }; const k = Object.keys(o); k.push(2); return k.length === 2 && Object.keys(o).length === 1', null));
    }

    @IsTest
    static void mapsCaseWithoutTheUserLocale() {
        User u = new User(
            Alias = 'fjstr', Email = 'fjs-tr@example.com', EmailEncodingKey = 'UTF-8', LastName = 'Tr', LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'tr_TR', ProfileId = UserInfo.getProfileId(), TimeZoneSidKey = 'Europe/Istanbul',
            UserName = 'fjs-tr-' + System.now().getTime() + '@example.com'
        );
        List<Object> r;
        System.runAs(u) {
            r = (List<Object>) new FjsRuntime().run('return ["i".toUpperCase(), "I".toLowerCase(), "Istanbul".toUpperCase(), "TITLE".toLowerCase(), "abc".toUpperCase()]', null);
        }
        System.assertEquals(new List<Object>{ 'I', 'i', 'ISTANBUL', 'title', 'ABC' }, r);
    }

    @IsTest
    static void findsTheLastIndexOfASubstring() {
        String src =
            'const s = "abcabc"\n' +
            'const e = "a" + String.fromCharCode(55357, 56832) + "b" + String.fromCharCode(55357, 56832)\n' +
            'return [s.lastIndexOf(""), s.lastIndexOf("", 3), s.lastIndexOf("", 10), s.lastIndexOf("", -5),\n' +
            '  s.lastIndexOf("bc"), s.lastIndexOf("bc", 3), s.lastIndexOf("a", 0), s.lastIndexOf("a", -1), s.lastIndexOf("b", -1),\n' +
            '  s.lastIndexOf("x"), s.lastIndexOf("abc", NaN), s.lastIndexOf("abc", 2), s.lastIndexOf("abcabcd"), "".lastIndexOf(""),\n' +
            '  s.lastIndexOf("c", Infinity), s.lastIndexOf("c", "2"), s.lastIndexOf(undefined),\n' +
            '  e.lastIndexOf(String.fromCharCode(55357, 56832)), e.lastIndexOf(String.fromCharCode(56832)), e.lastIndexOf(String.fromCharCode(55357), 3)]';
        System.assertEquals(
            new List<Object>{ 6, 3, 6, 0, 4, 1, 0, 0, -1, -1, 3, 0, -1, 0, 5, 2, -1, 4, 5, 1 },
            new FjsRuntime().run(src, null)
        );
    }

    @IsTest
    static void readsHostObjects() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>());
        Point pt = new Point(3, 4);
        Map<String, Object> inputs = new Map<String, Object>{ 'p' => pt };
        System.assertEquals(new List<Object>{ 2, true }, rt.run('p.both.push(9); return [p.both.length, Array.isArray(p.both)]', inputs), 'A List the host object returns becomes a new array');
        System.assert(rt.run('return p', inputs) === pt, 'The same instance goes back to the host');
        try {
            rt.run('return 1', new Map<String, Object>{ 'o' => new Opaque() });
            System.assert(false);
        } catch (FjsException e) {
            System.assert(e.getMessage().startsWith('A value of a type ForceScript cannot handle was passed'), e.getMessage());
        }
        System.assertEquals(5, rt.run('return Math.sqrt(p.x ** 2 + p.y ** 2)', inputs));
        System.assertEquals(new List<Object>{ true, false, 'x,y' }, rt.run('return ["x" in p, "z" in p, Object.keys(p).join()]', inputs));
        System.assertEquals('{"x":3,"y":4,"z":1}', rt.run('return JSON.stringify({ ...p, z: 1 })', inputs));
        System.assertEquals('TypeError', rt.run('try { p.x = 1 } catch (e) { return e.name }', inputs));
    }

    // Runs a script on the same runtime from inside an external function
    private class NestedRun implements FjsFunction {
        public FjsRuntime rt;
        public FjsSignature signature() {
            return new FjsSignature().param('x', FjsType.DECIMAL_VALUE).returns(FjsType.DECIMAL_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return rt.evaluate('x * 10', new Map<String, Object>{ 'x' => args[0] });
        }
    }

    private class PointConstructor implements FjsHostConstructor {
        public String constructorName() {
            return 'Point';
        }
        public Object construct(List<Object> args) {
            return new Map<String, Object>{ 'x' => args[0], 'y' => args[1] };
        }
        public Boolean isInstance(Object value) {
            return false;
        }
    }

    @IsTest
    static void definesValuesAndConstructors() {
        List<Object> hostList = new List<Object>{ 1, 2 };
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>()).define('base', hostList).define('Point', new PointConstructor());
        System.assertEquals(
            new List<Object>{ 2, true, 3 },
            rt.run('const p = new Point(1, 2); return [base.length, Array.isArray(base), p.x + p.y]', null)
        );
    }

    // Keeps the arguments it was given
    private class RecordingConstructor implements FjsHostConstructor {
        public List<Object> received;
        public String constructorName() {
            return 'Rec';
        }
        public Object construct(List<Object> args) {
            received = args;
            return 1;
        }
        public Boolean isInstance(Object value) {
            return false;
        }
    }

    @IsTest
    static void passesHostValuesToHostConstructors() {
        RecordingConstructor ctor = new RecordingConstructor();
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>()).define('Rec', ctor);
        rt.run('new Rec({ a: 1, b: undefined, c: [2, undefined], d: { e: undefined } }, [3], undefined)', null);
        System.assertEquals(3, ctor.received.size());
        Map<String, Object> first = (Map<String, Object>) ctor.received[0];
        System.assertEquals(new Set<String>{ 'a', 'c', 'd' }, first.keySet(), 'A property whose value is undefined is left out');
        System.assertEquals(new List<Object>{ 2, null }, first.get('c'));
        System.assertEquals(new Map<String, Object>(), first.get('d'), 'At any depth');
        System.assertEquals(new List<Object>{ 3 }, ctor.received[1]);
        System.assertEquals(null, ctor.received[2]);
        try {
            rt.run('new Rec({ f: () => 1 })', null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('TypeError', e.name);
            System.assert(e.getMessage().contains('argument 1 of new Rec'), e.getMessage());
        }
    }

    // Keeps the argument it was given
    private class Capture implements FjsFunction {
        public Object received;
        public FjsSignature signature() {
            return new FjsSignature().param('v', FjsType.ANY_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            received = args[0];
            return null;
        }
    }

    @IsTest
    static void leavesOutKeysWhoseValueIsUndefinedWhenPassingToTheHost() {
        Capture cap = new Capture();
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>()).register('capture', cap);
        String value = '{ a: 1, b: undefined, c: [undefined], d: { e: undefined }, m: new Map([["k", undefined], ["j", 2]]) }';
        Map<String, Object> expected = new Map<String, Object>{
            'a' => 1, 'c' => new List<Object>{ null }, 'd' => new Map<String, Object>(), 'm' => new Map<String, Object>{ 'j' => 2 }
        };
        rt.run('capture(' + value + ')', null);
        System.assertEquals(expected, cap.received, 'An argument of an external function');
        System.assertEquals(expected, rt.run('return ' + value, null), 'The result');
        System.assertEquals(
            expected,
            rt.run('return ' + value, null, new FjsSignature().returns(FjsType.OBJECT_MAP)),
            'A declared result'
        );
    }

    @IsTest
    static void rejectsUndeclaredResultsTheHostCannotTake() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>());
        Map<String, String> cases = new Map<String, String>{
            'return () => 1' => 'Cannot pass a function value (a function, an error value, a builtin object and so on) to the result',
            'return [1, Infinity]' => 'Cannot pass Infinity or NaN to the result',
            'return { e: new Error("x") }' => 'Cannot pass a object value (a function, an error value, a builtin object and so on) to the result'
        };
        for (String src : cases.keySet()) {
            try {
                rt.run(src, null);
                System.assert(false, src);
            } catch (FjsException e) {
                System.assertEquals('ResultError', e.name, src);
                System.assertEquals(cases.get(src), e.getMessage(), src);
            }
        }
    }

    @IsTest
    static void definedValuesAreReadOnlyInEveryRun() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>()).define('conf', new Map<String, Object>{
            'limits' => new Map<String, Object>{ 'max' => 10 },
            'tags' => new List<Object>{ 'a', new Map<String, Object>{ 'b' => 1 } },
            'ids' => new Set<String>{ 'x' }
        });
        Map<String, String> attempts = new Map<String, String>{
            'conf.limits.max = 99' => 'Cannot modify a read-only object',
            'delete conf.limits' => 'Cannot modify a read-only object',
            'Object.assign(conf.limits, { max: 1 })' => 'Cannot modify a read-only object',
            'conf.tags.push("c")' => 'Cannot modify a read-only array (push)',
            'conf.tags[0] = "z"' => 'Cannot modify a read-only array',
            'conf.tags.sort()' => 'Cannot modify a read-only array (sort)',
            'conf.tags[1].b = 2' => 'Cannot modify a read-only object',
            'conf.ids.add("y")' => 'Cannot modify a read-only Set (add)',
            'conf.ids.clear()' => 'Cannot modify a read-only Set (clear)'
        };
        for (String src : attempts.keySet()) {
            try {
                rt.run(src, null);
                System.assert(false, src);
            } catch (FjsException e) {
                System.assertEquals('TypeError', e.name, src);
                System.assert(e.getMessage().contains(attempts.get(src)), src + ': ' + e.getMessage());
            }
        }
        System.assertEquals(
            new List<Object>{ 10, 'a', 1, true, true, true, 11 },
            rt.run('const copy = { ...conf.limits }; copy.max += 1; return [conf.limits.max, conf.tags[0], conf.ids.size, Object.isFrozen(conf), Object.isFrozen(conf.tags), conf.ids.has("x"), copy.max]', null),
            'Nothing a run tried changed the defined value, and copies of it can be changed'
        );
    }

    // A custom policy that limits the number of instructions, with a limit the test can change between runs
    private class InstructionLimit implements FjsQuotaPolicy {
        public void end(Integer instructions) {
        }
        public Integer max = 5000000;
        public void begin() {
        }
        public void check(Integer instructions) {
            if (instructions > max) {
                throw FjsQuota.exceeded('Exceeded ' + max + ' instructions');
            }
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
        }
        public void checkAfterCall() {
        }
    }

    @IsTest
    static void reusesTheMachineAcrossRuns() {
        InstructionLimit limiter = new InstructionLimit();
        FjsRuntime rt = new FjsRuntime(limiter);
        System.assertEquals(3, rt.evaluate('a + b', new Map<String, Object>{ 'a' => 1, 'b' => 2 }));
        System.assertEquals('undefined', rt.evaluate('typeof b', new Map<String, Object>{ 'a' => 1 }), 'Inputs of the previous run are not visible');
        try {
            rt.evaluate('b', null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('ReferenceError', e.name);
        }
        rt.define('k', 5);
        System.assertEquals(6, rt.evaluate('k + 1', null), 'A define after a run takes effect from the next run');
        NestedRun nested = new NestedRun();
        nested.rt = rt;
        rt.register('inner', nested);
        System.assertEquals(new List<Object>{ 10, 20, 30 }, rt.run('const xs = [1, 2, 3].map(x => inner(x))\nreturn xs', null), 'The outer run continues after a nested run');
        try {
            rt.run('const xs = [1, 2]\nreturn xs.map(x => { if (x === 2) throw new Error("boom"); return x })', null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('Error', e.name);
        }
        limiter.max = 50;
        try {
            rt.run('let i = 0\nwhile (true) { i++ }', null);
            System.assert(false);
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
        limiter.max = 5000000;
        System.assertEquals(55, rt.run('let s = 0\nfor (let i = 1; i <= 10; i++) s += i\nreturn s', null), 'A run after an error or an exhausted quota starts from a clean state');
    }

    // A string of 5,000,001 characters: doubling it passes the Apex limit of 10,000,000 characters by 2
    private static final String HALF_LIMIT = 'const r = "x".repeat(1000000)\nlet s = r + r + r + r + r + "x"\n';

    private static Object runLong(String src) {
        return new FjsRuntime(new List<FjsPlugin>()).run(HALF_LIMIT + src, null);
    }

    @IsTest
    static void repeatsUpToTheStringLimit() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>());
        System.assertEquals(1500000, rt.run('return "x".repeat(1500000).length', null), 'Longer than the old cap of 1,000,000 characters');
        System.assertEquals(
            new List<Object>{ 'RangeError', 'Invalid string length', 'RangeError', 'Invalid string length' },
            rt.run('const r = []\nfor (const f of [() => "x".repeat(10000001), () => "abc".repeat(3333334)]) { try { f() } catch (e) { r.push(e.name, e.message) } }\nreturn r', null),
            'Refused before it is built'
        );
    }

    @IsTest
    static void turnsTooLongConcatenationIntoARangeError() {
        System.assertEquals(
            new List<Object>{ 'RangeError', 'Invalid string length', 5000001 },
            runLong('try { s = s + s; return "no" } catch (e) { return [e.name, e.message, s.length] }')
        );
    }

    @IsTest
    static void runsFinallyAfterATooLongString() {
        System.assertEquals(
            new List<Object>{ 1, 'RangeError' },
            runLong('let f = 0\ntry { try { s = s + s } finally { f = 1 } } catch (e) { return [f, e.name] }')
        );
    }

    @IsTest
    static void turnsTooLongStringsInCallbacksIntoRangeErrors() {
        System.assertEquals('RangeError', runLong('try { return [1].map(() => s + s)[0].length } catch (e) { return e.name }'), 'map callback');
    }

    @IsTest
    static void turnsTooLongStringsInNestedRunsIntoRangeErrors() {
        System.assertEquals('RangeError', runLong('try { return "a".replace(/a/, () => s + s).length } catch (e) { return e.name }'), 'replace callback (nested run)');
    }

    @IsTest
    static void reportsAnUncaughtTooLongStringToTheHost() {
        try {
            runLong('s = s + s');
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assertEquals('RangeError', e.name);
            System.assertEquals(3, e.line);
            System.assert(e.getMessage().contains('Invalid string length'), e.getMessage());
        }
    }

    // ---- Exceptions of host code and of ForceScript itself ----

    private class Explode implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().returns(FjsType.NONE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            throw new DmlException('database is down');
        }
    }

    private class Mark implements FjsFunction {
        public Integer calls = 0;
        public FjsSignature signature() {
            return new FjsSignature().returns(FjsType.NONE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            calls++;
            return null;
        }
    }

    private class FaultyObject implements FjsHostObject {
        public Object get(String name) {
            String missing;
            return missing.length();
        }
        public Boolean has(String name) {
            return true;
        }
        public List<String> keys() {
            return new List<String>();
        }
    }

    private class FaultyConstructor implements FjsHostConstructor {
        public String constructorName() {
            return 'Faulty';
        }
        public Object construct(List<Object> args) {
            throw new MathException('cannot build');
        }
        public Boolean isInstance(Object value) {
            return false;
        }
    }

    private class FaultyPolicy implements FjsQuotaPolicy {
        public void end(Integer instructions) {
        }
        public void begin() {
        }
        public void check(Integer instructions) {
            throw new ListException('policy broke');
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
        }
        public void checkAfterCall() {
        }
    }

    private static FjsException runFailing(FjsRuntime rt, String src, Map<String, Object> inputs) {
        try {
            rt.run(src, inputs);
        } catch (FjsException e) {
            return e;
        }
        System.assert(false, 'Expected an error: ' + src);
        return null;
    }

    @IsTest
    static void endsTheRunWithExternalErrorWhenAnExternalFunctionThrows() {
        Mark mark = new Mark();
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>()).register('explode', new Explode()).register('mark', mark);
        FjsException e = runFailing(rt, 'let r = 0\ntry {\n  explode()\n} catch (x) {\n  r = 1\n} finally {\n  mark()\n}\nreturn r', null);
        System.assertEquals('ExternalError', e.name);
        System.assert(e.getMessage().startsWith('External function explode threw System.DmlException: database is down'), e.getMessage());
        System.assertEquals(3, e.line, e.getMessage());
        System.assert(e.getCause() instanceof DmlException);
        System.assertEquals(true, e.externalCalled);
        System.assertEquals(0, mark.calls, 'Neither catch nor finally runs');
        System.assert(!e.stackTrace.isEmpty());
    }

    @IsTest
    static void endsTheRunWithExternalErrorWhenHostObjectsOrConstructorsThrow() {
        FjsRuntime rt = new FjsRuntime(new List<FjsPlugin>()).define('Faulty', new FaultyConstructor());
        FjsException e = runFailing(rt, 'try { return o.x } catch (x) { return "caught" }', new Map<String, Object>{ 'o' => new FaultyObject() });
        System.assertEquals('ExternalError', e.name);
        System.assert(e.getCause() instanceof NullPointerException);
        System.assertEquals(1, e.line);
        e = runFailing(rt, 'try { return new Faulty() } catch (x) { return "caught" }', null);
        System.assertEquals('ExternalError', e.name);
        System.assert(e.getMessage().startsWith('Host constructor Faulty threw System.MathException: cannot build'), e.getMessage());
        System.assert(e.getCause() instanceof MathException);
    }

    @IsTest
    static void endsTheRunWithExternalErrorWhenTheQuotaPolicyThrows() {
        FjsRuntime rt = new FjsRuntime(new FaultyPolicy());
        FjsException e = runFailing(rt, 'let s = 0\nfor (let i = 0; i < 5000; i++) s += i\nreturn s', null);
        System.assertEquals('ExternalError', e.name);
        System.assert(e.getMessage().startsWith('The quota policy threw System.ListException: policy broke'), e.getMessage());
        System.assert(e.getCause() instanceof ListException);
    }

    @IsTest
    static void describesAnInternalError() {
        // No script can make ForceScript itself fail on purpose, so this checks the error the VM builds for one
        NullPointerException cause = new NullPointerException();
        cause.setMessage('broken state');
        FjsException e = FjsException.internalError(cause);
        System.assertEquals('InternalError', e.name);
        System.assertEquals('Internal error: System.NullPointerException: broken state', e.getMessage());
        System.assert(e.getCause() === cause);
        e.addPosition(new FjsRuntime().compile('let a = 1\nreturn a'), 10, new List<String>{ 'at main (script:2:1)' });
        System.assertEquals(2, e.line);
        System.assertEquals('Internal error: System.NullPointerException: broken state (2:1)', e.getMessage());
        System.assertEquals(new List<String>{ 'at main (script:2:1)' }, e.stackTrace);
    }
}
