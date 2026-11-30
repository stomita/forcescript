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
  const froms = c.froms || [];
  const limits = c.limits || [2];
  const replacements = c.replacements || [c.replacement];
  const plain = (xs) => xs.map((x) => (x === undefined ? null : x));
  const results = c.inputs.map((input) => ({
    input,
    test: once.test(input),
    first: matchOf(once.exec(input)),
    // The first match that starts at the index or later (a g regular expression starts at lastIndex)
    from: froms.map((i) => {
      const g = new RegExp(c.pattern, plainFlags + 'g');
      g.lastIndex = i;
      return matchOf(g.exec(input));
    }),
    all: [...input.matchAll(all)].map(matchOf),
    replace: replacements.map((rep) => input.replace(once, rep)),
    replaceAll: replacements.map((rep) => input.replace(all, rep)),
    split: plain(input.split(once)),
    splitLimits: limits.map((n) => plain(input.split(once, n))),
  }));
  return { pattern: c.pattern, flags: c.flags, froms, limits, replacements, source: base.source, results };
});

writeFileSync(OUT, JSON.stringify(fixtures, null, 1) + '\n');
console.log(`${fixtures.length} regex cases (${fixtures.filter((f) => f.reject).length} rejected, ${fixtures.filter((f) => f.error).length} errors) -> ${OUT}`);
