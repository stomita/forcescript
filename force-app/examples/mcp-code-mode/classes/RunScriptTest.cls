@IsTest
private class RunScriptTest {
    /** Posts a request body to a path of the endpoint and returns the response body as an untyped map. */
    private static Map<String, Object> postTo(String path, String body) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/run-script' + path;
        req.httpMethod = 'POST';
        req.requestBody = body == null ? null : Blob.valueOf(body);
        RestContext.request = req;
        RestContext.response = new RestResponse();
        RunScript.run();
        return (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
    }

    private static Map<String, Object> post(String body) {
        return postTo('', body);
    }

    private static Map<String, Object> post(String script, Map<String, Object> inputs) {
        return post(JSON.serialize(new Map<String, Object>{ 'script' => script, 'inputs' => inputs }));
    }

    private static Map<String, Object> postScript(String path, String script) {
        return postTo(path, JSON.serialize(new Map<String, Object>{ 'script' => script }));
    }

    private static final String RENAME_ACME =
        'const a = query("SELECT Id FROM Account WHERE Name = \'Acme\'").records[0];\n' +
        'update([new SObject.Account({ Id: a.Id, Name: "Acme Corp" })]);\n';

    private static Object resultOf(Map<String, Object> res) {
        System.assertEquals(null, res.get('error'), '' + res.get('error'));
        return res.get('result');
    }

    private static Map<String, Object> errorOf(Map<String, Object> res) {
        System.assert(!res.containsKey('result'), 'unexpected result: ' + res.get('result'));
        return (Map<String, Object>) res.get('error');
    }

    @TestSetup
    static void setup() {
        Account a1 = new Account(Name = 'Acme');
        Account a2 = new Account(Name = 'Globex');
        insert new List<Account>{ a1, a2 };
        insert new List<Contact>{
            new Contact(LastName = 'One', AccountId = a1.Id),
            new Contact(LastName = 'Two', AccountId = a1.Id),
            new Contact(LastName = 'Three', AccountId = a2.Id)
        };
    }

    @IsTest
    static void readsRecords() {
        Object result = resultOf(post('return query("SELECT Name FROM Account ORDER BY Name").records.map(a => a.Name)', null));
        System.assertEquals(new List<Object>{ 'Acme', 'Globex' }, result);
    }

    @IsTest
    static void countsRows() {
        Object result = resultOf(post('return query("select count() from Account where Name != null")', null));
        System.assertEquals(new Map<String, Object>{ 'totalSize' => 2, 'records' => new List<Object>() }, result);
    }

    @IsTest
    static void readsInputs() {
        String script =
            'const accounts = query("SELECT Id, Name FROM Account").records;\n' +
            'const counts = {};\n' +
            'for (const c of query("SELECT AccountId FROM Contact").records) counts[c.AccountId] = (counts[c.AccountId] ?? 0) + 1;\n' +
            'return accounts.filter(a => (counts[a.Id] ?? 0) >= min).map(a => ({ name: a.Name, contacts: counts[a.Id] }));';
        Object result = resultOf(post(script, new Map<String, Object>{ 'min' => 2 }));
        System.assertEquals(new List<Object>{ new Map<String, Object>{ 'name' => 'Acme', 'contacts' => 2 } }, result);
    }

    @IsTest
    static void describesAnObject() {
        System.assertEquals(true, resultOf(post('return describe("Account").some(f => f.name === "Name")', null)));
        System.assertEquals('NotFound', resultOf(post('try { describe("NoSuchObject__c") } catch (e) { return e.name }', null)));
    }

    @IsTest
    static void updatesRecords() {
        String script =
            'const a = query("SELECT Id FROM Account WHERE Name = \'Acme\'").records[0];\n' +
            'return update([new SObject.Account({ Id: a.Id, Name: "Acme Corp" })]);';
        System.assertEquals(1, resultOf(post(script, null)));
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void returnsChildRecordsAsArrays() {
        String script =
            'const a = query("SELECT Name, (SELECT LastName FROM Contacts ORDER BY LastName) FROM Account WHERE Name = \'Acme\'").records[0];\n' +
            'return { inScript: a.Contacts.map(c => c.LastName), record: a };';
        Map<String, Object> result = (Map<String, Object>) resultOf(post(script, null));
        System.assertEquals(new List<Object>{ 'One', 'Two' }, result.get('inScript'));
        List<Object> contacts = (List<Object>) ((Map<String, Object>) result.get('record')).get('Contacts');
        System.assertEquals(2, contacts.size());
        System.assertEquals('One', ((Map<String, Object>) contacts[0]).get('LastName'));
    }

    @IsTest
    static void reportsQueryErrors() {
        System.assertEquals('QueryError', resultOf(post('try { query("SELECT NoSuchField FROM Account") } catch (e) { return e.name }', null)));
        Map<String, Object> error = errorOf(post('return query("SELECT NoSuchField FROM Account")', null));
        System.assertEquals('QueryError', error.get('name'));
    }

    @IsTest
    static void reportsScriptErrors() {
        Map<String, Object> error = errorOf(post('const x = 1;\nreturn x.foo.bar', null));
        System.assertEquals('TypeError', error.get('name'));
        System.assertEquals(2, error.get('line'));
    }

    @IsTest
    static void reportsBadRequests() {
        System.assertEquals('InputError', errorOf(post('not json')).get('name'));
        System.assertEquals('InputError', errorOf(post('{"inputs": {}}')).get('name'));
        System.assertEquals('InputError', errorOf(post('{"script": "return 1", "inputs": [1, 2]}')).get('name'));
        System.assertEquals('InputError', errorOf(post(null)).get('name'));
    }

    @IsTest
    static void keepsNoChangesWhenTheScriptFails() {
        Map<String, Object> error = errorOf(postScript('', RENAME_ACME + 'throw new Error("stop");'));
        System.assertEquals('Error', error.get('name'));
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void readOnlyReads() {
        Object result = resultOf(postScript('/read-only', 'return [query("SELECT Name FROM Account ORDER BY Name").records.map(a => a.Name), describe("Account").length > 0]'));
        System.assertEquals(new List<Object>{ new List<Object>{ 'Acme', 'Globex' }, true }, result);
    }

    // A failed read-only run throws out of the request; the message is the error as JSON
    private static Map<String, Object> readOnlyError(String script) {
        try {
            postScript('/read-only', script);
        } catch (RunScript.ScriptFailedException e) {
            return (Map<String, Object>) JSON.deserializeUntyped(e.getMessage());
        }
        System.assert(false, 'Expected the request to fail');
        return null;
    }

    @IsTest
    static void readOnlyCannotUpdate() {
        Map<String, Object> error = readOnlyError(RENAME_ACME + 'return 1;');
        System.assertEquals('ReferenceError', error.get('name'), '' + error.get('message'));
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void readOnlyFailuresThrowOutOfTheRequest() {
        Map<String, Object> error = readOnlyError('const x = 1;\nreturn x.a.b;');
        System.assertEquals('TypeError', error.get('name'));
        System.assertEquals(2, error.get('line'));
    }

    @IsTest
    static void dryRunRollsBackUpdates() {
        Object result = resultOf(postScript('/dry-run', RENAME_ACME + 'return query("SELECT COUNT() FROM Account WHERE Name = \'Acme Corp\'").totalSize;'));
        System.assertEquals(1, result, 'the script sees its own update');
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Name = 'Acme']);
    }

    @IsTest
    static void dryRunRollsBackWhenTheScriptFails() {
        Map<String, Object> error = errorOf(postScript('/dry-run', RENAME_ACME + 'return null.x;'));
        System.assertEquals('TypeError', error.get('name'));
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void reportsUnknownPaths() {
        System.assertEquals('NotFound', errorOf(postScript('/no-such-mode', 'return 1')).get('name'));
        System.assertEquals(404, RestContext.response.statusCode);
    }

    @IsTest
    static void stopsAtTheCpuBudget() {
        RunScript.maxCpuMs = 100;
        Map<String, Object> error = errorOf(post('let n = 0; while (true) n++;', null));
        System.assertEquals('QuotaExceeded', error.get('name'), '' + error.get('message'));
    }
}
