@IsTest
private class CodeModeActionTest {
    private static CodeModeAction.Response run(String script, String inputsJson) {
        CodeModeAction.Request req = new CodeModeAction.Request();
        req.script = script;
        req.inputsJson = inputsJson;
        return CodeModeAction.run(new List<CodeModeAction.Request>{ req })[0];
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
        CodeModeAction.Response res = run('return query("SELECT Name FROM Account ORDER BY Name").records.map(a => a.Name)', null);
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals('["Acme","Globex"]', res.resultJson);
    }

    @IsTest
    static void countsRows() {
        CodeModeAction.Response res = run('return query("select count() from Account where Name != null")', null);
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals(
            new Map<String, Object>{ 'totalSize' => 2, 'records' => new List<Object>() },
            JSON.deserializeUntyped(res.resultJson)
        );
    }

    @IsTest
    static void aggregatesAcrossTwoObjects() {
        String script =
            'const accounts = query("SELECT Id, Name FROM Account").records;\n' +
            'const counts = {};\n' +
            'for (const c of query("SELECT AccountId FROM Contact").records) counts[c.AccountId] = (counts[c.AccountId] ?? 0) + 1;\n' +
            'return accounts.filter(a => (counts[a.Id] ?? 0) >= min).map(a => ({ name: a.Name, contacts: counts[a.Id] }));';
        CodeModeAction.Response res = run(script, '{"min": 2}');
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals(
            new List<Object>{ new Map<String, Object>{ 'name' => 'Acme', 'contacts' => 2 } },
            JSON.deserializeUntyped(res.resultJson)
        );
    }

    @IsTest
    static void describesAnObject() {
        CodeModeAction.Response res = run('return describe("Account").some(f => f.name === "Name")', null);
        System.assertEquals('true', res.resultJson);
        res = run('try { describe("NoSuchObject__c") } catch (e) { return e.name }', null);
        System.assertEquals('"NotFound"', res.resultJson);
    }

    @IsTest
    static void updatesRecords() {
        String script =
            'const a = query("SELECT Id FROM Account WHERE Name = \'Acme\'").records[0];\n' +
            'return update([new SObject.Account({ Id: a.Id, Name: "Acme Corp" })]);';
        CodeModeAction.Response res = run(script, null);
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals('1', res.resultJson);
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void reportsQueryErrors() {
        CodeModeAction.Response res = run('try { query("SELECT NoSuchField FROM Account") } catch (e) { return e.name }', null);
        System.assertEquals('"QueryError"', res.resultJson);
    }

    @IsTest
    static void reportsScriptErrors() {
        CodeModeAction.Response res = run('const x = 1;\nreturn x.foo.bar', null);
        System.assertEquals(null, res.resultJson);
        System.assertEquals('TypeError', res.errorName);
        System.assertEquals(2, res.errorLine);
        res = run('return 1', '[1, 2]');
        System.assertEquals('InputError', res.errorName);
    }

    @IsTest
    static void stopsAtTheCpuBudget() {
        CodeModeAction.maxCpuMs = 100;
        CodeModeAction.Response res = run('let n = 0; while (true) n++;', null);
        System.assertEquals('QuotaExceeded', res.errorName, '' + res.errorMessage);
    }
}
