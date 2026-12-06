@IsTest
private class FjsRecordsTest {
    @TestSetup
    static void setup() {
        Account a = new Account(Name = 'Acme', NumberOfEmployees = 10);
        insert a;
        insert new List<Contact>{
            new Contact(LastName = 'Smith', AccountId = a.Id),
            new Contact(LastName = 'Jones', AccountId = a.Id)
        };
    }

    private static Account queried() {
        return [SELECT Id, Name, NumberOfEmployees, Owner.Name, (SELECT Id, LastName FROM Contacts ORDER BY LastName) FROM Account LIMIT 1];
    }

    private static Object run(String src, Map<String, Object> inputs) {
        return new FjsRuntime().run(src, inputs);
    }

    private static String errorNameOf(FjsRuntime rt, String src, Map<String, Object> inputs) {
        try {
            rt.run(src, inputs);
        } catch (FjsException e) {
            return e.name;
        }
        return null;
    }

    @IsTest
    static void readsAggregateResults() {
        List<AggregateResult> rows = [
            SELECT LastName n, COUNT(Id) c, MAX(Email) m, AccountId FROM Contact GROUP BY LastName, AccountId ORDER BY LastName
        ];
        List<Object> r = (List<Object>) run(
            'return [rows.length, rows.map(x => [x.n, x.c, x.m, x.AccountId === acc, x.missing]), Object.keys(rows[0]), "c" in rows[0], "x" in rows[0], JSON.stringify({ ...rows[0], AccountId: 0 })]',
            new Map<String, Object>{ 'rows' => rows, 'acc' => (String) queried().Id }
        );
        System.assertEquals(2, r[0]);
        System.assertEquals(new List<Object>{ 'Jones', 1, null, true, null }, ((List<Object>) r[1])[0], 'An alias, a grouped field, a null column and a missing column');
        System.assertEquals(new Set<String>{ 'n', 'c', 'm', 'AccountId' }, new Set<String>((List<String>) JSON.deserialize(JSON.serialize(r[2]), List<String>.class)), 'Columns whose value is null are included as columns of the aggregate result');
        System.assertEquals(new List<Object>{ true, false }, new List<Object>{ r[3], r[4] });
        System.assertEquals('{"n":"Jones","c":1,"m":null,"AccountId":0}', r[5]);
        FjsRuntime strict = new FjsRuntime(new Map<String, Object>{ FjsRuntime.STRICT_RECORD_READS => true });
        System.assertEquals('TypeError', errorNameOf(strict, 'return rows[0].missing', new Map<String, Object>{ 'rows' => rows }));
    }

    @IsTest
    static void readsFieldsAndRelationships() {
        Account acc = queried();
        List<Object> r = (List<Object>) run(
            'return [rec.Name, rec.NumberOfEmployees + 1, rec.Industry, "Industry" in rec, "Name" in rec, typeof rec.Owner.Name, ' +
            'rec.Contacts.length, rec.Contacts.map(c => c.LastName), rec.Opportunities, rec.Typo, typeof rec.Id, rec.Id === id]',
            new Map<String, Object>{ 'rec' => acc, 'id' => String.valueOf(acc.Id) }
        );
        System.assertEquals('Acme', r[0]);
        System.assertEquals(11, r[1]);
        System.assertEquals(null, r[2], 'A field that was not queried is undefined (null for the host)');
        System.assertEquals(false, r[3]);
        System.assertEquals(true, r[4]);
        System.assertEquals('string', r[5]);
        System.assertEquals(2, r[6]);
        System.assertEquals(new List<Object>{ 'Jones', 'Smith' }, r[7]);
        System.assertEquals(null, r[8], 'A child relationship that was not queried is undefined');
        System.assertEquals(null, r[9]);
        System.assertEquals('string', r[10]);
        System.assertEquals(true, r[11]);
    }

    @IsTest
    static void recordsAreReadOnlyForScripts() {
        Map<String, Object> inputs = new Map<String, Object>{ 'rec' => queried() };
        FjsRuntime rt = new FjsRuntime();
        System.assertEquals('TypeError', errorNameOf(rt, 'rec.Name = "x"', inputs));
        System.assertEquals('TypeError', errorNameOf(rt, 'rec.Contacts.push(1)', inputs));
        System.assertEquals('TypeError', errorNameOf(rt, 'rec.Contacts[0] = 1', inputs));
        System.assertEquals('TypeError', errorNameOf(rt, 'delete rec.Contacts[0]', inputs));
        System.assertEquals('TypeError', errorNameOf(rt, 'rec.Contacts.sort((a, b) => 0)', inputs));
        System.assertEquals(true, rt.run('return Object.isFrozen(rec)', inputs));
        System.assertEquals(
            new List<Object>{ true, false, 3, 2 },
            rt.run('const copy = [...rec.Contacts]; copy.push(1); return [Object.isFrozen(rec.Contacts), Object.isFrozen(copy), copy.length, rec.Contacts.length]', inputs),
            'A copy of the array of a child relationship can be modified'
        );
    }

    @IsTest
    static void readsStrictlyWhenConfigured() {
        Map<String, Object> inputs = new Map<String, Object>{ 'rec' => queried() };
        FjsRuntime rt = new FjsRuntime(new Map<String, Object>{ FjsRuntime.STRICT_RECORD_READS => true });
        System.assertEquals('TypeError', errorNameOf(rt, 'return rec.Industry', inputs));
        System.assertEquals('TypeError', errorNameOf(rt, 'return rec.Nmae', inputs));
        System.assertEquals('Acme', rt.run('return rec.Name', inputs));
        System.assertEquals(null, rt.run('return { ...rec }.Industry', inputs), 'A spread result is a plain object');
        System.assertEquals('undefined', new FjsRuntime().run('return typeof rec.Industry', inputs), 'The setting belongs to the runtime that was given it');
    }

    @IsTest
    static void keysSpreadAndJson() {
        Map<String, Object> inputs = new Map<String, Object>{ 'rec' => queried() };
        List<Object> keys = (List<Object>) run('return Object.keys(rec)', inputs);
        System.assert(keys.contains('Name') && keys.contains('Id') && keys.contains('Owner'), String.valueOf(keys));
        System.assert(!keys.contains('Contacts'), 'Child relationships are not included');
        Map<String, Object> spread = (Map<String, Object>) run('return { ...rec, Extra: 1 }', inputs);
        System.assertEquals('Acme', spread.get('Name'));
        System.assertEquals(1, spread.get('Extra'));
        String json = (String) run('return JSON.stringify({ Name: rec.Name, n: rec.NumberOfEmployees })', inputs);
        System.assertEquals('{"Name":"Acme","n":10}', json);
    }

    @IsTest
    static void constructsRecordsWithoutDml() {
        Account acc = queried();
        List<Object> r = (List<Object>) run(
            'const a = new SObject.Account({ Name: "New", NumberOfEmployees: 5, Industry: undefined })\n' +
            'const t = "Contact"\n' +
            'const c = new SObject[t]({ LastName: "L", AccountId: rec.Id })\n' +
            'const copy = new SObject.Account(rec, { Name: "Copy", NumberOfEmployees: undefined })\n' +
            'return [a, isRecord(a), sobjectType(c), a instanceof SObject.Account, c instanceof SObject.Account, "Account" in SObject, SObject.Typo, copy, typeof SObject.Account]',
            new Map<String, Object>{ 'rec' => acc }
        );
        Account a = (Account) r[0];
        System.assertEquals('New', a.Name);
        System.assertEquals(5, a.NumberOfEmployees);
        System.assertEquals(null, a.Id, 'No DML');
        System.assertEquals(true, r[1]);
        System.assertEquals('Contact', r[2]);
        System.assertEquals(true, r[3]);
        System.assertEquals(false, r[4]);
        System.assertEquals(true, r[5]);
        System.assertEquals(null, r[6]);
        Account copy = (Account) r[7];
        System.assertEquals(acc.Id, copy.Id, 'A copy keeps the Id');
        System.assertEquals('Copy', copy.Name);
        System.assertEquals(acc.NumberOfEmployees, copy.NumberOfEmployees, 'A property whose value is undefined leaves the field as it is');
        System.assertNotEquals(null, acc.NumberOfEmployees);
        System.assertEquals(false, a.isSet('Industry'));
        System.assertEquals('Acme', acc.Name, 'The original record is unchanged');
        System.assertEquals('function', r[8]);
        System.assertEquals('TypeError', errorNameOf(new FjsRuntime(), 'new SObject.Account({ Nmae: "x" })', null));
        System.assertEquals('TypeError', errorNameOf(new FjsRuntime(), 'new SObject.Account({ NumberOfEmployees: "x" })', null));
        System.assertEquals('TypeError', errorNameOf(new FjsRuntime(), 'new SObject.Typo({})', null));
    }

    // ---- External functions ----

    private class FindContacts implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('account', FjsType.SOBJECT_VALUE, 'Account').returns(FjsType.SOBJECT_LIST, 'Contact');
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            Account a = (Account) args[0];
            return [SELECT Id, LastName FROM Contact WHERE AccountId = :a.Id ORDER BY LastName];
        }
    }

    private class Save implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('records', FjsType.SOBJECT_LIST);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            insert (List<SObject>) args[0];
            return null;
        }
    }

    private class Validate implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('name', FjsType.STRING_VALUE).param('limit', FjsType.DECIMAL_VALUE).optional().returns(FjsType.STRING_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            String name = (String) args[0];
            if (name.length() > 3) {
                throw FjsBusinessException.create('ValidationError', 'too long').detail('code', 42);
            }
            return name + ':' + (info.isOmitted(1) ? 'omitted' : String.valueOf(args[1]));
        }
    }

    private class Broken implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().returns(FjsType.STRING_VALUE);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return 123;
        }
    }

    @IsTest
    static void callsExternalFunctions() {
        FjsRuntime rt = new FjsRuntime()
            .register('findContacts', new FindContacts())
            .register('save', new Save())
            .register('validate', new Validate())
            .register('broken', new Broken());
        Map<String, Object> inputs = new Map<String, Object>{ 'rec' => queried() };

        System.assertEquals(new List<Object>{ 'Jones', 'Smith' }, rt.run('return findContacts(rec).map(c => c.LastName)', inputs));
        System.assertEquals(true, rt.run('const a = new SObject.Account({ Name: "Ins" })\nsave([a])\nreturn typeof a.Id === "string"', null));
        System.assertEquals(new List<Object>{ 'abc:omitted', 'ab:5' }, rt.run('return [validate("abc"), validate("ab", 5)]', null));
        System.assertEquals(
            new List<Object>{ 'ValidationError', 'too long', 42, true },
            rt.run('try { validate("abcd") } catch (e) { return [e.name, e.message, e.code, e instanceof Error] }', null)
        );
        System.assertEquals('TypeError', rt.run('try { validate(1) } catch (e) { return e.name }', null), 'Argument check errors can be caught');
        System.assertEquals('TypeError', rt.run('try { findContacts(new SObject.Contact({})) } catch (e) { return e.name }', null));
        System.assertEquals('TypeError', rt.run('try { validate() } catch (e) { return e.name }', null), 'A required argument');
        System.assertEquals('function', rt.run('return typeof save', null));

        try {
            rt.run('try { broken() } catch (e) { return "caught" }', null);
            System.assert(false, 'A return value that does not match the signature is an uncatchable error');
        } catch (FjsException e) {
            System.assertEquals('HostContractViolation', e.name);
            System.assertEquals(true, e.externalCalled);
        }
        try {
            rt.run('return 1', new Map<String, Object>{ 'save' => 1 });
            System.assert(false, 'An input name that clashes with an external function is an error');
        } catch (FjsException e) {
            System.assert(e.getMessage().contains('save'), e.getMessage());
        }
    }

    private class AccountIds implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('ids', FjsType.ID_SET).param('names', FjsType.STRING_SET).optional().returns(FjsType.ID_SET);
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            Set<Id> ids = (Set<Id>) args[0];
            Set<Id> out = new Set<Id>();
            for (Account a : [SELECT Id FROM Account WHERE Id IN :ids]) {
                out.add(a.Id);
            }
            return out;
        }
    }

    @IsTest
    static void passesSetsAcrossTheBoundary() {
        Account acc = queried();
        FjsRuntime rt = new FjsRuntime().register('accountIds', new AccountIds());
        Object r = rt.run(
            'const found = accountIds(new Set([rec.Id, rec.Id]), new Set(["a", "a"]))\n' +
            'return [found instanceof Set, found.size, found.has(rec.Id), accountIds([rec.Id]).size]',
            new Map<String, Object>{ 'rec' => acc }
        );
        System.assertEquals(new List<Object>{ true, 1, true, 1 }, r);
        Object hostSet = rt.run('return s.has("x") && s.size === 2', new Map<String, Object>{ 's' => new Set<String>{ 'x', 'y' } });
        System.assertEquals(true, hostSet);
        System.assertEquals(
            new Map<String, Object>{ 'a' => 1 },
            rt.run('return new Map([["a", 1]])', null),
            'A Map with string keys is returned to the host as Map<String, Object>'
        );
    }

    // ---- What external functions declare to use ----

    // One query for each name, and up to 10 rows in all
    private class QueryEach implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature().param('names', FjsType.STRING_LIST).returns(FjsType.DECIMAL_VALUE);
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{ FjsLimitsQuota.QUERIES => ((List<String>) args[0]).size(), FjsLimitsQuota.QUERY_ROWS => 10 };
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            Integer n = 0;
            for (String name : (List<String>) args[0]) {
                n += [SELECT COUNT() FROM Account WHERE Name = :name];
            }
            return n;
        }
    }

    private class UnknownResource implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature();
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{ 'typo' => 1 };
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return null;
        }
    }

    @IsTest
    static void stopsBeforeAnExternalFunctionWhenWhatItUsesIsNotLeft() {
        FjsRuntime rt = new FjsRuntime().register('queryEach', new QueryEach()).register('unknown', new UnknownResource());
        System.assertEquals(0, rt.run('return queryEach(["a", "b"])', null));
        Integer used = Limits.getQueries();
        Integer left = Limits.getLimitQueries() - used;
        // Asks for one query more than is left: stops before calling, so no query runs
        List<Object> names = new List<Object>();
        for (Integer i = 0; i <= left; i++) {
            names.add('n' + i);
        }
        try {
            rt.run('try { return queryEach(names) } catch (e) { return "caught" }', new Map<String, Object>{ 'names' => names });
            System.assert(false, 'Expected the run to stop');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
            System.assert(e.getMessage().contains('Not enough queries left for external function queryEach (it needs ' + (left + 1) + ', ' + left + ' left)'), e.getMessage());
        }
        System.assertEquals(used, Limits.getQueries());
        try {
            rt.run('return unknown()', null);
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assert(e.getMessage().contains('unknown resource: typo'), e.getMessage());
        }
    }

    @IsTest
    static void checksEveryResourceTheDefaultQuotaKnows() {
        FjsLimitsQuota policy = new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.RESERVED_CPU_MS => 0, FjsLimitsQuota.RESERVED_HEAP_BYTES => 0 });
        policy.begin();
        Map<String, Integer> needs = new Map<String, Integer>();
        for (String r : new List<String>{
            FjsLimitsQuota.QUERIES, FjsLimitsQuota.QUERY_ROWS, FjsLimitsQuota.DML_STATEMENTS, FjsLimitsQuota.DML_ROWS,
            FjsLimitsQuota.CALLOUTS, FjsLimitsQuota.FUTURE_CALLS, FjsLimitsQuota.QUEUEABLE_JOBS,
            FjsLimitsQuota.EMAIL_INVOCATIONS, FjsLimitsQuota.CPU_MS, FjsLimitsQuota.HEAP_BYTES
        }) {
            needs.put(r, 1);
        }
        policy.checkResources('f', needs);
        try {
            policy.checkResources('f', new Map<String, Integer>{ FjsLimitsQuota.DML_ROWS => Limits.getLimitDmlRows() + 1 });
            System.assert(false, 'Expected the quota to run out');
        } catch (FjsException e) {
            System.assertEquals('QuotaExceeded', e.name);
        }
    }

    // Returns what the test sets, for each call
    private class Noop implements FjsFunction, FjsUsage {
        public Map<String, Integer> result;
        public List<Object> seen;
        public FjsSignature signature() {
            return new FjsSignature().param('records', FjsType.SOBJECT_LIST, 'Account');
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            seen = args;
            return result;
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            return null;
        }
    }

    private class RecordingQuota implements FjsQuotaPolicy {
        public void end(Integer instructions) {
        }
        public Map<String, Integer> needs;
        public void begin() {
        }
        public void check(Integer instructions) {
        }
        public void checkResources(String functionName, Map<String, Integer> needs) {
            this.needs = needs;
        }
    }

    // limit: omitted means 100 rows, an explicit null means no limit (up to 50,000 rows)
    private class FindWithLimit implements FjsFunction, FjsUsage {
        public List<Boolean> omittedSeen = new List<Boolean>();
        public FjsCallInfo callInfo;
        public FjsCallInfo estimateInfo;
        public FjsSignature signature() {
            return new FjsSignature().param('limit', FjsType.DECIMAL_VALUE).optional().nullable();
        }
        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            estimateInfo = info;
            Integer rows = info.isOmitted(0) ? 100 : (args[0] == null ? 50000 : ((Decimal) args[0]).intValue());
            return new Map<String, Integer>{ FjsLimitsQuota.QUERY_ROWS => rows };
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            callInfo = info;
            omittedSeen.add(info.isOmitted(0));
            return null;
        }
    }

    @IsTest
    static void givesEstimateTheSameCallInfoAsCall() {
        RecordingQuota policy = new RecordingQuota();
        FindWithLimit fn = new FindWithLimit();
        FjsRuntime rt = new FjsRuntime(policy).register('find', fn);
        // Expression mode, where the run adds nothing of its own to what the function needs
        rt.evaluate('find()', null);
        System.assertEquals(new Map<String, Integer>{ 'queryRows' => 100 }, policy.needs, 'An omitted argument');
        System.assert(fn.estimateInfo === fn.callInfo, 'estimate and call receive the same FjsCallInfo');
        rt.evaluate('find(null)', null);
        System.assertEquals(new Map<String, Integer>{ 'queryRows' => 50000 }, policy.needs, 'An explicit null');
        rt.evaluate('find(7)', null);
        System.assertEquals(new Map<String, Integer>{ 'queryRows' => 7 }, policy.needs);
        System.assertEquals(new List<Boolean>{ true, false, false }, fn.omittedSeen);
    }

    @IsTest
    static void asksTheFunctionWhatItUsesBeforeEachCall() {
        RecordingQuota policy = new RecordingQuota();
        Noop fn = new Noop();
        FjsRuntime rt = new FjsRuntime(policy).register('noop', fn);
        fn.result = new Map<String, Integer>{ 'dmlRows' => 2, 'dmlStatements' => 1 };
        rt.evaluate('noop([new SObject.Account({ Name: "a" }), new SObject.Account({ Name: "b" })])', null);
        System.assertEquals(new Map<String, Integer>{ 'dmlStatements' => 1, 'dmlRows' => 2 }, policy.needs);
        System.assert(fn.seen[0] instanceof List<Account>, 'The function sees the arguments as call receives them');
        // In program mode the run adds the DML statements of its savepoint
        rt.run('noop([])', null);
        System.assertEquals(new Map<String, Integer>{ 'dmlStatements' => 1 + FjsQuota.SAVEPOINT_DML_STATEMENTS, 'dmlRows' => 2 }, policy.needs);
        policy.needs = null;
        fn.result = null;
        rt.evaluate('noop([])', null);
        System.assertEquals(null, policy.needs, 'Nothing is checked when the function needs nothing');
        fn.result = new Map<String, Integer>{ 'dmlRows' => -1 };
        try {
            rt.evaluate('noop([])', null);
            System.assert(false, 'Expected an error');
        } catch (FjsException e) {
            System.assertEquals('HostContractViolation', e.name);
            System.assert(e.getMessage().contains('noop says it uses -1 of dmlRows'), e.getMessage());
        }
    }

    // ---- Declared inputs and result ----

    private static String errorOf(FjsRuntime rt, String src, Map<String, Object> inputs, FjsSignature io) {
        try {
            rt.run(src, inputs, io);
            return null;
        } catch (FjsException e) {
            return e.name + ': ' + e.getMessage();
        }
    }

    @IsTest
    static void checksDeclaredInputsAndResult() {
        Account acc = queried();
        FjsRuntime rt = new FjsRuntime();
        FjsSignature io = new FjsSignature()
            .param('accounts', FjsType.SOBJECT_LIST, 'Account')
            .param('label', FjsType.STRING_VALUE).optional().nullable()
            .returns(FjsType.SOBJECT_LIST, 'Account');
        Object r = rt.run(
            'return accounts.filter(a => a.Name !== label)',
            new Map<String, Object>{ 'accounts' => new List<Account>{ acc }, 'label' => 'x' },
            io
        );
        System.assert(r instanceof List<Account>, 'A typed list: ' + r);
        System.assertEquals(acc.Id, ((List<Account>) r)[0].Id);
        // An optional input that is not given is undefined, and null is accepted where declared
        FjsSignature text = new FjsSignature().param('label', FjsType.STRING_VALUE).optional().nullable().returns(FjsType.STRING_VALUE);
        System.assertEquals('undefined', rt.run('return typeof label', new Map<String, Object>(), text));
        System.assertEquals('object', rt.run('return typeof label', new Map<String, Object>{ 'label' => null }, text));
        System.assertEquals('ab', rt.evaluate('label + "b"', new Map<String, Object>{ 'label' => 'a' }, text));
        System.assertEquals('ab', rt.execute(rt.compileExpression('label + "b"'), new Map<String, Object>{ 'label' => 'a' }, text));
        // The types that come back as Apex types
        System.assert(rt.run('return { a: [1] }', null, new FjsSignature().returns(FjsType.OBJECT_MAP)) instanceof Map<String, Object>);
        System.assert(rt.run('return new Set([rec.Id])', new Map<String, Object>{ 'rec' => acc }, new FjsSignature().param('rec', FjsType.SOBJECT_VALUE).returns(FjsType.ID_SET)) instanceof Set<Id>);
        System.assertEquals(null, rt.run('return 1', null, new FjsSignature()));
        FjsSignature types = new FjsSignature()
            .param('o', FjsType.OBJECT_MAP)
            .param('xs', FjsType.OBJECT_LIST)
            .param('any', FjsType.ANY_VALUE)
            .returns(FjsType.STRING_VALUE).returnsNullable();
        Map<String, Object> values = new Map<String, Object>{
            'o' => new Map<String, Object>{ 'a' => 1 }, 'xs' => new List<Object>{ 2 }, 'any' => 3
        };
        System.assertEquals('6', rt.execute(new FjsRuntime().compile('return String(o.a + xs[0] + any)'), values, types));
        System.assertEquals(null, rt.run('return null', values, types));
        System.assertEquals(7, rt.execute(new FjsRuntime().compile('return 7'), null));
    }

    @IsTest
    static void rejectsInputsAndResultsThatDoNotMatchTheirDeclaration() {
        Account acc = queried();
        FjsRuntime rt = new FjsRuntime();
        FjsSignature io = new FjsSignature().param('accounts', FjsType.SOBJECT_LIST, 'Account').returns(FjsType.STRING_VALUE);
        Map<String, Object> ok = new Map<String, Object>{ 'accounts' => new List<Account>{ acc } };
        System.assertEquals('HostContractViolation: The input accounts is missing (its declaration is not optional)', errorOf(rt, 'return ""', new Map<String, Object>(), io));
        System.assertEquals('HostContractViolation: The input accounts is null (its declaration does not accept null)', errorOf(rt, 'return ""', new Map<String, Object>{ 'accounts' => null }, io));
        System.assertEquals('HostContractViolation: The input other is not declared', errorOf(rt, 'return ""', new Map<String, Object>{ 'accounts' => new List<Account>(), 'other' => 1 }, io));
        System.assert(errorOf(rt, 'return ""', new Map<String, Object>{ 'accounts' => 'x' }, io).startsWith('HostContractViolation: The input accounts does not match its declaration (SOBJECT_LIST)'));
        System.assertEquals(
            'HostContractViolation: The input accounts contains a Contact record (declared as Account)',
            errorOf(rt, 'return ""', new Map<String, Object>{ 'accounts' => new List<Contact>{ new Contact(LastName = 'x') } }, io)
        );
        System.assertEquals(
            'HostContractViolation: The input accounts contains a null element',
            errorOf(rt, 'return ""', new Map<String, Object>{ 'accounts' => new List<Account>{ null } }, io)
        );
        System.assertEquals(null, errorOf(rt, 'return "a"', ok, io));
        System.assertEquals('ResultError: The result must be STRING_VALUE (got number)', errorOf(rt, 'return 1', ok, io));
        System.assertEquals(
            'ResultError: Element 1 of the result is not a record',
            errorOf(rt, 'return [1]', null, new FjsSignature().returns(FjsType.SOBJECT_LIST))
        );
        System.assertEquals('ResultError: The result is undefined (its declaration does not accept null)', errorOf(rt, 'accounts.length', ok, io));
        System.assertEquals('ResultError: The result is null (its declaration does not accept null)', errorOf(rt, 'return null', ok, io));
        rt.register('validate', new Validate());
        System.assertEquals(
            'FjsException: The input name "validate" clashes with a registered external function or a defined name',
            'FjsException: ' + errorOf(rt, 'return ""', null, new FjsSignature().param('validate', FjsType.STRING_VALUE)).substringAfter(': ')
        );
    }

    // ---- ID_VALUE ----

    // Receives one Id and returns it, or returns what the test asks for
    private class EchoId implements FjsFunction {
        public Object received;
        public Object toReturn;
        public FjsSignature signature() {
            return new FjsSignature().param('id', FjsType.ID_VALUE).nullable().returns(FjsType.ID_VALUE).returnsNullable();
        }
        public Object call(List<Object> args, FjsCallInfo info) {
            received = args[0];
            return toReturn != null ? toReturn : args[0];
        }
    }

    @IsTest
    static void convertsSingleIds() {
        Account acc = queried();
        String id18 = String.valueOf(acc.Id);
        String id15 = id18.left(15);
        EchoId echo = new EchoId();
        FjsRuntime rt = new FjsRuntime().register('echoId', echo);
        Map<String, Object> inputs = new Map<String, Object>{ 'id18' => id18, 'id15' => id15 };

        System.assertEquals(id18, rt.run('return echoId(id18)', inputs));
        System.assert(echo.received instanceof Id, 'The function receives an Id');
        System.assertEquals(id18, rt.run('return echoId(id15)', inputs), 'A 15-character Id comes back in the 18-character form');
        System.assertEquals('string', rt.run('return typeof echoId(id18)', inputs));
        System.assertEquals(null, rt.run('return echoId(null)', inputs));
        System.assertEquals(
            'TypeError: "abc" passed as argument 1 (id) of echoId is not a valid Id',
            rt.run('try { echoId("abc") } catch (e) { return e.name + ": " + e.message }', inputs)
        );
        System.assertEquals('TypeError', errorNameOf(rt, 'return echoId(1)', inputs));

        echo.toReturn = 'not an id';
        System.assertEquals('HostContractViolation', errorNameOf(rt, 'return echoId(id18)', inputs));
        echo.toReturn = null;

        FjsSignature io = new FjsSignature().param('account', FjsType.ID_VALUE).returns(FjsType.ID_VALUE);
        Object result = rt.run('return account', new Map<String, Object>{ 'account' => acc.Id }, io);
        System.assert(result instanceof Id, 'A declared ID_VALUE result is an Id');
        System.assertEquals(acc.Id, result);
        System.assertEquals('string', rt.run('return typeof account === "string" ? "string" : "other"', new Map<String, Object>{ 'account' => acc.Id }, new FjsSignature().param('account', FjsType.ID_VALUE).returns(FjsType.STRING_VALUE)));
        System.assertEquals(
            'HostContractViolation',
            errorNameOf(rt, 'return account', new Map<String, Object>{ 'account' => 'nope' }, io)
        );
        System.assertEquals(
            'ResultError',
            errorNameOf(rt, 'return "nope"', new Map<String, Object>{ 'account' => acc.Id }, io)
        );
    }

    private static String errorNameOf(FjsRuntime rt, String src, Map<String, Object> inputs, FjsSignature io) {
        try {
            rt.run(src, inputs, io);
            return null;
        } catch (FjsException e) {
            return e.name;
        }
    }
}
