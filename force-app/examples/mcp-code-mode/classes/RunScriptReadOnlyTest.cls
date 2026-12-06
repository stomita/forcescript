@IsTest
private class RunScriptReadOnlyTest {
    private static Map<String, Object> post(String script) {
        RestRequest req = new RestRequest();
        req.requestURI = '/services/apexrest/run-script-read-only';
        req.httpMethod = 'POST';
        req.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{ 'script' => script }));
        RestContext.request = req;
        RestContext.response = new RestResponse();
        RunScriptReadOnly.run();
        return (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
    }

    @TestSetup
    static void setup() {
        insert new List<Account>{ new Account(Name = 'Acme'), new Account(Name = 'Globex') };
    }

    @IsTest
    static void readsRecords() {
        Map<String, Object> res = post('return [query("SELECT Name FROM Account ORDER BY Name").records.map(a => a.Name), describe("Account").length > 0]');
        System.assertEquals(null, res.get('error'), '' + res.get('error'));
        System.assertEquals(new List<Object>{ new List<Object>{ 'Acme', 'Globex' }, true }, res.get('result'));
    }

    @IsTest
    static void cannotUpdate() {
        Map<String, Object> res = post(
            'const a = query("SELECT Id FROM Account WHERE Name = \'Acme\'").records[0];\n' +
            'return update([new SObject.Account({ Id: a.Id, Name: "Acme Corp" })]);'
        );
        Map<String, Object> error = (Map<String, Object>) res.get('error');
        System.assertNotEquals(null, error, 'expected an error, got ' + res.get('result'));
        System.assertEquals('ReferenceError', error.get('name'), '' + error.get('message'));
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Name = 'Acme Corp']);
    }

    @IsTest
    static void reportsScriptErrors() {
        Map<String, Object> error = (Map<String, Object>) post('const x = 1;\nreturn x.foo.bar').get('error');
        System.assertEquals('TypeError', error.get('name'));
        System.assertEquals(2, error.get('line'));
    }
}
