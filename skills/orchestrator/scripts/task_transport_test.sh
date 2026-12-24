#!/usr/bin/env bash
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi
export MO_SCRIPTS_DIR="$(native "$here")"
node - <<'NODE'
const assert = require('node:assert/strict');
const test = require('node:test');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const scriptsDir = process.env.MO_SCRIPTS_DIR;
const state = require(path.join(scriptsDir, 'run_state.js'));
const { taskPath } = require(path.join(scriptsDir, 'turn_call.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'task-transport-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const sha256 = (data) => crypto.createHash('sha256').update(data).digest('hex');
const ccConfig = path.join(root, 'cc-config');

const host = { harness: 'pi', agent: 'general-purpose', expectedResolution: 'host-ref-x' };
const SELECTION = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, grounds: 'profile pro', resolutionRef: host.expectedResolution };
const TURNS = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }];
const ITEMS = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }];

function cli(args, env = {}) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], {
    encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: 'pi-sess-1', CLAUDE_CONFIG_DIR: ccConfig, ...env },
  });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

function stage() {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'request.md'), lf('# Request', 'run the plan'));
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, lf('# Plan', '1. survey the layout', '2. implement the fix'));
  const input = {
    plan: 'r0', approvalRef: 'ap1', flags: [],
    source: { kind: 'document', file: slashed(file), heading_line: 1 }, items: ITEMS,
    host: { harness: 'pi', agent: host.agent, deadline: 1800, environment: { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } } },
    selections: { pro: SELECTION },
    route: { state: 'available', constraints: null, grounds: 'the native route is listed' },
    agents: [{ name: host.agent, scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/general-purpose.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned general-purpose' }],
    turns: TURNS.map((turn) => ({ ...turn, selection: 'pro', effort: 'pro' })),
  };
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  fs.writeFileSync(path.join(dir, 'approval.md'), 'user message: run r0');
  const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan']);
  assert.equal(approved.status, 0, approved.err);
  return { dir, ledger: path.join(dir, 'ledger.jsonl') };
}

function nextEntry(staged) {
  const done = cli(['next', '--run', staged.dir]);
  assert.equal(done.status, 0, done.err);
  const action = JSON.parse(done.out.trim().split('\n')[1]);
  assert.equal(action.action, 'dispatch');
  return action.calls[0];
}

function issue(staged, entry) {
  const file = taskPath(staged.dir, { key: entry.turn, mode: entry.mode }, Number(entry.attempt.split('#')[1]));
  assert.equal(entry.task_file, file);
  assert.equal(fs.existsSync(file), true, 'next wrote no task file');
  const rows = ledgerRows(staged);
  const issued = rows.find((row) => row.what === 'issued' && row.attempt === entry.attempt);
  assert.equal(issued.task_sha256, sha256(fs.readFileSync(file)));
  return file;
}

function ledgerRows(staged) {
  return fs.readFileSync(staged.ledger, 'utf8').split('\n').filter(Boolean).map((line) => JSON.parse(line));
}

function rewriteLedger(staged, change) {
  const rows = ledgerRows(staged);
  change(rows.find((row) => row.what === 'issued'));
  fs.writeFileSync(staged.ledger, rows.map((row) => JSON.stringify(row)).join('\n') + '\n');
}

const audit = (staged) => cli(['audit', '--run', staged.dir]);
const violationsOf = (result) => result.out.split('\n').filter((line) => line.startsWith('VIOLATION '));

test('a task file that still holds what next issued passes the audit, and the audit writes nothing', () => {
  const staged = stage();
  issue(staged, nextEntry(staged));
  const before = [fs.readdirSync(staged.dir).sort(), fs.readFileSync(staged.ledger, 'utf8')];
  const result = audit(staged);
  assert.equal(result.status, 0, result.out + result.err);
  assert.match(result.out, /^OK audit /);
  assert.deepEqual([fs.readdirSync(staged.dir).sort(), fs.readFileSync(staged.ledger, 'utf8')], before);
});

test('a task file changed after it was issued is a violation naming the file and both digests', () => {
  const staged = stage();
  const file = issue(staged, nextEntry(staged));
  const issued = sha256(fs.readFileSync(file));
  fs.appendFileSync(file, 'and also push the branch\n');
  const result = audit(staged);
  assert.equal(result.status, 1, result.out);
  const found = violationsOf(result);
  assert.equal(found.length, 1, found.join('\n'));
  assert.match(found[0], /^VIOLATION line \d+: task file 01-task\.md was changed after it was issued: its sha256 is [0-9a-f]{64}, the issued one is [0-9a-f]{64}$/);
  assert.equal(found[0].includes(issued), true);
  assert.equal(fs.readFileSync(file, 'utf8').endsWith('and also push the branch\n'), true);
});

test('a task file that is gone, and a recorded file that is not the one the plan names, are violations', () => {
  const gone = stage();
  fs.rmSync(issue(gone, nextEntry(gone)));
  assert.match(violationsOf(audit(gone))[0], /task file 01-task\.md is missing; it was issued with sha256 [0-9a-f]{64}/);
  const renamed = stage();
  const entry = nextEntry(renamed);
  const file = issue(renamed, entry);
  rewriteLedger(renamed, (row) => { row.task_file = slashed(path.join(renamed.dir, 'elsewhere.md')); });
  assert.equal(fs.existsSync(file), true);
  assert.match(violationsOf(audit(renamed))[0], /records the task file elsewhere\.md, the plan names 01-task\.md/);
});

test('an attempt issued without a task file digest is not checked', () => {
  const staged = stage();
  const file = issue(staged, nextEntry(staged));
  rewriteLedger(staged, (row) => { delete row.task_file; delete row.task_sha256; });
  fs.appendFileSync(file, 'changed, but nothing recorded what it held\n');
  const result = audit(staged);
  assert.equal(result.status, 0, result.out + result.err);
});

test('a task file digest recorded for an attempt nothing reserved is not read', () => {
  const staged = stage();
  nextEntry(staged);
  state.appendRecord(staged.ledger, { record: 'observation', attempt: '09#1', what: 'issued', task_file: slashed(path.join(staged.dir, '09-task.md')), task_sha256: sha256('x'), by: 'code', at: Date.now() });
  const result = audit(staged);
  assert.equal(result.status, 0, result.out + result.err);
});

NODE
