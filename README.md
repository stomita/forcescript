# ForceScript

ForceScript is a scripting runtime for Salesforce Apex that executes glue logic written in a subset of JavaScript, passed in as a string at runtime.

## Why ForceScript?

When AI agents interact with Salesforce through MCP or tool-calling clients, making one API call per step causes unnecessary round trips and floods the LLM's context window with raw records. A key motivation for ForceScript is **server-side code mode** (similar to Cloudflare's Code Mode): sending a script once to filter, join, aggregate, and orchestrate inside Salesforce, and returning only the concise result.

ForceScript is designed as a general-purpose glue runtime, not just for AI agents. Because scripts may be written by AI models, admins, or business users rather than developers, the runtime is built around four principles:

- **Capability-bounded execution:** Running a script does not require `Author Apex`. Scripts cannot run SOQL, DML, callouts, or arbitrary Apex on their own—they reach data and external actions only through the `FjsFunction` classes the host registers, and those functions decide whose permissions apply (for example, using `WITH USER_MODE`).
- **Quota protection:** A configurable quota policy (`FjsLimitsQuota` by default) tracks CPU time, heap, instructions, and external function usage—including during compilation—and normally stops runaway scripts with a `QuotaExceeded` error that the host receives as an `FjsException`, before hitting Apex governor limits.
- **Familiar JavaScript subset:** Syntax and semantics follow a subset of JavaScript that both people and AI models already know, with documented differences from ECMAScript, source positions on errors, and `Decimal` arithmetic.
- **Direct SObject access:** Salesforce records are passed by reference without wrapping or JSON serialization, making server-side shaping and aggregation practical.

## Use cases

1. **Server-side code mode for AI agents**
   An agent needs the top 10 at-risk accounts with reasons—combining quarter-over-quarter pipeline drops, escalated cases open for *N*+ days, and 30 days of inactivity. Because this joins three unrelated objects by Account ID, computes dates, and scores results, neither SOQL nor Composite API can express it. With ForceScript, the agent sends one script and receives only the ranked top 10 with reasons.
2. **Configuration-driven expressions and rules**
   Admins or business users write field mappings, conditions, or calculation expressions as configuration data—like formula fields or Flow formulas, but with array operations, loops, and structured return values. The host evaluates them per record in expression mode (`rt.evaluate(...)`) with no deployment required.
3. **Configurable glue inside host workflows**
   Inside developer-built batches, triggers, or services, admins write or swap scripts that shape records and orchestrate host-registered functions (such as saving or notifying). Developers define the callable functions and input/output types (`FjsSignature`), and scripts cannot step outside those boundaries.

In all three cases, the script author does not need developer permissions and cannot exceed what the host exposes.

## Comparison with alternatives

- **Anonymous Apex:** Runs arbitrary code at runtime, but requires `Author Apex` permission and cannot be used for regular end-user operations.
- **Composite API:** Combines multiple requests into one round trip and passes earlier results forward, but only expresses a flat sequence of requests—no loops, branching, or cross-result joins, and raw responses still come back.
- **SOQL aggregation and subqueries:** Aggregates only within a single object and its relationships; cannot join unrelated objects.
- **DataWeave in Apex:** Handles data transformation, but scripts must be deployed as metadata rather than supplied as strings at runtime, and cannot call external functions.

## Quick start

```apex
FjsRuntime rt = new FjsRuntime()
    .register('findAccounts', new FindAccounts()); // an FjsFunction defined by the host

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

Compiled programs are cached within the transaction, and `FjsScript.compile` / `FjsScript.compileExpression` can be used to compile once and run repeatedly across records.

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
# Deploy the Apex source
sf project deploy start --source-dir force-app

# Run the Apex test suite
sf apex run test --test-level RunLocalTests
```

## Limitations

- **JavaScript subset:** ForceScript does not aim to reproduce all of ECMAScript. See [The ForceScript language](docs/language.md) for supported features and intentional differences.
- **Numeric and locale behavior:** Numbers use Apex `Decimal`, so results can differ from JavaScript IEEE 754 floating-point math. There are no locale-dependent features.
- **Interpreted performance:** A script uses roughly 10 to 15 times the CPU time of the same logic written in Apex. As a rough guide, filtering, mapping and summing 10,000 records takes about a fifth of the 10-second CPU limit of a synchronous transaction.
- **Single-transaction scope:** Execution does not persist state across transactions.
- **Best-effort governor-limit protection:** Quotas normally stop runaway scripts with `QuotaExceeded`, but this is not a guarantee—scripts that allocate large amounts of heap very quickly can still hit an uncatchable Apex `System.LimitException`.

## Naming

- The product name is `ForceScript`; folder, repository, and other lowercase identifiers use `forcescript`.
- Every top-level Apex class uses the prefix `Fjs` (such as `FjsRuntime`, `FjsScript`, `FjsFunction`) so the source can be deployed without a namespace.

## License

MIT License. See [LICENSE](LICENSE).
