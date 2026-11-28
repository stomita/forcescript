# ForceScript

ForceScript is a scripting language with JavaScript-like syntax that runs on the Salesforce Apex runtime. It is meant for glue code: scripts that call Apex functions registered by the host, pass Salesforce records between them, and transform data with branches, loops, and lambdas.

The syntax follows a subset of JavaScript so that people and AI models can write scripts with what they already know. Matching JavaScript semantics in every detail is not a goal.

## Naming

- The product name is written `ForceScript`. Folder, repository, and other lowercase identifiers use `forcescript`.
- Every top-level Apex class starts with the prefix `Fjs` (for example `FjsParser`, `FjsRuntime`, `FjsFunction`, `FjsParserTest`), because the code may be deployed without a namespace.
- Helper types that only serve one class are inner classes of that class, so they need no prefix of their own.
