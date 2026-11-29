// Runs each case in eval-cases.mjs in Node.js and writes the expected values for the ForceScript evaluation tests to a static resource.
// Host inputs are placed in the scope outside the function that wraps the script.
// Usage: npm run generate
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { evalCases } from './eval-cases.mjs';

const OUT = fileURLToPath(
  new URL('../../force-app/main/default/staticresources/FjsEvalFixtures.json', import.meta.url)
);

function runJs(mode, src, inputs) {
  const names = Object.keys(inputs);
  const body = mode === 'program' ? src : `return (\n${src}\n)`;
  const outer = new Function(...names, `return (function () {"use strict";\n${body}\n})();`);
  return outer(...names.map((n) => structuredClone(inputs[n])));
}

// Converts to a form that JSON can represent (undefined becomes null)
function toJson(v) {
  return JSON.parse(JSON.stringify(v === undefined ? null : v, (k, x) => (x === undefined ? null : x)));
}

const fixtures = evalCases.map((c) => {
  let expected;
  if (c.expect) {
    expected = c.expect;
  } else {
    try {
      expected = { result: toJson(runJs(c.mode, c.src, c.inputs)) };
    } catch (err) {
      expected = { error: err && err.name ? err.name : 'Error' };
    }
  }
  return { mode: c.mode, src: c.src, inputs: c.inputs, ...expected, override: Boolean(c.expect) };
});

writeFileSync(OUT, JSON.stringify(fixtures, null, 1) + '\n');
console.log(`${fixtures.length} eval cases (${fixtures.filter((f) => f.error).length} errors) -> ${OUT}`);
