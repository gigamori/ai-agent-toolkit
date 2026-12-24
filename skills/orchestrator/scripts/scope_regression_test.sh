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
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const scriptsDir = process.env.MO_SCRIPTS_DIR;
const state = require(path.join(scriptsDir, 'run_state.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'scope-regression-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const pause = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

function cli(args, env = {}) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '', ...env } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const ROUTE = { state: 'available', constraints: null, grounds: 'the native route is listed' };
const PI = {
  host: { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT },
  selection: { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' },
  agents: [{ name: 'general-purpose', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/general-purpose.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'the listing shows general-purpose' }],
};
const CC = {
  host: { harness: 'cc', agent: 'general-purpose', deadline: 1800 },
  selection: { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'sonnet', thinking: { state: 'undisclosed' }, grounds: 'profile pro' },
  agents: [{ name: 'general-purpose', scope: null, state: 'found', tools: null, disallowedTools: ['Agent'], grounds: 'the listing shows general-purpose' }],
};

function bound(input, binding = PI) {
  return {
    host: binding.host, selections: { pro: binding.selection }, route: ROUTE, agents: binding.agents,
    ...input,
    turns: input.turns.map((turn) => (turn.mode === null ? turn : { ...turn, selection: 'pro', effort: 'pro' })),
  };
}

const DOC = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change');
const ITEMS = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
const TURNS = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }];
const GATE = [{ target: '01', holds: ['02'], basis: 'survey the layout' }];
const hashOf = (result) => /hash=([0-9a-f]{64})/.exec(result.out)[1];

function stage({ flags = [], gates, binding = PI, request } = {}) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, DOC);
  if (request !== undefined || flags.length > 0) fs.writeFileSync(path.join(dir, 'request.md'), request ?? lf(`launch ${flags.join(' ')}`));
  const input = bound({
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: ITEMS, turns: TURNS, ...(gates === undefined ? {} : { gates }), ...(flags.length > 0 ? { flags } : {}),
  }, binding);
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const made = cli(['init', '--run', dir, '--input', inputFile]);
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), made, hash: made.status === 0 ? hashOf(made) : null };
}

function ready(options) {
  const staged = stage(options);
  assert.equal(staged.made.status, 0, staged.made.err);
  return staged;
}

function approve(staged, { kind = 'user-plan', evidence = 'user message: run plan r0', extra = [], env = {}, plan = 'r0', hash } = {}) {
  if (kind === 'user-plan') fs.writeFileSync(path.join(staged.dir, 'approval.md'), evidence);
  return cli(['approve', '--run', staged.dir, '--plan', plan, '--hash', hash ?? staged.hash, '--kind', kind, ...extra], env);
}

const rows = (staged) => state.readRecords(staged.ledger).map((entry) => entry.record);
const startOf = (staged) => rows(staged).find((row) => row.record === 'claim' && row.kind === 'start');
const bytes = (staged) => fs.readFileSync(staged.ledger, 'utf8');

function refused(result, pattern, label, status = 1) {
  assert.equal(result.status, status, `${label}: expected exit ${status}, got ${result.status}: ${result.out}${result.err}`);
  assert.match(result.err, pattern, label);
}

function refusedUntouched(staged, work, pattern, label, status = 1) {
  const before = bytes(staged);
  refused(work(), pattern, label, status);
  assert.equal(bytes(staged), before, `${label}: the ledger changed`);
}

test('a launched --until bounds the run when the caller leaves --until out', () => {
  const staged = ready({ flags: ['--until=2'] });
  const done = approve(staged);
  assert.equal(done.status, 0, done.err);
  assert.equal(startOf(staged).data.until, 2);
  assert.match(done.out, /until=2 /);
});

test('an --until that differs from the launched one is refused before anything is recorded', () => {
  const staged = ready({ flags: ['--until=2'] });
  refusedUntouched(staged, () => approve(staged, { extra: ['--until', '1'] }), /--until 1 contradicts --until=2 in the launch's tokens/, 'a different --until', 64);
  assert.equal(approve(staged, { extra: ['--until', '2'] }).status, 0);
  assert.equal(startOf(staged).data.until, 2);
});

test('--until named only in the evidence is refused, never read as a range and never dropped', () => {
  const staged = ready();
  refusedUntouched(staged, () => approve(staged, { evidence: 'go --until 2' }), /--until=2, but/, 'a range in prose only', 64);
  assert.equal(approve(staged, { evidence: 'go --until 2', extra: ['--until', '2'] }).status, 0);
  assert.equal(startOf(staged).data.until, 2);
});

test('a launched --release-gates releases each gate once, with or without the caller repeating it', () => {
  const alone = ready({ flags: ['--release-gates=01'], gates: GATE });
  assert.equal(approve(alone).status, 0);
  assert.deepEqual(startOf(alone).data.released, ['01']);
  const repeated = ready({ flags: ['--release-gates=01'], gates: GATE });
  assert.equal(approve(repeated, { extra: ['--release-gates=01'] }).status, 0);
  assert.deepEqual(startOf(repeated).data.released, ['01']);
});

test('a caller\'s --release-gates that differs from the launched one is refused', () => {
  const staged = ready({ flags: ['--release-gates=01'], gates: GATE });
  refusedUntouched(staged, () => approve(staged, { evidence: 'go --release-gates', extra: ['--release-gates'] }), /--release-gates contradicts --release-gates=01 in the launch's tokens/, 'all gates against one', 64);
});

test('a gate is never released from prose', () => {
  const staged = ready({ gates: GATE });
  assert.equal(approve(staged, { evidence: 'go, and release gate 01 as well' }).status, 0);
  assert.deepEqual(startOf(staged).data.released, []);
});

for (const [token, label] of [['--until=99999999999999999999999', '--until'], ['--auto=99999999999999999999999', '--auto'], ['--replans=99999999999999999999999', '--replans']]) {
  test(`a launch ${label} too large to count is refused at init`, () => {
    const staged = stage({ flags: [token] });
    refused(staged.made, /too large/, `${label} too large`);
  });
}

test('an --until too large to count is refused at approve before the ledger changes', () => {
  const staged = ready();
  refusedUntouched(staged, () => approve(staged, { extra: ['--until', '99999999999999999999999'] }), /too large/, 'an --until too large', 64);
});

test('a plan bound to another harness than the session is refused before any start is recorded', () => {
  const pi = ready();
  refusedUntouched(pi, () => approve(pi, { env: { CLAUDE_CODE_SESSION_ID: 'cc-1' } }), /bound to Pi and this session runs on Claude Code/, 'Pi plan, Claude Code session');
  const cc = ready({ binding: CC });
  refusedUntouched(cc, () => approve(cc, { env: { PI_SESSION_ID: 'pi-1' } }), /bound to Claude Code and this session runs on Pi/, 'Claude Code plan, Pi session');
  assert.equal(approve(pi, { env: { PI_SESSION_ID: 'pi-1' } }).status, 0);
  assert.equal(approve(cc, { env: { CLAUDE_CODE_SESSION_ID: 'cc-1' } }).status, 0);
  const unknown = ready();
  assert.equal(approve(unknown).status, 0);
});

function mutatePlan(staged, change) {
  const lines = bytes(staged).split('\n');
  const row = JSON.parse(lines[0]);
  assert.equal(row.record, 'plan');
  change(row.plan);
  row.hash = state.planHash(row.plan);
  lines[0] = JSON.stringify(row);
  fs.writeFileSync(staged.ledger, lines.join('\n'));
  return row.hash;
}

const LEGACY = [
  ['no start mode', (plan) => { delete plan.start; }],
  ['no re-plan limit', (plan) => { plan.auto = null; }],
  ['flags that are no list', (plan) => { plan.flags = '--auto'; }],
  ['no decider', (plan) => { delete plan.decider; }],
  ['a continuation without its fields', (plan) => { plan.continues = {}; }],
];
for (const [label, change] of LEGACY) {
  test(`a legacy plan with ${label} is refused before anything is recorded`, () => {
    const staged = ready();
    const hash = mutatePlan(staged, change);
    refusedUntouched(staged, () => approve(staged, { hash }), /run init again/, label);
  });
}

test('an unknown plan id is a refusal, never a crash', () => {
  const staged = ready();
  refusedUntouched(staged, () => approve(staged, { plan: 'nope' }), /plan nope/, 'an unknown plan');
});

test('--auto=0 in the request is no authority for --auto at init, and an automatic start records the code\'s own Start line', () => {
  const staged = stage({ flags: ['--auto'], request: lf('launch --auto=0') });
  refused(staged.made, /--auto is not in request\.md/, 'a longer token is another token', 64);
  const real = ready({ flags: ['--auto'] });
  refusedUntouched(real, () => cli(['approve', '--run', real.dir, '--plan', 'r0', '--hash', real.hash, '--kind', 'auto-invocation', '--evidence', 'Start: automatic (--auto=0 from request.md)']), /approve takes no --evidence/, 'evidence given on the command line', 64);
  assert.equal(approve(real, { kind: 'auto-invocation' }).status, 0);
  assert.equal(startOf(real).data.evidence, 'Start: automatic (--auto from request.md)');
});

test('--until=25 in the request is no authority for --until=2, and --release-gates=010 none for =01', () => {
  const until = stage({ flags: ['--until=2'], request: lf('launch --until=25') });
  refused(until.made, /--until=2 is not in request\.md/, 'a longer number', 64);
  const release = stage({ flags: ['--release-gates=01'], request: lf('launch --release-gates=010'), gates: GATE });
  refused(release.made, /--release-gates=01 is not in request\.md/, 'a longer key', 64);
});

const FIRST = 'review the plan and run it\n';
const ADDED = 'also write the release notes';
const SPLIT = (text, from) => [text + ' (from: ' + from + ') (split: boundary)', '   split-reason: a separate unit of work'];
const STEPS = lf('# Steps', '1. survey the layout (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3));
const SESSION = { PI_SESSION_ID: 'session-a' };

function stoppedPrior() {
  const prior = ready({ request: FIRST });
  assert.equal(approve(prior, { env: SESSION }).status, 0);
  const record = path.join(prior.dir, 'halt.json');
  fs.writeFileSync(record, JSON.stringify({ kind: 'halt', evidence: 'the person stopped the run' }));
  assert.equal(cli(['record', '--run', prior.dir, '--input', record], SESSION).status, 0);
  assert.equal(JSON.parse(cli(['next', '--run', prior.dir], SESSION).out.trim().split('\n')[1]).action, 'stop');
  return prior;
}

function continuation(prior, request) {
  const dir = path.join(path.dirname(prior.dir), `next${++counter}`);
  fs.mkdirSync(dir, { recursive: true });
  const stepsFile = path.join(dir, 'steps.md');
  fs.writeFileSync(stepsFile, STEPS);
  fs.writeFileSync(path.join(dir, 'request.md'), request);
  const input = bound({
    plan: 'r1', approvalRef: 'ap2',
    source: { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(path.join(prior.dir, 'todolist.md')), heading_line: 1 } },
    items: ITEMS, turns: TURNS, continues: slashed(prior.dir),
  });
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const made = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(made.status, 0, made.err);
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), hash: hashOf(made) };
}

const askContinue = (next) => cli(['approve', '--run', next.dir, '--plan', 'r1', '--hash', next.hash, '--kind', 'continue-request']);

test('continue-request evidence is what the request appended, and nothing older', () => {
  const appended = continuation(stoppedPrior(), `${FIRST}\n${ADDED}\n`);
  assert.equal(askContinue(appended).status, 0);
  assert.equal(startOf(appended).data.evidence, ADDED);
});

test('a continuation request that does not extend the earlier one tells nothing about what was appended', () => {
  const rewritten = continuation(stoppedPrior(), `something else entirely\n${ADDED}\n`);
  refusedUntouched(rewritten, () => askContinue(rewritten), /appended/, 'a rewritten request', 64);
});

const SID = '0123456789ab';
const LINKED_AT = '2026-12-24T01:00:00+09:00';
const SESSION_A = { PI_SESSION_ID: 'session-a' };
const taskText = (link, ...steps) => lf('# Task', '', '## Next Steps', '', ...steps.map((text, index) => `${index + 1}. ${text}`), '', '<!-- @log:begin -->', ...(link ? [`- ${LINKED_AT} [s:${SID}]: linked`] : []), '<!-- @log:end -->');
const THREE = ['survey the layout', 'implement the fix', 'review the change'];

function workspace() {
  const ws = path.join(root, `w${++counter}`, 'ws');
  fs.mkdirSync(path.join(ws, '_projects', '_state'), { recursive: true });
  fs.mkdirSync(path.join(ws, 'tmp', 'runs'), { recursive: true });
  for (const project of ['proj', 'other']) {
    fs.mkdirSync(path.join(ws, '_projects', project), { recursive: true });
    fs.writeFileSync(path.join(ws, '_projects', project, 'index.md'), `# ${project}\n`);
    for (const folder of ['0_todo', '1_in_progress', '2_done']) fs.mkdirSync(path.join(ws, '_projects', project, 'tasks', folder), { recursive: true });
  }
  return { ws, runs: path.join(ws, 'tmp', 'runs') };
}

function taskIn(w, project, name, link) {
  const file = path.join(w.ws, '_projects', project, 'tasks', '1_in_progress', name);
  fs.writeFileSync(file, taskText(link, ...THREE));
  return file;
}

function planned(w, source, name) {
  const dir = path.join(w.runs, name);
  fs.mkdirSync(dir, { recursive: true });
  const input = bound({ plan: 'r0', approvalRef: 'ap1', source, items: ITEMS, turns: TURNS, ws: slashed(w.ws) });
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const made = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(made.status, 0, made.err);
  pause(3);
  return { dir, hash: hashOf(made) };
}

function stopped(w, source, name) {
  const run = planned(w, source, name);
  fs.writeFileSync(path.join(run.dir, 'approval.md'), 'user message: go');
  const done = cli(['approve', '--run', run.dir, '--plan', 'r0', '--hash', run.hash, '--kind', 'user-plan'], SESSION_A);
  assert.equal(done.status, 0, done.err);
  const record = path.join(run.dir, 'halt.json');
  fs.writeFileSync(record, JSON.stringify({ kind: 'halt', evidence: 'the person stopped the run' }));
  assert.equal(cli(['record', '--run', run.dir, '--input', record], SESSION_A).status, 0);
  assert.equal(JSON.parse(cli(['next', '--run', run.dir], SESSION_A).out.trim().split('\n')[1]).action, 'stop');
  fs.writeFileSync(path.join(run.dir, 'remaining.md'), '# Remaining\n');
  return run;
}

const taskSource = (file) => ({ kind: 'taskflow-next-steps', file: slashed(file) });

function parsed(out) {
  const [head] = out.split('\n');
  assert.match(head, /^OK resume /, out);
  const fields = {};
  for (const token of head.slice('OK resume '.length).split(' ')) {
    const at = token.indexOf('=');
    const value = token.slice(at + 1);
    fields[token.slice(0, at)] = value.startsWith('[') ? JSON.parse(value) : value;
  }
  return fields;
}

function strays(w, sibling) {
  const elsewhere = taskIn(w, 'other', 'o.md', false);
  stopped(w, taskSource(elsewhere), 'other-project');
  stopped(w, taskSource(sibling), 'sibling');
  const doc = path.join(w.ws, 'todolist.md');
  fs.writeFileSync(doc, DOC);
  stopped(w, { kind: 'document', file: slashed(doc), heading_line: 1 }, 'document');
}

function resumeNew(w, pick, flags = []) {
  const result = cli(['resume', '--ws', w.ws, '--project', 'proj', '--sid', SID, '--pick', pick, ...flags.flatMap((token) => ['--flag', token])], SESSION_A);
  assert.equal(result.status, 0, result.err);
  return parsed(result.out);
}

test('a new plan names no remaining work of another task, another project or a document, and says when the task was linked', () => {
  const w = workspace();
  const linked = taskIn(w, 'proj', 't.md', true);
  const sibling = taskIn(w, 'proj', 'u.md', false);
  strays(w, sibling);
  const found = resumeNew(w, 'new');
  assert.equal(found.action, 'new');
  assert.equal(found.task, slashed(linked));
  assert.deepEqual(found.context, []);
  assert.equal(found.linked_at, LINKED_AT);
});

test('a source-changed new plan names the remaining work of its own task\'s runs only', () => {
  const w = workspace();
  const linked = taskIn(w, 'proj', 't.md', true);
  const sibling = taskIn(w, 'proj', 'u.md', false);
  const own = stopped(w, taskSource(linked), 'own');
  strays(w, sibling);
  const later = planned(w, taskSource(linked), 'later');
  fs.writeFileSync(linked, taskText(true, ...THREE, 'write the notes'));
  const found = resumeNew(w, slashed(later.dir));
  assert.equal(found.action, 'new');
  assert.equal(found.reason, 'source-changed');
  assert.deepEqual(found.context, [slashed(path.join(own.dir, 'remaining.md'))]);
  assert.equal(found.linked_at, LINKED_AT);
});

test('a flags-differ new plan names no remaining work of other todolists', () => {
  const w = workspace();
  const linked = taskIn(w, 'proj', 't.md', true);
  const sibling = taskIn(w, 'proj', 'u.md', false);
  strays(w, sibling);
  const later = planned(w, taskSource(linked), 'later');
  const found = resumeNew(w, slashed(later.dir), ['--auto']);
  assert.equal(found.action, 'new');
  assert.equal(found.reason, 'flags-differ');
  assert.deepEqual(found.context, []);
  assert.equal(found.linked_at, LINKED_AT);
});
NODE
