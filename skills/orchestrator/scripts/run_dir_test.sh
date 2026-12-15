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

test('a taken name moves on to -2, then -3', () => {
  const ws = workspace();
  taken(reserve(ws), ws, '2026-12-06_friction');
  taken(reserve(ws), ws, '2026-12-06_friction-2');
  taken(reserve(ws), ws, '2026-12-06_friction-3');
});

NODE
