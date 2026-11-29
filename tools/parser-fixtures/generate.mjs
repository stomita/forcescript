// Parses each case in cases.mjs with acorn and writes the expected values for the ForceScript parser tests to a static resource.
// Usage: npm run generate
import * as acorn from 'acorn';
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { cases } from './cases.mjs';

const OUT = fileURLToPath(
  new URL('../../force-app/main/default/staticresources/FjsParserFixtures.json', import.meta.url)
);

// Wraps the source as the body of a strict-mode function. Host inputs are treated as living in the scope outside the function
function parseWithAcorn(mode, src) {
  const opts = { ecmaVersion: 2022, sourceType: 'script' };
  if (mode === 'program') {
    const ast = acorn.parse(`(function () {"use strict";\n${src}\n})`, opts);
    return ast.body[0].expression.body.body.slice(1);
  }
  const ast = acorn.parse(`(function () {"use strict"; return (\n${src}\n)})`, opts);
  return ast.body[0].expression.body.body[1].argument;
}

// Removes positions and the source text (raw)
function normalize(node) {
  if (Array.isArray(node)) return node.map(normalize);
  if (node === null || typeof node !== 'object') return node;
  const out = {};
  for (const [k, v] of Object.entries(node)) {
    if (k === 'start' || k === 'end' || k === 'loc' || k === 'range' || k === 'directive') continue;
    if (k === 'raw' && node.type === 'Literal') continue;
    out[k] = normalize(v);
  }
  return out;
}

const fixtures = [];
let jsErrors = 0;
for (const c of cases) {
  let ast = null;
  let jsError = null;
  try {
    ast = normalize(parseWithAcorn(c.mode, c.src));
  } catch (err) {
    jsError = err.message;
    jsErrors++;
  }
  if (c.reject && jsError) {
    throw new Error(`A reject case is a syntax error in ECMAScript too: ${JSON.stringify(c.src)} (${jsError})`);
  }
  fixtures.push({
    mode: c.mode,
    src: c.src,
    // Whether ForceScript should report a syntax error
    error: Boolean(c.reject || jsError),
    reject: Boolean(c.reject),
    ast: c.reject ? null : ast,
  });
}

writeFileSync(OUT, JSON.stringify(fixtures, null, 1) + '\n');
console.log(`${fixtures.length} cases (${jsErrors} ECMAScript syntax errors, ${cases.filter((c) => c.reject).length} ForceScript rejections) -> ${OUT}`);
