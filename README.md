<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/logo-dark.svg">
    <img alt="ForceScript" src="docs/images/logo.svg" width="360">
  </picture>
</h1>

Run JavaScript-like scripts, supplied at runtime, inside Salesforce Apex—working directly on records and calling only the functions your host exposes.

ForceScript is a scripting runtime for Apex that executes glue logic written in a subset of JavaScript, passed in as a string at runtime.

## Quick start

```apex
FjsRuntime rt = new FjsRuntime()
    .register('findAccounts', new FindAccounts()); // an external function the script can call

// Program mode: the source is the body of a function
String script =
    'const totals = {};\n' +
    'for (const o of rows) {\n' +
    '  if (o.IsWon && o.Amount >= threshold) totals[o.AccountId] = (totals[o.AccountId] ?? 0) + o.Amount;\n' +
    '}\n' +
    'return findAccounts(Object.keys(totals)).map(a => ({ name: a.Name, total: totals[a.Id] }));';
Object result = rt.run(script, new Map<String, Object>{
    'rows' => opportunities,
    'threshold' => 1000
});

// Expression mode: the source is a single expression
Object total = rt.evaluate('rec.Amount * rate', new Map<String, Object>{
    'rec' => opp,
    'rate' => 1.1
});
```

Compiled programs are cached within the transaction, and `rt.compile` / `rt.compileExpression` can be used to compile once and run repeatedly across records.

## Why ForceScript?

When AI agents work with Salesforce through MCP or tool-calling clients, multi-step queries quickly become slow, noisy and costly. A key motivation for ForceScript is server-side code mode (similar to Cloudflare's Code Mode):

- Without a server-side script layer: the agent makes repeated API round trips and pulls raw Salesforce records into the LLM's context window just to filter, join, and rank them. Salesforce counts each call an outside AI agent makes as an action, against a monthly allowance and billed beyond it, so every round trip also uses up actions.
- With ForceScript: the agent sends one script into Salesforce, joins and aggregates records inside Salesforce, and receives only the concise result, in one call instead of many.

ForceScript is built as a general-purpose glue runtime, not just for AI agents. Whether scripts are written by AI models, admins, or business users, the runtime lets you expose real programmability inside guardrails you control:

- **Ship logic as data, inside host guardrails:** Running a script does not require `Author Apex`. Scripts reach Salesforce data and external actions (SOQL, DML, callouts, Apex) only through the `FjsFunction` classes the host registers, and those functions decide whose permissions apply (for example, using `WITH USER_MODE`).
- **Protect the host transaction with quotas:** A configurable quota policy (`FjsLimitsQuota` by default) tracks CPU time, heap, instructions, and external function usage—including during compilation—and normally stops runaway scripts with a `QuotaExceeded` error that the host receives as an `FjsException`, before hitting Apex governor limits.
- **Write in familiar JavaScript:** Both AI models and people can write scripts using a subset of JavaScript they already know, with documented differences from ECMAScript, source positions on errors, and `Decimal` arithmetic.
- **Work directly on SObjects:** Salesforce records are passed by reference without wrapping or JSON serialization, making server-side shaping and aggregation practical.

## Use cases

1. **Server-side code mode for AI agents**
   An agent needs the top 10 at-risk accounts with reasons—combining quarter-over-quarter pipeline drops, escalated cases open for *N*+ days, and 30 days of inactivity. Because this joins three unrelated objects by Account ID, computes dates, and scores results, neither SOQL nor Composite API can express it. With ForceScript, the agent sends one script and receives only the ranked top 10 with reasons.
2. **Configuration-driven expressions and rules**
   Admins or business users write field mappings, conditions, or calculation expressions as configuration data—with the immediacy of formula fields or Flow formulas, plus array operations, loops, and structured return values. The host evaluates them per record in expression mode (`rt.evaluate(...)`) with no deployment required.
3. **Configurable glue inside host workflows**
   Inside developer-built batches, triggers, or services, admins write or swap scripts that shape records and orchestrate host-registered functions (such as saving or notifying). Developers define the callable functions and input/output types (`FjsSignature`), giving admins flexibility without stepping outside those boundaries.

In all three cases, authors can deliver logic without developer permissions, while the host stays in control of every capability.

## Comparison with alternatives

- **Anonymous Apex:** Runs arbitrary code at runtime, but requires `Author Apex` permission and cannot be used for regular end-user operations.
- **Composite API:** Combines multiple requests into one round trip and passes earlier results forward, but only expresses a flat sequence of requests—no loops, branching, or cross-result joins, and raw responses still come back.
- **SOQL aggregation and subqueries:** Aggregates only within a single object and its relationships; cannot join unrelated objects.
- **DataWeave in Apex:** Handles data transformation, but scripts must be deployed as metadata rather than supplied as strings at runtime, and cannot call external functions.

## Documentation

- [The ForceScript language](docs/language.md) — supported syntax, built-ins, value types, and differences from ECMAScript.
- [Host API](docs/host-api.md) — `FjsRuntime`, program and expression modes, type declarations, error handling, extending scripts, and quotas.

## Installation and testing

### Requirements

- [Salesforce CLI](https://developer.salesforce.com/tools/salesforcecli) (`sf`)
- Node.js *(contributors only)*: needed only when regenerating parser/evaluator test fixtures (`npm run generate` in `tools/parser-fixtures`).

### Deploy and run tests

A scratch org definition is provided in `config/project-scratch-def.json`.

```bash
# Deploy the runtime
sf project deploy start --source-dir force-app/main

# Run the Apex test suite
sf apex run test --test-level RunLocalTests
```

`force-app/main` is the runtime. `force-app/examples` holds samples, which are not part of the runtime:
[MCP code mode](force-app/examples/mcp-code-mode/README.md) lets an AI agent run scripts through a Salesforce hosted MCP
server.

## Limitations

- **JavaScript subset:** ForceScript does not aim to reproduce all of ECMAScript. See [The ForceScript language](docs/language.md) for supported features and intentional differences.
- **Numeric and locale behavior:** Numbers use Apex `Decimal`, so results can differ from JavaScript IEEE 754 floating-point math. There are no locale-dependent features.
- **Interpreted performance:** A script uses roughly 10 to 15 times the CPU time of the same logic written in Apex. As a rough guide, filtering, mapping and summing 10,000 records takes about a fifth of the 10-second CPU limit of a synchronous transaction.
- **Single-transaction scope:** Execution does not persist state across transactions.
- **Best-effort governor-limit protection:** Quotas normally stop runaway scripts with `QuotaExceeded`, but this is not a guarantee—scripts that allocate large amounts of heap very quickly can still hit an uncatchable Apex `System.LimitException`.

## Naming

- The product name is `ForceScript`; folder, repository, and other lowercase identifiers use `forcescript`.
- Every top-level Apex class uses the prefix `Fjs` (such as `FjsRuntime`, `FjsProgram`, `FjsFunction`) so the source can be deployed without a namespace.

## License

MIT License. See [LICENSE](LICENSE).
