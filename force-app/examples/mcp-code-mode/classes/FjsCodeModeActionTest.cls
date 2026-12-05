@IsTest
private class FjsCodeModeActionTest {
    private static FjsCodeModeAction.Response run(String script, String inputsJson) {
        FjsCodeModeAction.Request req = new FjsCodeModeAction.Request();
        req.script = script;
        req.inputsJson = inputsJson;
        return FjsCodeModeAction.run(new List<FjsCodeModeAction.Request>{ req })[0];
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
        FjsCodeModeAction.Response res = run('return query("SELECT Name FROM Account ORDER BY Name").map(a => a.Name)', null);
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals('["Acme","Globex"]', res.resultJson);
    }

    @IsTest
    static void aggregatesAcrossTwoObjects() {
        String script =
            'const accounts = query("SELECT Id, Name FROM Account");\n' +
            'const counts = {};\n' +
            'for (const c of query("SELECT AccountId FROM Contact")) counts[c.AccountId] = (counts[c.AccountId] ?? 0) + 1;\n' +
            'return accounts.filter(a => (counts[a.Id] ?? 0) >= min).map(a => ({ name: a.Name, contacts: counts[a.Id] }));';
        FjsCodeModeAction.Response res = run(script, '{"min": 2}');
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals(
            new List<Object>{ new Map<String, Object>{ 'name' => 'Acme', 'contacts' => 2 } },
            JSON.deserializeUntyped(res.resultJson)
        );
    }

    @IsTest
    static void describesAnObject() {
        FjsCodeModeAction.Response res = run('return describe("Account").some(f => f.name === "Name")', null);
        System.assertEquals('true', res.resultJson);
        res = run('try { describe("NoSuchObject__c") } catch (e) { return e.name }', null);
        System.assertEquals('"NotFound"', res.resultJson);
    }

    @IsTest
    static void updatesRecords() {
        String script =
            'const a = query("SELECT Id FROM Account WHERE Name = \'Acme\'")[0];\n' +
            'return update([new SObject.Account({ Id: a.Id, Name: "Acme Corp" })]);';
        FjsCodeModeAction.Response res = run(script, null);
        System.assertEquals(null, res.errorName, '' + res.errorMessage);
        System.assertEquals('1', res.resultJson);
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void limitsQueries() {
        FjsCodeModeAction.Response res = run('try { query("SELECT Id FROM Account LIMIT 5000") } catch (e) { return e.name + ": " + e.message }', null);
        System.assertEquals('"QueryError: The LIMIT of a query must be at most 2000"', res.resultJson);
        res = run('try { query("SELECT NoSuchField FROM Account") } catch (e) { return e.name }', null);
        System.assertEquals('"QueryError"', res.resultJson);
    }

    @IsTest
    static void reportsScriptErrors() {
        FjsCodeModeAction.Response res = run('const x = 1;\nreturn x.foo.bar', null);
        System.assertEquals(null, res.resultJson);
        System.assertEquals('TypeError', res.errorName);
        System.assertEquals(2, res.errorLine);
        res = run('return 1', '[1, 2]');
        System.assertEquals('InputError', res.errorName);
    }

    @IsTest
    static void stopsAtTheCpuBudget() {
        FjsCodeModeAction.maxCpuMs = 100;
        FjsCodeModeAction.Response res = run('let n = 0; while (true) n++;', null);
        System.assertEquals('QuotaExceeded', res.errorName, '' + res.errorMessage);
    }
}
