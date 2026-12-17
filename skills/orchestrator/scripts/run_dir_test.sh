#!/usr/bin/env bash
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi
export MO_RUN_DIR_JS="$(native "$here/run_dir.js")"
node - <<'NODE'
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFile, spawnSync } = require('node:child_process');
const { promisify } = require('node:util');

const script = process.env.MO_RUN_DIR_JS;
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'run-dir-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const workspace = () => fs.mkdtempSync(path.join(root, `ws ${++counter}-`));
const slashed = (p) => p.split(path.sep).join('/');
const runsOf = (ws) => path.join(ws, 'tmp', 'runs');
const name = '2026-12-06_friction';
const newArgs = (candidate) => [script, 'new', '--run-dir', candidate];

function reserve(candidate, extra = []) {
  const done = spawnSync(process.execPath, [...newArgs(candidate), ...extra], { encoding: 'utf8', cwd: root });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

function taken(res, runs, name) {
  assert.equal(res.status, 0, res.err);
  assert.equal(res.err, '');
  assert.equal(res.out, `${slashed(path.join(runs, name))}\n`);
  assert.equal(path.isAbsolute(res.out.trim()), true, 'the printed path is absolute');
  assert.equal(fs.statSync(res.out.trim()).isDirectory(), true);
  assert.deepEqual(fs.readdirSync(res.out.trim()), []);
}

test('creates only the named run, including under a workspace with spaces', () => {
  const runs = runsOf(workspace());
  fs.mkdirSync(runs, { recursive: true });
  taken(reserve(slashed(path.join(runs, name))), runs, name);
  assert.deepEqual(fs.readdirSync(runs), [name]);
});

test('taken names move on to -2 and -3 without touching an existing run or file', () => {
  const runs = runsOf(workspace());
  const candidate = path.join(runs, name);
  fs.mkdirSync(candidate, { recursive: true });
  fs.writeFileSync(path.join(candidate, 'ledger.jsonl'), 'previous run\n');
  taken(reserve(candidate), runs, `${name}-2`);
  assert.deepEqual(fs.readdirSync(candidate), ['ledger.jsonl']);
  assert.equal(fs.readFileSync(path.join(candidate, 'ledger.jsonl'), 'utf8'), 'previous run\n');
  fs.rmdirSync(`${candidate}-2`);
  fs.writeFileSync(`${candidate}-2`, 'occupied\n');
  taken(reserve(candidate), runs, `${name}-3`);
  assert.equal(fs.readFileSync(`${candidate}-2`, 'utf8'), 'occupied\n');
});

test('concurrent reservations get distinct directories', async () => {
  const runs = runsOf(workspace());
  fs.mkdirSync(runs, { recursive: true });
  const args = newArgs(path.join(runs, name));
  const exec = promisify(execFile);
  const results = await Promise.all([exec(process.execPath, args), exec(process.execPath, args)]);
  assert.deepEqual(results.map((r) => r.stdout.trim()).sort(), [`${slashed(runs)}/${name}`, `${slashed(runs)}/${name}-2`]);
  assert.deepEqual(fs.readdirSync(runs).sort(), [name, `${name}-2`]);
});

test('refuses a missing run root without creating parents', () => {
  const ws = workspace();
  const res = reserve(path.join(runsOf(ws), name));
  assert.equal(res.status, 1, res.err);
  assert.match(res.err, /must be prepared before reserving a run/);
  assert.equal(res.out, '');
  assert.deepEqual(fs.readdirSync(ws), []);
});

test('reserves on the second try once the refused run root is made with mkdir -p', () => {
  const ws = workspace();
  const runs = runsOf(ws);
  const first = reserve(path.join(runs, name));
  assert.equal(first.status, 1, first.err);
  assert.match(first.err, /must be prepared before reserving a run/);
  assert.equal(first.out, '');
  fs.mkdirSync(runs, { recursive: true });
  taken(reserve(path.join(runs, name)), runs, name);
});

test('refuses a linked run root without writing to its target', () => {
  const ws = workspace();
  const runs = runsOf(ws);
  const other = workspace();
  fs.mkdirSync(path.dirname(runs));
  fs.symlinkSync(other, runs, 'junction');
  const res = reserve(path.join(runs, name));
  assert.equal(res.status, 1, res.err);
  assert.match(res.err, /must be prepared before reserving a run/);
  assert.equal(res.out, '');
  assert.deepEqual(fs.readdirSync(other), []);
});

for (const [label, candidate, message] of [
  ['relative path', (runs) => path.relative(root, path.join(runs, name)), /must be an absolute path/],
  ['run root', (runs) => runs, /must be a direct child/],
  ['subfolder', (runs) => path.join(runs, 'nested', name), /must be a direct child/],
  ['dot segment', (runs) => `${runs}/nested/../${name}`, /without dot segments/],
  ['placeholder', (runs) => path.join(runs, 'YYYY-MM-DD_<slug>'), /must have the form/],
  ['invalid slug', (runs) => path.join(runs, '2026-12-06_not a slug'), /must have the form/],
  ['trailing dot', (runs) => path.join(runs, `${name}.`), /must have the form/],
  ['invalid calendar date', (runs) => path.join(runs, '2026-02-29_friction'), /valid calendar date/],
]) {
  test(`rejects ${label} without creating a run`, () => {
    const runs = runsOf(workspace());
    fs.mkdirSync(runs, { recursive: true });
    const res = reserve(candidate(runs));
    assert.equal(res.status, 64, res.err);
    assert.match(res.err, message);
    assert.equal(res.out, '');
    assert.deepEqual(fs.readdirSync(runs), []);
  });
}

test('rejects competing destinations without creating a run', () => {
  const runs = runsOf(workspace());
  fs.mkdirSync(runs, { recursive: true });
  const res = reserve(path.join(runs, name), ['--run-dir', path.join(runs, `${name}-other`)]);
  assert.equal(res.status, 64, res.err);
  assert.match(res.err, /give --run-dir exactly once/);
  assert.equal(res.out, '');
  assert.deepEqual(fs.readdirSync(runs), []);
});

NODE
