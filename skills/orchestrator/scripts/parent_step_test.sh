#!/usr/bin/env bash
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi
export MO_SCRIPTS_DIR="$(native "$here")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/parent_step.test.js" <<'NODE'
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const scripts = process.env.MO_SCRIPTS_DIR;
const script = path.join(scripts, 'parent_step.js');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'parent-step-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
function git(cwd, ...args) {
  const done = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...args], { cwd, encoding: 'utf8' });
  assert.equal(done.status, 0, done.stderr);
  return done.stdout.trim();
}
function setup() {
  const base = path.join(root, `case${++counter}`);
  const repo = path.join(base, 'repo');
  const run = path.join(base, 'run');
  fs.mkdirSync(repo, { recursive: true });
  fs.mkdirSync(run);
  git(repo, 'init', '-q');
  git(repo, 'config', 'core.autocrlf', 'false');
  fs.writeFileSync(path.join(repo, '.gitignore'), 'ignored/\n');
  fs.writeFileSync(path.join(repo, 'a.txt'), 'a\n');
  fs.writeFileSync(path.join(repo, 'b.txt'), 'b\n');
  git(repo, 'add', '.');
  git(repo, 'commit', '-q', '-m', 'base');
  return { base, repo, run, outside: path.join(base, 'outside.md') };
}
function request(ctx, fields = {}) {
  const file = path.join(ctx.run, 'step.json');
  fs.writeFileSync(file, JSON.stringify({ repo: ctx.repo, designation: 'context', words: null, declare: [ctx.outside], ...fields }));
  return file;
}
function step(ctx, op, extra = [], bin = script) {
  const args = op === 'begin' ? ['begin', '--run', ctx.run, '--input', extra[0] ?? request(ctx)] : ['end', '--run', ctx.run];
  const done = spawnSync(process.execPath, [bin, ...args], { encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr };
}
function lines(ctx) {
  return fs.readFileSync(path.join(ctx.run, 'direct-actions.jsonl'), 'utf8').trim().split('\n').map((line) => JSON.parse(line));
}
function work(ctx) {
  fs.writeFileSync(path.join(ctx.repo, 'a.txt'), 'a changed\n');
  fs.writeFileSync(path.join(ctx.repo, 'b.txt'), 'b changed\n');
  git(ctx.repo, 'commit', '-q', '-m', 'b', '--', 'b.txt');
  fs.writeFileSync(path.join(ctx.repo, 'c.txt'), 'c\n');
  fs.mkdirSync(path.join(ctx.repo, 'ignored'));
  fs.writeFileSync(path.join(ctx.repo, 'ignored', 'x.txt'), 'x\n');
  fs.writeFileSync(ctx.outside, 'outside\n');
}
function recordsTheWork(ctx, line) {
  assert.deepEqual(line.files.map((row) => row.path), ['a.txt', 'b.txt', 'c.txt'], 'tracked, committed and untracked changes are recorded; the ignored file is not');
  assert.ok(line.files.every((row) => row.before !== row.after));
  assert.equal(line.files[2].before, null);
  assert.notEqual(line.head_before, line.head_after, 'the commit moved HEAD');
  assert.equal(line.head_after, git(ctx.repo, 'rev-parse', 'HEAD'));
  assert.deepEqual(line.declared.map((row) => [path.resolve(row.path), row.before === null, row.after === null]), [[path.resolve(ctx.outside), true, false]]);
}

test('begin and end record tracked, committed and untracked changes, HEAD and declared paths, and nothing else', () => {
  const ctx = setup();
  const begun = step(ctx, 'begin');
  assert.equal(begun.status, 0, begun.err);
  assert.match(begun.out, /^OK parent-step begin repo=.* head=[0-9a-f]{40}\n$/);
  work(ctx);
  const ended = step(ctx, 'end');
  assert.equal(ended.status, 0, ended.err);
  assert.equal(ended.out, 'OK parent-step end line=1 files=3 declared-changed=1 head=moved\n');
  const [line] = lines(ctx);
  recordsTheWork(ctx, line);
  assert.deepEqual([line.record, line.designation, line.words], ['direct-action', 'context', null]);
  assert.match(line.began, /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$/);
  assert.ok(!fs.existsSync(path.join(ctx.run, '.parent-step.json')), 'end closes the step');
});

test('a file already changed before begin counts only when the step changes it again', () => {
  const ctx = setup();
  fs.writeFileSync(path.join(ctx.repo, 'a.txt'), 'dirty before\n');
  assert.equal(step(ctx, 'begin').status, 0);
  assert.equal(step(ctx, 'end').out, 'OK parent-step end line=1 files=0 declared-changed=0 head=same\n');
  assert.equal(step(ctx, 'begin').status, 0);
  git(ctx.repo, 'checkout', '--', 'a.txt');
  assert.equal(step(ctx, 'end').out, 'OK parent-step end line=2 files=1 declared-changed=0 head=same\n');
  const second = lines(ctx)[1];
  assert.deepEqual(second.files.map((row) => row.path), ['a.txt']);
  assert.equal(second.files[0].after, git(ctx.repo, 'rev-parse', 'HEAD:a.txt'), 'reverting to HEAD is a change of the step');
});

NODE
node "$work/parent_step.test.js"
