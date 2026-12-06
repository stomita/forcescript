/**
 * A sample MCP tool: runs a ForceScript script sent by an AI agent and returns its result.
 * The endpoint is registered in the API Catalog by the RunScript external service registration, whose OpenAPI
 * document describes the three tools to agents, and its operations are added as tools on a custom Salesforce hosted
 * MCP server. The script reaches Salesforce data only through the external functions registered below, all of which
 * act with the running user's permissions.
 *
 * Paths (all POST):
 * - /run-script: the script can read and update data.
 * - /run-script/read-only: the script gets query() and describe(), not update().
 * - /run-script/dry-run: the script can update data, and every change is rolled back when it ends.
 *
 * Request body: { "script": "...", "inputs": { ... } }
 * Response body: { "result": <the value the script returned> } or { "error": { "name", "message", "line" } }
 */
@RestResource(urlMapping='/run-script/*')
global with sharing class RunScript {
    // CPU time one script may use, counted from the start of the run
    @TestVisible
    private static Integer maxCpuMs = 3000;

    @HttpPost
    global static void run() {
        String path = RestContext.request.requestURI.substringAfter('/run-script').removeEnd('/');
        Map<String, Object> body;
        if (path == '') {
            body = handle(RestContext.request.requestBody, true);
        } else if (path == '/read-only') {
            body = handle(RestContext.request.requestBody, false);
        } else if (path == '/dry-run') {
            body = dryRun();
        } else {
            RestContext.response.statusCode = 404;
            body = error('NotFound', 'No endpoint at /run-script' + path, null);
        }
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');
        response.responseBody = Blob.valueOf(JSON.serialize(body));
    }

    /** Runs the script after a savepoint and always rolls back to it, also when the script fails. */
    private static Map<String, Object> dryRun() {
        Savepoint sp = Database.setSavepoint();
        try {
            return handle(RestContext.request.requestBody, true);
        } finally {
            Database.rollback(sp);
        }
    }

    private static Map<String, Object> handle(Blob requestBody, Boolean canUpdate) {
        Map<String, Object> body;
        try {
            body = (Map<String, Object>) JSON.deserializeUntyped(requestBody == null ? '' : requestBody.toString());
        } catch (Exception e) {
            return error('InputError', 'The request body must be a JSON object with a script', null);
        }
        Object script = body.get('script');
        Object inputs = body.get('inputs');
        if (!(script instanceof String)) {
            return error('InputError', 'script must be a string', null);
        }
        if (inputs != null && !(inputs instanceof Map<String, Object>)) {
            return error('InputError', 'inputs must be a JSON object', null);
        }
        try {
            FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_CPU_MS => maxCpuMs }))
                .register('query', new QueryFunction())
                .register('describe', new DescribeFunction());
            if (canUpdate) {
                rt.register('update', new UpdateFunction());
            }
            Object result = rt.run((String) script, inputs == null ? new Map<String, Object>() : (Map<String, Object>) inputs);
            return new Map<String, Object>{ 'result' => toJsonValue(result) };
        } catch (FjsException e) {
            return error(e.name, e.getMessage(), e.line);
        }
    }

    private static Map<String, Object> error(String name, String message, Integer line) {
        return new Map<String, Object>{
            'error' => new Map<String, Object>{ 'name' => name, 'message' => message, 'line' => line }
        };
    }

    /**
     * Converts a result so that JSON.serialize writes the child records of a parent-child subquery as an array, as the
     * script sees them, instead of the REST form { totalSize, done, records }.
     */
    private static Object toJsonValue(Object value) {
        // Checked before SObject: a list of child records is also an instance of SObject.
        if (value instanceof List<Object>) {
            List<Object> out = new List<Object>();
            for (Object item : (List<Object>) value) {
                out.add(toJsonValue(item));
            }
            return out;
        }
        if (value instanceof SObject) {
            SObject record = (SObject) value;
            Map<String, Object> out = (Map<String, Object>) JSON.deserializeUntyped(JSON.serialize(record));
            Map<String, Object> fields = record.getPopulatedFieldsAsMap();
            for (String name : fields.keySet()) {
                Object field = fields.get(name);
                if (field instanceof SObject) {
                    out.put(name, toJsonValue(field));
                }
            }
            return out;
        }
        if (value instanceof Map<String, Object>) {
            Map<String, Object> out = new Map<String, Object>();
            Map<String, Object> source = (Map<String, Object>) value;
            for (String key : source.keySet()) {
                out.put(key, toJsonValue(source.get(key)));
            }
            return out;
        }
        return value;
    }

    // ---- External functions ----

    /** query(soql): { totalSize, records } for a SOQL query, run in user mode. */
    @TestVisible
    private class QueryFunction implements FjsFunction, FjsUsage {
        // Apex runs SELECT COUNT() only through Database.countQuery, which returns a number.
        private final Pattern COUNT_QUERY = Pattern.compile('(?is)^\\s*SELECT\\s+COUNT\\s*\\(\\s*\\)\\s+FROM\\b.*');

        public FjsSignature signature() {
            return new FjsSignature().param('soql', FjsType.STRING_VALUE).returns(FjsType.OBJECT_MAP);
        }

        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{ FjsLimitsQuota.QUERIES => 1 };
        }

        public Object call(List<Object> args, FjsCallInfo info) {
            String soql = (String) args[0];
            try {
                if (COUNT_QUERY.matcher(soql).matches()) {
                    return result(Database.countQuery(soql, AccessLevel.USER_MODE), new List<SObject>());
                }
                List<SObject> records = Database.query(soql, AccessLevel.USER_MODE);
                return result(records.size(), records);
            } catch (QueryException e) {
                throw FjsBusinessException.create('QueryError', e.getMessage());
            }
        }

        private Map<String, Object> result(Integer totalSize, List<SObject> records) {
            return new Map<String, Object>{ 'totalSize' => totalSize, 'records' => records };
        }
    }

    /** describe(objectName): the fields of an object that the running user can read. */
    @TestVisible
    private class DescribeFunction implements FjsFunction {
        public FjsSignature signature() {
            return new FjsSignature().param('objectName', FjsType.STRING_VALUE).returns(FjsType.OBJECT_LIST);
        }

        public Object call(List<Object> args, FjsCallInfo info) {
            String name = (String) args[0];
            List<Schema.DescribeSObjectResult> ds;
            try {
                ds = Schema.describeSObjects(new List<String>{ name });
            } catch (Exception e) {
                throw FjsBusinessException.create('NotFound', 'No object named ' + name);
            }
            List<Object> fields = new List<Object>();
            for (Schema.SObjectField f : ds[0].fields.getMap().values()) {
                Schema.DescribeFieldResult fd = f.getDescribe();
                if (fd.isAccessible()) {
                    fields.add(new Map<String, Object>{
                        'name' => fd.getName(),
                        'label' => fd.getLabel(),
                        'type' => String.valueOf(fd.getType())
                    });
                }
            }
            return fields;
        }
    }

    /** update(records): updates the records in user mode and returns how many were updated. Changes data. */
    @TestVisible
    private class UpdateFunction implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature().param('records', FjsType.SOBJECT_LIST).returns(FjsType.DECIMAL_VALUE);
        }

        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{
                FjsLimitsQuota.DML_STATEMENTS => 1,
                FjsLimitsQuota.DML_ROWS => ((List<SObject>) args[0]).size()
            };
        }

        public Object call(List<Object> args, FjsCallInfo info) {
            List<SObject> records = (List<SObject>) args[0];
            try {
                Database.update(records, AccessLevel.USER_MODE);
            } catch (DmlException e) {
                throw FjsBusinessException.create('UpdateError', e.getMessage());
            }
            return records.size();
        }
    }
}
