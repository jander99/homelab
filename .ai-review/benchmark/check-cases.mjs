#!/usr/bin/env node
// Validates the cases in cases/*.json against the schema ai-review-action's
// packages/benchmark/src/cases.ts enforces (validateCase), plus JSON parse,
// a non-zero exit when no cases are found, fixes for every bug in non-clean
// cases, and fix edits within MATCH_SLACK lines of their bug's ranges.
// Run: node .ai-review/benchmark/check-cases.mjs
import { readFileSync, readdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const KINDS = ['mined', 'seeded', 'clean'];
// Same slack as packages/benchmark/src/score.ts MATCH_SLACK.
const MATCH_SLACK = 3;
const dir = join(dirname(fileURLToPath(import.meta.url)), 'cases');
const isStringArray = (v) => Array.isArray(v) && v.every((l) => typeof l === 'string');

function validateCase(c, where) {
  const fail = (msg) => { throw new Error(`${where}: ${msg}`); };
  if (typeof c?.id !== 'string' || !c.id) fail('id must be a non-empty string');
  if (!KINDS.includes(c.kind)) fail(`kind must be one of ${KINDS.join(', ')}`);
  if (typeof c.diff !== 'string' || !c.diff.trim()) fail('diff must be non-empty');
  if (!c.files || typeof c.files !== 'object' || Array.isArray(c.files)) fail('files must be an object');
  if (!Array.isArray(c.bugs)) fail('bugs must be an array');
  if (c.kind === 'clean' && c.bugs.length > 0) fail('a clean case has no bugs');
  if (c.kind !== 'clean' && c.bugs.length === 0) fail(`a ${c.kind} case needs at least one bug`);
  const ids = new Set();
  for (const bug of c.bugs) {
    if (ids.has(bug.id)) fail(`bug id ${bug.id} is duplicated`);
    ids.add(bug.id);
    const text = c.files[bug.file];
    if (text === undefined) fail(`bug ${bug.id}: file ${bug.file} is not in files`);
    if (!c.diff.includes(`b/${bug.file}`)) fail(`bug ${bug.id}: file ${bug.file} is not in the diff`);
    const lines = text.split('\n').length;
    if (!Array.isArray(bug.ranges) || bug.ranges.length === 0) fail(`bug ${bug.id}: needs at least one range`);
    for (const r of bug.ranges) {
      if (!(r.startLine >= 1 && r.endLine >= r.startLine && r.endLine <= lines)) {
        fail(`bug ${bug.id}: range ${r.startLine}-${r.endLine} is outside ${bug.file} (${lines} lines)`);
      }
    }
  }
  // Stricter than the action: a non-clean case must carry fixes for every bug.
  // A clean case may omit fixes (the action allows that).
  if (c.kind !== 'clean' && (!c.fixes || typeof c.fixes !== 'object')) fail(`a ${c.kind} case needs a fixes object`);
  if (c.fixes !== undefined) {
    if (!c.fixes || typeof c.fixes !== 'object') fail('fixes must be an object');
    for (const bug of c.bugs) {
      const edits = c.fixes[bug.id] ?? [];
      if (edits.length === 0) fail(`bug ${bug.id}: needs at least one fix edit`);
      for (const e of edits) {
        if (typeof e?.file !== 'string' || !Number.isInteger(e.line) || e.line < 1 || !isStringArray(e.before) || !isStringArray(e.after)) {
          fail(`bug ${bug.id}: each edit needs file, line, before and after`);
        }
        const text = c.files[e.file];
        if (text === undefined) fail(`bug ${bug.id}: fix edit for ${e.file}, which the case does not carry`);
        if (text.split('\n').slice(e.line - 1, e.line - 1 + e.before.length).join('\n') !== e.before.join('\n')) {
          fail(`bug ${bug.id}: fix edit does not match ${e.file}:${e.line}`);
        }
        // Repo rule: an edit must sit within MATCH_SLACK lines of a bug range,
        // the same slack the scorer uses to match findings to bugs.
        const near = bug.ranges.some((r) => e.file === bug.file && e.line >= r.startLine - MATCH_SLACK && e.line <= r.endLine + MATCH_SLACK);
        if (!near) fail(`bug ${bug.id}: fix edit at ${e.file}:${e.line} is more than ${MATCH_SLACK} lines from its ranges`);
      }
    }
  }
}

const files = readdirSync(dir).filter((f) => f.endsWith('.json')).sort();
if (files.length === 0) {
  console.error(`no cases found in ${dir}`);
  process.exit(1);
}
let failed = 0;
console.log('id'.padEnd(34), 'kind'.padEnd(7), 'files', 'bugs', 'ranges', 'fix edits');
for (const f of files) {
  try {
    const c = JSON.parse(readFileSync(join(dir, f), 'utf8'));
    validateCase(c, f);
    const ranges = c.bugs.reduce((n, b) => n + b.ranges.length, 0);
    const edits = Object.values(c.fixes ?? {}).reduce((n, e) => n + e.length, 0);
    console.log(c.id.padEnd(34), c.kind.padEnd(7), String(Object.keys(c.files).length).padEnd(5), String(c.bugs.length).padEnd(4), String(ranges).padEnd(6), edits);
  } catch (err) {
    failed++;
    console.log(`${f}: FAIL ${err.message}`);
  }
}
console.log(`\n${files.length - failed}/${files.length} cases valid`);
process.exit(failed ? 1 : 0);
