#!/usr/bin/env bash
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi
export MO_RUN_STATE_JS="$(native "$here/run_state.js")"
node - <<'NODE'
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync, spawn } = require('node:child_process');

const modulePath = process.env.MO_RUN_STATE_JS;
const state = require(modulePath);
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'run-state-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const ledgerFile = () => path.join(root, `ledger${++counter}.jsonl`);

test('the canonical form ignores object key order and keeps array order', () => {
  assert.equal(state.canonical({ b: 1, a: { d: 2, c: 3 } }), state.canonical({ a: { c: 3, d: 2 }, b: 1 }));
  assert.notEqual(state.canonical({ a: [1, 2] }), state.canonical({ a: [2, 1] }), 'an array order that carries meaning must change the plan hash');
});

const malformed = [
  ['a line that is a JSON array', '[1]\n'],
  ['a record with no record name', '{"id":"r0"}\n'],
  ['a last line with no newline', '{"record":"plan"}'],
];
for (const [label, text] of malformed) {
  test(`${label} is refused with its line number and nothing is guessed`, () => {
    const file = ledgerFile();
    fs.writeFileSync(file, text);
    assert.throws(() => state.readRecords(file), (error) => error instanceof state.Refusal && /line \d+/.test(error.message));
  });
}

test('the first claim on a key wins and a second claim on it loses', () => {
  const file = ledgerFile();
  const first = state.claim(file, { kind: 'start', keys: ['r0'] });
  const second = state.claim(file, { kind: 'start', keys: ['r0'] });
  assert.equal(first.won, true);
  assert.equal(second.won, false, 'a repeated start of the same plan must not both be granted');
});

test('a group claim is one row: any held key loses the whole row and frees nothing', () => {
  const file = ledgerFile();
  assert.equal(state.claim(file, { kind: 'reserve', keys: ['02'] }).won, true);
  const group = state.claim(file, { kind: 'reserve', keys: ['02', '03'] });
  assert.equal(group.won, false);
  assert.equal(state.claim(file, { kind: 'reserve', keys: ['03'] }).won, true, 'the key of a losing group row must stay free');
});

test('a claim needs a kind and a non-empty list of distinct text keys', () => {
  const file = ledgerFile();
  for (const bad of [{ keys: ['a'] }, { kind: 'start' }, { kind: 'start', keys: [] }, { kind: 'start', keys: [1] }, { kind: 'start', keys: ['a', 'a'] }, { kind: 'start', keys: [''] }]) {
    assert.throws(() => state.claim(file, bad), state.Refusal);
  }
  assert.equal(fs.existsSync(file), false);
});

test('a claim row in the ledger with a bad shape makes the replay refuse', () => {
  const file = ledgerFile();
  fs.writeFileSync(file, '{"record":"claim","kind":"start","keys":"r0","id":"x"}\n');
  assert.throws(() => state.replay(state.readRecords(file)), state.Refusal);
});

test('the winner gets a token and the ledger holds only its hash', () => {
  const file = ledgerFile();
  const got = state.claim(file, { kind: 'reserve', keys: ['02'], withToken: true });
  assert.equal(typeof got.token, 'string');
  assert.equal(fs.readFileSync(file, 'utf8').includes(got.token), false, 'the token itself must never reach the ledger');
  const replayed = state.replay(state.readRecords(file));
  assert.equal(state.holdsToken(replayed, 'reserve', '02', got.token), true);
  assert.equal(state.holdsToken(replayed, 'reserve', '02', 'wrong'), false);
  assert.equal(state.holdsToken(replayed, 'reserve', '03', got.token), false);
});

const worker = path.join(root, 'worker.js');
fs.writeFileSync(worker, [
  "const state = require(process.argv[2]);",
  "const [file, kind, key] = process.argv.slice(3);",
  "const result = state.claim(file, { kind, keys: [key] });",
  "process.stdout.write(result.won ? 'won' : 'lost');",
].join('\n'));

function race(modulePathToUse, file, count) {
  return Promise.all(Array.from({ length: count }, () => new Promise((resolve) => {
    const child = spawn(process.execPath, [worker, modulePathToUse, file, 'start', 'r0'], { stdio: ['ignore', 'pipe', 'inherit'] });
    let out = '';
    child.stdout.on('data', (chunk) => { out += chunk; });
    child.on('close', () => resolve(out));
  })));
}

test('eight processes claiming one key at once yield exactly one winner', async () => {
  const outcomes = await race(modulePath, ledgerFile(), 8);
  assert.equal(outcomes.filter((outcome) => outcome === 'won').length, 1, `outcomes: ${outcomes.join(',')}`);
  assert.equal(outcomes.filter((outcome) => outcome === 'lost').length, 7);
});
NODE
