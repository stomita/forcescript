// Runs each case in regex-cases.mjs in Node.js and writes the expected values for the FjsRegex tests to a static resource.
// Usage: node generate-regex.mjs
import { writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { regexCases } from './regex-cases.mjs';

const OUT = fileURLToPath(
  new URL('../../force-app/main/default/staticresources/FjsRegexFixtures.json', import.meta.url)
);

const matchOf = (m) => (m ? { index: m.index, groups: [...m].map((g) => (g === undefined ? null : g)) } : null);

const fixtures = regexCases.map((c) => {
  let base;
  try {
    base = new RegExp(c.pattern, c.flags);
  } catch (err) {
    if (c.reject) {
      throw new Error(`A reject case is invalid in JavaScript too: /${c.pattern}/${c.flags}`);
    }
    return { pattern: c.pattern, flags: c.flags, error: 'SyntaxError' };
  }
  if (c.reject) {
    return { pattern: c.pattern, flags: c.flags, reject: true };
  }
  const plainFlags = c.flags.replace('g', '');
  const once = new RegExp(c.pattern, plainFlags);
  const all = new RegExp(c.pattern, plainFlags + 'g');
  const results = c.inputs.map((input) => ({
    input,
    test: once.test(input),
    first: matchOf(once.exec(input)),
    all: [...input.matchAll(all)].map(matchOf),
    replace: input.replace(once, c.replacement),
    replaceAll: input.replace(all, c.replacement),
    split: input.split(once).map((x) => (x === undefined ? null : x)),
    splitLimit: input.split(once, 2).map((x) => (x === undefined ? null : x)),
  }));
  return { pattern: c.pattern, flags: c.flags, replacement: c.replacement, source: base.source, results };
});

writeFileSync(OUT, JSON.stringify(fixtures, null, 1) + '\n');
console.log(`${fixtures.length} regex cases (${fixtures.filter((f) => f.reject).length} rejected, ${fixtures.filter((f) => f.error).length} errors) -> ${OUT}`);
