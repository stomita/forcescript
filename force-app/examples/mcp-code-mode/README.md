# MCP code mode sample

This sample lets an AI agent use ForceScript as server-side code mode through a Salesforce hosted MCP server. The agent
sends one script; the script queries, joins, filters and aggregates records inside Salesforce, and only its result goes
back to the agent.

The sample has three tools, all served by the Apex REST class `RunScript`:

| Tool | Endpoint | Functions | Use |
|---|---|---|---|
| `runScript` | `POST /services/apexrest/run-script` | `query`, `describe`, `update` | Tasks that change data |
| `runScriptReadOnly` | `POST /services/apexrest/run-script/read-only` | `query`, `describe` | Tasks that only read data |
| `runScriptDryRun` | `POST /services/apexrest/run-script/dry-run` | `query`, `describe`, `update` | Checking what a script that changes data would do |

ForceScript leaves transactions to the host, so `RunScript` handles them:

- `runScript` runs the script inside a savepoint and keeps its changes only when it finishes without an error; a
  failed script changes nothing.
- `runScriptReadOnly` does not register `update`, and runs with a quota that allows no DML (`MAX_DML_STATEMENTS` and
  `MAX_DML_ROWS` set to 0). It sets no savepoint: when the script fails, `RunScript` throws out of the request, so
  Salesforce rolls the whole request back. The response is then HTTP 500 with Salesforce's `APEX_ERROR` body, whose
  message carries the error as JSON (`{"name", "message", "line"}`).

`runScriptDryRun` runs the script like `runScript` and always rolls back at the end, also when the script fails, so the agent can see
validation errors, the values after triggers and flows run, and how many records change, before running the script
with `runScript`. Asynchronous work that triggers or flows start during a dry run, such as queueable jobs, is rolled
back too. A dry run still uses governor limits.

`runScriptReadOnly` and `runScriptDryRun` are marked read-only on the MCP server, so an MCP client can treat them
differently, for example call them without asking the user first. The tools' descriptions tell the agent when to use
each.

The scripts can call these external functions:

| Function | What it does |
|---|---|
| `query(soql)` | Runs a SOQL query in user mode and returns `{ totalSize, records }`. For `SELECT COUNT()`, `totalSize` is the count and `records` is empty. Rows count toward the Salesforce query row limit, so add a `LIMIT` where results may be large. An invalid query is an error the script can catch (`QueryError`). |
| `describe(objectName)` | Returns the fields of an object that the user can read, as `[{ name, label, type }]`. |
| `update(records)` | Updates the records in user mode and returns how many were updated. This changes data. |

A script may use up to 3,000 ms of CPU time; past that it stops with `QuotaExceeded`.

The request body is `{ "script": "...", "inputs": { ... } }`, where `inputs` holds optional variables the script can
read. The response body is `{ "result": <the value the script returned> }`, or
`{ "error": { "name", "message", "line" } }` when the script fails. Both come back with status 200, so the hosted MCP
server passes either one to the agent as the tool's structured result.

The OpenAPI document in the `RunScript` external service registration registers the three endpoints in the API
Catalog and describes the tools to agents: the language, the functions, how records look in a script, and an example.
When you change the functions in `RunScript.cls`, change the document with them.

## Prerequisites

ForceScript in the org: deploy `force-app/main` from this repository, or install the ForceScript package.

## Deploy

```bash
sf project deploy start --source-dir force-app/examples/mcp-code-mode
```

Besides the Apex classes, this deploys:

- The external service registration `RunScript`, which puts the endpoints in the API Catalog.
- The custom MCP server `forcescript` ("ForceScript"), with the tools `runScript`, `runScriptReadOnly` and
  `runScriptDryRun`.
- The External Client App `ForceScript_MCP`, the OAuth client that MCP clients sign in with. It allows the scopes
  `mcp_api` and `refresh_token`, needs no client secret, and its callback URL is Claude's
  (`https://claude.ai/api/mcp/auth_callback`). For another MCP client, change the callback URL in Setup.

## Connect an MCP client

1. In Setup, open MCP Servers (under API Catalog), open ForceScript and click Activate. Copy its server URL,
   such as `https://api.salesforce.com/platform/mcp/v1/d/<your-domain>/custom/forcescript`.
2. In Setup, open External Client App Manager, open ForceScript MCP, and copy the consumer key from its OAuth settings.
   A newly deployed External Client App can take up to 30 minutes to start working.
3. In the MCP client, add a connector with the server URL, and use the consumer key as the OAuth client ID with no
   client secret. For Claude, see
   [Connect Claude with Salesforce Hosted MCP Servers](https://developer.salesforce.com/blogs/2026/05/connect-claude-with-salesforce-hosted-mcp-servers).

The tools' descriptions and the descriptions of their `script` inputs tell the agent the language, the functions and an
example, so a prompt in plain words is enough.

## Example

Prompt to the agent:

> Which accounts have at least two contacts? Give me the names and the counts.

A script the agent might send:

```js
const accounts = query("SELECT Id, Name FROM Account LIMIT 2000").records;
const counts = {};
for (const c of query("SELECT AccountId FROM Contact LIMIT 2000").records) {
  counts[c.AccountId] = (counts[c.AccountId] ?? 0) + 1;
}
return accounts
  .filter(a => (counts[a.Id] ?? 0) >= 2)
  .map(a => ({ name: a.Name, contacts: counts[a.Id] }));
```

The agent receives only the result, for example `{"result":[{"name":"Acme","contacts":2}]}`.

## Security

A script reaches Salesforce only through the functions above, and each of them acts with the permissions of the user
calling the tool (user mode for queries and updates, and only the fields that user can read for `describe`). `update`
changes data only in `runScript`; in `runScriptDryRun` its changes are rolled back. To offer only reading, remove the
`runScript` tool from the MCP server.
