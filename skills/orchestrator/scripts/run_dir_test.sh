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
const { spawnSync } = require('node:child_process');

const script = process.env.MO_RUN_DIR_JS;
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'run-dir-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const workspace = () => {
  const dir = path.join(root, `ws${++counter}`);
  fs.mkdirSync(dir);
  return dir;
};
const slashed = (p) => p.split(path.sep).join('/');
const runsOf = (ws) => path.join(ws, 'tmp', 'runs');

function reserve(ws, { slug = 'friction', date = '2026-12-06', bin = script, extra = [] } = {}) {
  const args = [bin, 'new', '--ws', ws, '--slug', slug, ...(date === null ? [] : ['--date', date]), ...extra];
  const done = spawnSync(process.execPath, args, { encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

function taken(res, ws, name) {
  assert.equal(res.status, 0, res.err);
  assert.equal(res.err, '');
  assert.equal(res.out, `${slashed(path.join(runsOf(ws), name))}\n`);
  assert.equal(path.isAbsolute(res.out.trim()), true, 'the printed path is absolute');
  assert.equal(fs.statSync(res.out.trim()).isDirectory(), true);
  assert.deepEqual(fs.readdirSync(res.out.trim()), []);
}

function refused(res, pattern) {
  assert.equal(res.status, 1, res.out);
  assert.equal(res.out, '');
  assert.match(res.err, /^run_dir: [^\n]+\n$/);
  assert.match(res.err, pattern);
}

function rejected(res, pattern) {
  assert.equal(res.status, 64, res.out);
  assert.equal(res.out, '');
  assert.match(res.err, /^run_dir: [^\n]+\nusage: node run_dir\.js new /);
  assert.match(res.err, pattern);
}

function mutantScript(original, replacement) {
  const dir = path.join(root, `mutant${++counter}`);
  fs.mkdirSync(dir);
  for (const name of ['run_dir.js', 'gate_util.js']) fs.copyFileSync(path.join(path.dirname(script), name), path.join(dir, name));
  const file = path.join(dir, 'run_dir.js');
  const source = fs.readFileSync(file, 'utf8');
  assert.equal(source.includes(original), true, 'the mutation target is absent from run_dir.js');
  fs.writeFileSync(file, source.replace(original, () => replacement));
  return file;
}

test('the first reservation creates the dated run directory under the workspace and prints its absolute path', () => {
  const ws = workspace();
  taken(reserve(ws), ws, '2026-12-06_friction');
});

test('a taken name moves on to -2, then -3', () => {
  const ws = workspace();
  taken(reserve(ws), ws, '2026-12-06_friction');
  taken(reserve(ws), ws, '2026-12-06_friction-2');
  taken(reserve(ws), ws, '2026-12-06_friction-3');
});

test('a name taken by something other than a directory is skipped too', () => {
  const ws = workspace();
  fs.mkdirSync(runsOf(ws), { recursive: true });
  fs.writeFileSync(path.join(runsOf(ws), '2026-12-06_friction'), 'a file\n');
  taken(reserve(ws), ws, '2026-12-06_friction-2');
});

test('an existing run directory keeps its files and a gap in the suffixes is not reused', () => {
  const ws = workspace();
  const first = path.join(runsOf(ws), '2026-12-06_friction');
  fs.mkdirSync(first, { recursive: true });
  fs.writeFileSync(path.join(first, 'index.md'), 'earlier run\n');
  fs.mkdirSync(path.join(runsOf(ws), '2026-12-06_friction-3'));
  taken(reserve(ws), ws, '2026-12-06_friction-2');
  taken(reserve(ws), ws, '2026-12-06_friction-4');
  assert.equal(fs.readFileSync(path.join(first, 'index.md'), 'utf8'), 'earlier run\n');
  assert.deepEqual(fs.readdirSync(first), ['index.md']);
});

test('other slugs and dates do not share a name', () => {
  const ws = workspace();
  taken(reserve(ws, { slug: 'alpha' }), ws, '2026-12-06_alpha');
  taken(reserve(ws, { slug: 'beta' }), ws, '2026-12-06_beta');
  taken(reserve(ws, { slug: 'alpha', date: '2026-12-07' }), ws, '2026-12-07_alpha');
});

test('without --date the name starts with the local date', () => {
  const ws = workspace();
  const res = reserve(ws, { date: null });
  assert.equal(res.status, 0, res.err);
  const now = new Date();
  const pad = (value) => String(value).padStart(2, '0');
  const expected = `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}_friction`;
  const name = path.basename(res.out.trim());
  assert.equal(name === expected || name.startsWith(`${expected}-`), true, `unexpected name ${name}`);
});

test('a workspace that is missing or not a directory is refused and nothing is created', () => {
  const missing = path.join(root, 'no-such-workspace');
  refused(reserve(missing), /is not a directory/);
  assert.equal(fs.existsSync(missing), false);
  const file = path.join(root, 'a-file');
  fs.writeFileSync(file, 'x\n');
  refused(reserve(file), /is not a directory/);
  assert.equal(fs.readFileSync(file, 'utf8'), 'x\n');
});

test('a tmp entry that is a file is refused and nothing is created', () => {
  const ws = workspace();
  fs.writeFileSync(path.join(ws, 'tmp'), 'a file\n');
  refused(reserve(ws), /cannot create/);
  assert.equal(fs.readFileSync(path.join(ws, 'tmp'), 'utf8'), 'a file\n');
  assert.deepEqual(fs.readdirSync(ws), ['tmp']);
});

test('an error other than a taken name is refused and creates nothing at that name', () => {
  const ws = workspace();
  refused(reserve(ws, { slug: 'x'.repeat(300) }), /cannot create/);
  assert.deepEqual(fs.readdirSync(runsOf(ws)), []);
});

const badArguments = [
  ['a slug with a path separator', { slug: 'a/b' }, /invalid slug: a\/b/],
  ['a slug that climbs out', { slug: '../x' }, /invalid slug: \.\.\/x/],
  ['a slug that starts with a dot', { slug: '.hidden' }, /invalid slug: \.hidden/],
  ['a slug with a space', { slug: 'a b' }, /invalid slug: a b/],
  ['a date that is not a date', { date: '12-06-2026' }, /--date must be YYYY-MM-DD: 12-06-2026/],
  ['a stray argument', { extra: ['stray'] }, /unexpected argument: stray/],
  ['an unknown flag', { extra: ['--force', 'yes'] }, /unknown argument: --force/],
];

for (const [label, options, pattern] of badArguments) {
  test(`${label} is a usage error and creates nothing`, () => {
    const ws = workspace();
    rejected(reserve(ws, options), pattern);
    assert.deepEqual(fs.readdirSync(ws), []);
  });
}

test('a missing --slug or --ws is a usage error', () => {
  const ws = workspace();
  const noSlug = spawnSync(process.execPath, [script, 'new', '--ws', ws], { encoding: 'utf8' });
  rejected({ status: noSlug.status, out: noSlug.stdout, err: noSlug.stderr }, /--slug is required/);
  const noWs = spawnSync(process.execPath, [script, 'new', '--slug', 'x'], { encoding: 'utf8' });
  rejected({ status: noWs.status, out: noWs.stdout, err: noWs.stderr }, /--ws is required/);
  assert.deepEqual(fs.readdirSync(ws), []);
});

test('an unknown operation is a usage error', () => {
  const done = spawnSync(process.execPath, [script, 'end', '--ws', workspace(), '--slug', 'x'], { encoding: 'utf8' });
  rejected({ status: done.status, out: done.stdout, err: done.stderr }, /unknown operation: end/);
});

test('control: a create that accepts an existing directory hands the same name out twice', () => {
  const bin = mutantScript('fs.mkdirSync(target);', 'fs.mkdirSync(target, { recursive: true });');
  const ws = workspace();
  const first = reserve(ws, { bin });
  const second = reserve(ws, { bin });
  assert.equal(first.status, 0, first.err);
  assert.equal(second.out, first.out, 'the mutated helper reuses the first name');
  assert.notEqual(second.out, `${slashed(path.join(runsOf(ws), '2026-12-06_friction-2'))}\n`);
});

test('control: a helper that does not step over a taken name is refused where the real one moves on', () => {
  const bin = mutantScript('if (err && err.code === "EEXIST") continue;', '');
  const ws = workspace();
  taken(reserve(ws, { bin }), ws, '2026-12-06_friction');
  refused(reserve(ws, { bin }), /cannot create/);
});
NODE
