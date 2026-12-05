# MCP code mode sample

This sample lets an AI agent use ForceScript as server-side code mode through a Salesforce hosted MCP server. The agent
sends one script; the script queries, joins, filters and aggregates records inside Salesforce, and only its result goes
back to the agent.

It consists of one invocable action, `FjsCodeModeAction` ("Run a ForceScript script"), which runs the script with three
external functions:

| Function | What it does |
|---|---|
| `query(soql)` | Runs a SOQL query in user mode and returns the records. Rows count toward the Salesforce query row limit, so add a `LIMIT` where results may be large. An invalid query is an error the script can catch (`QueryError`). |
| `describe(objectName)` | Returns the fields of an object that the user can read, as `[{ name, label, type }]`. |
| `update(records)` | Updates the records in user mode and returns how many were updated. This changes data. |

A script may use up to 3,000 ms of CPU time; past that it stops with `QuotaExceeded`. The action returns the result as
JSON, or the error's name, message and line.

## Prerequisites

ForceScript in the org: deploy `force-app/main` from this repository, or install the ForceScript package.

## Deploy

```bash
sf project deploy start --source-dir force-app/examples/mcp-code-mode
```

## Add the action to an MCP server

Salesforce hosted MCP servers can expose invocable actions as tools on a custom server
([Build Custom MCP Servers](https://developer.salesforce.com/docs/platform/hosted-mcp-servers/guide/custom-servers.html),
[Invocable Actions](https://developer.salesforce.com/docs/platform/hosted-mcp-servers/guide/invocable-actions.html)).
In Setup, open Integration > Salesforce MCP Servers, create a custom server or edit one, and add the invocable action
`FjsCodeModeAction` ("Run a ForceScript script") as a tool. Then connect your MCP client to that server as described in
[Connect Claude with Salesforce Hosted MCP Servers](https://developer.salesforce.com/blogs/2026/05/connect-claude-with-salesforce-hosted-mcp-servers).

The tool's description and its input descriptions tell the agent the language, the functions and an example, so a
prompt in plain words is enough.

## Example

Prompt to the agent:

> Which accounts have at least two contacts? Give me the names and the counts.

A script the agent might send:

```js
const accounts = query("SELECT Id, Name FROM Account LIMIT 2000");
const counts = {};
for (const c of query("SELECT AccountId FROM Contact LIMIT 2000")) {
  counts[c.AccountId] = (counts[c.AccountId] ?? 0) + 1;
}
return accounts
  .filter(a => (counts[a.Id] ?? 0) >= 2)
  .map(a => ({ name: a.Name, contacts: counts[a.Id] }));
```

The agent receives only the resulting list, for example `[{"name":"Acme","contacts":2}]`.

## Security

A script reaches Salesforce only through the three functions above, and each of them acts with the permissions of the
user running the action (user mode for queries and updates, and only the fields that user can read for `describe`).
`update` changes data: remove it from `FjsCodeModeAction` if the tool should only read.
