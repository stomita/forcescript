/**
 * A sample MCP tool: runs a ForceScript script sent by an AI agent and returns its result as JSON.
 * Add this invocable action as a tool on a custom Salesforce hosted MCP server. The script reaches Salesforce data only
 * through the external functions registered below, all of which act with the running user's permissions.
 */
global with sharing class FjsCodeModeAction {
    // CPU time one script may use, counted from the start of the run
    @TestVisible
    private static Integer maxCpuMs = 3000;

    // Rows a query may return when the query has no LIMIT of its own, and the largest LIMIT a query may have
    @TestVisible
    private static final Integer DEFAULT_QUERY_LIMIT = 200;
    @TestVisible
    private static final Integer MAX_QUERY_LIMIT = 2000;

    global class Request {
        @InvocableVariable(
            label='Script'
            description='ForceScript source: a subset of JavaScript run as the body of a function, so it must end with a return statement whose value is the result. Language reference: https://github.com/stomita/forcescript/blob/main/docs/language.md. External functions available to the script: query(soql: string) returns the records of a SOQL query (a LIMIT of at most 2000 is required or 200 is added); describe(objectName: string) returns the fields of an object as [{ name, label, type }]; update(records: record[]) updates the records and returns how many were updated (this changes data). Records are read-only in the script: to update, build new records with new SObject.Account({ Id: a.Id, Name: "x" }). Example: const opps = query("SELECT AccountId, Amount FROM Opportunity WHERE IsWon = true LIMIT 2000"); const totals = {}; for (const o of opps) totals[o.AccountId] = (totals[o.AccountId] ?? 0) + o.Amount; return totals;'
            required=true
        )
        global String script;

        @InvocableVariable(
            label='Inputs'
            description='Optional. A JSON object whose properties the script can read as variables, for example {"threshold": 1000}.'
            required=false
        )
        global String inputsJson;
    }

    global class Response {
        @InvocableVariable(label='Result' description='The value the script returned, as JSON. Empty when the script failed.')
        global String resultJson;

        @InvocableVariable(label='Error name' description='When the script failed: the kind of error, such as TypeError, ReferenceError, SyntaxError or QuotaExceeded. Empty on success.')
        global String errorName;

        @InvocableVariable(label='Error message' description='When the script failed: the message, including the line and column in the script when known.')
        global String errorMessage;

        @InvocableVariable(label='Error line' description='When the script failed: the line in the script where it failed, when known.')
        global Integer errorLine;
    }

    @InvocableMethod(
        label='Run a ForceScript script'
        description='Runs a script inside Salesforce and returns only its result. Use it to query, join, filter, aggregate and rank Salesforce records in one call instead of many. The script reads data with query(soql) and describe(objectName), and can change data with update(records), all with the permissions of the running user. See the Script input for the language and an example.'
    )
    global static List<Response> run(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request req : requests) {
            out.add(runOne(req));
        }
        return out;
    }

    private static Response runOne(Request req) {
        Response res = new Response();
        try {
            Map<String, Object> inputs = String.isBlank(req.inputsJson)
                ? new Map<String, Object>()
                : (Map<String, Object>) JSON.deserializeUntyped(req.inputsJson);
            FjsRuntime rt = new FjsRuntime(new FjsLimitsQuota(new Map<String, Object>{ FjsLimitsQuota.MAX_CPU_MS => maxCpuMs }))
                .register('query', new QueryFunction())
                .register('describe', new DescribeFunction())
                .register('update', new UpdateFunction());
            res.resultJson = JSON.serialize(rt.run(req.script, inputs));
        } catch (FjsException e) {
            res.errorName = e.name;
            res.errorMessage = e.getMessage();
            res.errorLine = e.line;
        } catch (JSONException e) {
            res.errorName = 'InputError';
            res.errorMessage = 'Inputs must be a JSON object: ' + e.getMessage();
        } catch (TypeException e) {
            res.errorName = 'InputError';
            res.errorMessage = 'Inputs must be a JSON object, not an array or a value';
        }
        return res;
    }

    // ---- External functions ----

    /** query(soql): the records of a SOQL query, run in user mode. */
    @TestVisible
    private class QueryFunction implements FjsFunction, FjsUsage {
        public FjsSignature signature() {
            return new FjsSignature().param('soql', FjsType.STRING_VALUE).returns(FjsType.SOBJECT_LIST);
        }

        public Map<String, Integer> estimate(List<Object> args, FjsCallInfo info) {
            return new Map<String, Integer>{
                FjsLimitsQuota.QUERIES => 1,
                FjsLimitsQuota.QUERY_ROWS => limitOf((String) args[0])
            };
        }

        public Object call(List<Object> args, FjsCallInfo info) {
            String soql = (String) args[0];
            if (limitOf(soql) > MAX_QUERY_LIMIT) {
                throw FjsBusinessException.create('QueryError', 'The LIMIT of a query must be at most ' + MAX_QUERY_LIMIT);
            }
            if (findLimit(soql) == null) {
                soql += ' LIMIT ' + DEFAULT_QUERY_LIMIT;
            }
            try {
                return Database.query(soql, AccessLevel.USER_MODE);
            } catch (QueryException e) {
                throw FjsBusinessException.create('QueryError', e.getMessage());
            }
        }
    }

    // The LIMIT a query will run with
    private static Integer limitOf(String soql) {
        Integer lim = findLimit(soql);
        return lim == null ? DEFAULT_QUERY_LIMIT : lim;
    }

    // The number after the last LIMIT keyword of the outer query, or null when there is none
    private static Integer findLimit(String soql) {
        Matcher m = Pattern.compile('(?i)\\bLIMIT\\s+(\\d+)\\s*(OFFSET\\s+\\d+\\s*)?$').matcher(soql.trim());
        return m.find() ? Integer.valueOf(m.group(1)) : null;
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
