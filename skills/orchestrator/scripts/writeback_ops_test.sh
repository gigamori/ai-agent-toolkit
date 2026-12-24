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
const { deliverablePath } = require(path.join(scriptsDir, 'turn_call.js'));
const { writebackOf } = require(path.join(scriptsDir, 'writeback_ops.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'writeback-ops-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const escaped = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

function cli(args) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '' } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const PI_SELECTION = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' };
const ROUTE = { state: 'available', constraints: null, grounds: 'the native route is listed' };
const AGENT = { name: 'general-purpose', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/general-purpose.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned general-purpose' };

function bound(input) {
  return {
    host: { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT },
    selections: { pro: PI_SELECTION },
    route: ROUTE,
    agents: [AGENT],
    ...input,
    turns: input.turns.map((turn) => (turn.mode === null ? turn : { ...turn, selection: 'pro', effort: 'pro' })),
  };
}

const DONE = lf('# Report', 'done', '', '## Verification', 'ran it');
const STOPPED = lf('# Report', '', '## Decision request', '**Question**: which survey?', '**Options**: A, B', '**Impact on remaining steps**: changes them', '**Work state**: stopped');
const SPLIT = (text, from) => [`${text} (from: ${from}) (split: capacity)`, '   split-reason: reads other files'];
const taskText = (...steps) => lf('# Task', '', '## Next Steps', '', ...steps.map((text, index) => `${index + 1}. ${text}`), '', '<!-- @log:begin -->', '<!-- @log:end -->');
const THREE_STEPS = ['survey the layout', 'implement the fix', 'review the change'];

function taskFileOf(...steps) {
  const file = path.join(root, `task${++counter}.md`);
  fs.writeFileSync(file, taskText(...(steps.length === 0 ? THREE_STEPS : steps)));
  return file;
}

const ledgerOf = (staged) => path.join(staged.dir, 'ledger.jsonl');
const sameDir = (staged, name) => path.join(path.dirname(staged.dir), `${name}${++counter}`);

function staged(task, shape = {}) {
  const dir = shape.at ?? path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const input = {
    plan: shape.plan ?? 'r0', approvalRef: 'ap1',
    source: { kind: 'taskflow-next-steps', file: slashed(task) },
    items: shape.items ?? [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: shape.turns ?? [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'] },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
  };
  if (shape.steps !== undefined) {
    const stepsFile = path.join(dir, 'steps.md');
    fs.writeFileSync(stepsFile, lf('# Steps', ...shape.steps));
    input.source = { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(task), heading_line: 3, taskflow: true } };
  }
  if (shape.groups !== undefined) input.groups = shape.groups;
  if (shape.gates !== undefined) input.gates = shape.gates;
  if (shape.continues !== undefined) input.continues = slashed(shape.continues.dir);
  return { dir, task, input };
}

function started(task, shape = {}) {
  const run = staged(task, shape);
  const inputFile = path.join(run.dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(bound(run.input)));
  const made = cli(['init', '--run', run.dir, '--input', inputFile]);
  assert.equal(made.status, 0, made.err);
  const hash = /hash=([0-9a-f]{64})/.exec(made.out)[1];
  fs.writeFileSync(path.join(run.dir, 'approval.md'), 'user message: go on');
  const approved = cli(['approve', '--run', run.dir, '--plan', run.input.plan, '--hash', hash, '--kind', 'user-plan']);
  assert.equal(approved.status, 0, approved.err);
  return run;
}

const handedActions = new Map();

function handedAction(out) {
  const lines = out.trimEnd().split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at === -1 ? undefined : JSON.parse(lines[at + 1]);
}

function unread(run, action) {
  let current = action;
  for (let skipped = 0; current !== undefined && current.action === 'read'; skipped += 1) {
    assert.ok(skipped < 4, `reads did not end: ${JSON.stringify(current)}`);
    const done = spawnSync(process.execPath, [path.join(scriptsDir, 'reader.js'), 'skip', '--run', run.dir, '--id', current.id, '--reason', 'the reader model is unavailable'], { encoding: 'utf8' });
    assert.equal(done.status, 0, `reader skip failed: ${done.stdout}${done.stderr}`);
    const result = cli(['next', '--run', run.dir]);
    assert.equal(result.status, 0, `next failed: ${result.err}`);
    current = JSON.parse(result.out.trim().split('\n')[1]);
  }
  return current;
}

function nextOf(run) {
  if (handedActions.has(run.dir)) {
    const action = handedActions.get(run.dir);
    handedActions.delete(run.dir);
    return unread(run, action);
  }
  const result = cli(['next', '--run', run.dir]);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return unread(run, JSON.parse(result.out.trim().split('\n')[1]));
}

function recorded(run, body) {
  const file = path.join(run.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  const result = cli(['record', '--run', run.dir, '--input', file]);
  const label = Array.isArray(body) ? body.map((row) => row.kind).join('+') : body.kind;
  assert.equal(result.status, 0, `record ${label} failed: ${result.err}`);
  const handed = handedAction(result.out);
  if (handed === undefined) handedActions.delete(run.dir);
  else handedActions.set(run.dir, handed);
  return result;
}

function answerCall(run, entry, status, body) {
  const file = deliverablePath(run.dir, { key: entry.turn, mode: entry.mode.replace(/^auto-/, '') });
  fs.writeFileSync(file, body);
  recorded(run, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}-${++counter}` });
  recorded(run, { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: ${status}; file: ${slashed(file)}`) });
}

function accept(run, entry) {
  answerCall(run, entry, 'ok', DONE);
  recorded(run, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' });
}

function acceptNext(run) {
  const action = nextOf(run);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  for (const entry of action.calls) accept(run, entry);
}

function acceptAll(run) {
  let action = nextOf(run);
  while (action.action === 'dispatch') {
    for (const entry of action.calls) accept(run, entry);
    action = nextOf(run);
  }
  assert.equal(action.action, 'done', JSON.stringify(action));
}

function ensureStopped(run) {
  recorded(run, { kind: 'halt', evidence: 'the person stopped the run' });
  assert.equal(nextOf(run).action, 'stop');
}

function blockCall(run, entry) {
  answerCall(run, entry, 'blocked', DONE);
}

function refuseLaunch(run) {
  const action = nextOf(run);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  for (const entry of action.calls) recorded(run, { kind: 'observation', attempt: entry.attempt, what: 'launch-refused', reason: 'permission', detail: 'denied by the permission layer' });
  assert.equal(nextOf(run).action, 'stop');
}

const callOf = (action, key) => action.calls.find((entry) => entry.turn === key);

const GATED = { groups: [['01', '02'], ['03']], gates: [{ target: '01', basis: 'survey the layout', holds: ['03'] }] };
const gatedTurns = () => [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: [] },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];

function gatedStop(task, answer) {
  const run = started(task, { ...GATED, turns: gatedTurns() });
  const action = nextOf(run);
  accept(run, callOf(action, '01'));
  blockCall(run, callOf(action, '02'));
  if (answer !== undefined) recorded(run, { kind: 'answer', gate: '01', answer, evidence: 'user message: looks right' });
  ensureStopped(run);
  return run;
}

function printed(run, task) {
  const result = cli(['next-steps', '--run', run.dir]);
  assert.equal(result.status, 0, result.err);
  const [head, ...body] = result.out.split('\n');
  assert.match(head, new RegExp(`^OK next-steps task=${escaped(slashed(task))} `));
  return { head, body: body.join('\n') };
}

function refused(result, pattern, label) {
  assert.equal(result.status, 1, `${label}: expected a refusal, got ${result.status}: ${result.out}${result.err}`);
  assert.match(result.err, pattern, label);
}

function applyBody(task, body) {
  const text = fs.readFileSync(task, 'utf8');
  const heading = '## Next Steps\n';
  const start = text.indexOf(heading) + heading.length;
  const end = text.indexOf('<!-- @log:begin -->');
  fs.writeFileSync(task, text.slice(0, start) + body + text.slice(end));
}

test('next-steps of a stopped run keeps the item whose gate nobody released, instead of refusing', () => {
  const task = taskFileOf();
  const run = gatedStop(task);
  const { head, body } = printed(run, task);
  assert.match(head, /kept=3 removed=0 settles=no$/);
  assert.equal(body, lf('', '1. survey the layout', '2. implement the fix', '3. review the change', ''));
});

test('next-steps of a stopped run counts the item done once its gate was released', () => {
  const task = taskFileOf();
  const run = gatedStop(task, 'approve');
  const { head, body } = printed(run, task);
  assert.match(head, /kept=2 removed=1 settles=no$/);
  assert.equal(body, lf('', '1. implement the fix', '2. review the change', ''));
});

test('next-steps keeps the item of a gate whose target never finished', () => {
  const task = taskFileOf();
  const run = started(task, { groups: [['01'], ['02'], ['03']], gates: [{ target: '02', basis: 'implement the fix', holds: ['03'] }] });
  acceptNext(run);
  const action = nextOf(run);
  blockCall(run, callOf(action, '02'));
  ensureStopped(run);
  assert.match(printed(run, task).head, /kept=2 removed=1 settles=no$/);
});

test('settle still stands for a run that stopped before any item was attempted, though a gate was not released', () => {
  const task = taskFileOf();
  const run = started(task, { ...GATED, turns: gatedTurns() });
  refuseLaunch(run);
  const { head, body } = printed(run, task);
  assert.match(head, /kept=3 removed=0 settles=yes$/);
  assert.equal(body, lf('', '1. survey the layout', '2. implement the fix', '3. review the change', ''));
  const result = cli(['settle', '--run', run.dir]);
  assert.equal(result.status, 0, result.err);
});

const CARRY_ONE = ['1. implement the fix again (from: 2)', ...SPLIT('2. review the change', 3)];
const CARRY_ITEMS = [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }];
const CARRY_TURNS = [{ key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];

function interrupted(run) {
  recorded(run, { kind: 'interrupt', evidence: 'user message: stop here' });
  assert.equal(nextOf(run).action, 'replan');
}

function firstOfChain(task) {
  const first = started(task, { ...GATED, turns: gatedTurns() });
  acceptNext(first);
  interrupted(first);
  return first;
}

function carrying(task, prior, carries) {
  return started(task, {
    at: sameDir(prior, 'next'), plan: 'r1', steps: CARRY_ONE, items: CARRY_ITEMS, turns: CARRY_TURNS,
    gates: [{ target: null, holds: ['02'], carries }], continues: prior,
  });
}

function stopFirstTurn(run) {
  const action = nextOf(run);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  blockCall(run, action.calls[0]);
  ensureStopped(run);
}

function haltedAtGate(run) {
  assert.equal(nextOf(run).action, 'gate-question');
  recorded(run, { kind: 'halt', evidence: 'the person stopped the run' });
  assert.equal(nextOf(run).action, 'stop');
}

test('a continuing run keeps the item behind a gate it carries while that gate waits, and counts it done once it is released', () => {
  const task = taskFileOf();
  const first = firstOfChain(task);
  const second = carrying(task, first, '01');
  haltedAtGate(second);
  assert.match(printed(second, task).head, /kept=3 removed=0 settles=no$/);
  recorded(second, { kind: 'answer', gate: 'carried:01', answer: 'approve', evidence: 'user message: looks right' });
  const { head, body } = printed(second, task);
  assert.match(head, /kept=2 removed=1 settles=no$/);
  assert.equal(body, lf('', '1. implement the fix', '2. review the change', ''));
});

test('a gate carried across two re-plans still holds the item of its original target', () => {
  const task = taskFileOf();
  const first = firstOfChain(task);
  const second = carrying(task, first, '01');
  assert.equal(nextOf(second).action, 'gate-question');
  interrupted(second);
  const third = carrying(task, second, 'carried:01');
  haltedAtGate(third);
  assert.match(printed(third, task).head, /kept=3 removed=0 settles=no$/);
  recorded(third, { kind: 'answer', gate: 'carried:carried:01', answer: 'approve', evidence: 'user message: looks right' });
  assert.match(printed(third, task).head, /kept=2 removed=1 settles=no$/);
});

test('a run that stopped and was continued counts what it finished and the gates it left, though no re-plan was recorded', () => {
  const task = taskFileOf();
  const first = firstOfChain(task);
  const second = carrying(task, first, '01');
  haltedAtGate(second);
  const rows = fs.readFileSync(ledgerOf(first), 'utf8').split('\n').filter((line) => line !== '' && !(JSON.parse(line).record === 'claim' && JSON.parse(line).kind === 'replan'));
  fs.writeFileSync(ledgerOf(first), `${rows.join('\n')}\n`);
  assert.match(printed(second, task).head, /kept=3 removed=0 settles=no$/);
  recorded(second, { kind: 'answer', gate: 'carried:01', answer: 'approve', evidence: 'user message: looks right' });
  assert.match(printed(second, task).head, /kept=2 removed=1 settles=no$/);
});

function readOnly(run, task, work) {
  const ledger = fs.readFileSync(ledgerOf(run), 'utf8');
  const text = fs.readFileSync(task, 'utf8');
  const found = work();
  assert.equal(fs.readFileSync(ledgerOf(run), 'utf8'), ledger, 'the ledger is untouched');
  assert.equal(fs.readFileSync(task, 'utf8'), text, 'the task file is untouched');
  return found;
}

test('writebackOf says applies for a finished run whose Next Steps are as planned, and writes nothing', () => {
  const task = taskFileOf();
  const run = started(task);
  acceptAll(run);
  const found = readOnly(run, task, () => writebackOf(run.dir));
  assert.deepEqual(found, { writeback: 'applies', step: 'next-steps', reason: null, unchanged: true, task: slashed(task), kept: 0, removed: 3, settles: true });
});

test('writebackOf says settle once the printed body replaced the section, then none once the run is settled', () => {
  const task = taskFileOf();
  const run = started(task);
  acceptAll(run);
  applyBody(task, printed(run, task).body);
  const found = readOnly(run, task, () => writebackOf(run.dir));
  assert.equal(found.writeback, 'settle');
  assert.equal(found.step, 'settle');
  assert.equal(found.unchanged, false);
  assert.equal(cli(['settle', '--run', run.dir]).status, 0);
  const after = writebackOf(run.dir);
  assert.equal(after.writeback, 'none');
  assert.match(after.reason, /settled/);
});

test('writebackOf says settle for a stopped run that finished nothing, because its Next Steps already equal what is left', () => {
  const task = taskFileOf();
  const run = started(task);
  refuseLaunch(run);
  const found = writebackOf(run.dir);
  assert.equal(found.writeback, 'settle');
  assert.equal(found.unchanged, true);
  assert.equal(found.removed, 0);
});

test('writebackOf says none and unchanged for a run that stopped after trying an item and finished none', () => {
  const task = taskFileOf();
  const run = started(task);
  stopFirstTurn(run);
  const found = writebackOf(run.dir);
  assert.equal(found.writeback, 'none');
  assert.equal(found.unchanged, true);
  assert.equal(found.settles, false);
  assert.equal(found.kept, 3);
});

test('writebackOf says none and not unchanged once the Next Steps were edited, or the printed body does not leave what the chain leaves', () => {
  const task = taskFileOf();
  const run = started(task);
  acceptNext(run);
  stopFirstTurn(run);
  const original = fs.readFileSync(task, 'utf8');
  fs.writeFileSync(task, taskText(...THREE_STEPS, 'write the notes'));
  const edited = writebackOf(run.dir);
  assert.equal(edited.writeback, 'none');
  assert.equal(edited.unchanged, false);
  assert.match(edited.reason, /changed since .* was planned from them/);
  fs.writeFileSync(task, original);
  assert.equal(writebackOf(run.dir).writeback, 'applies');
});

test('writebackOf says none with the reason for a run that is going or re-planned and for a ledger it cannot read, and never throws', () => {
  const task = taskFileOf();
  const going = started(task);
  assert.equal(nextOf(going).action, 'dispatch');
  const waiting = writebackOf(going.dir);
  assert.equal(waiting.writeback, 'none');
  assert.match(waiting.reason, /still going/);
  const replanned = started(task, { at: sameDir(going, 'replanned') });
  const action = nextOf(replanned);
  answerCall(replanned, action.calls[0], 'needs-decision', STOPPED);
  recorded(replanned, { kind: 'decision', attempt: action.calls[0].attempt, answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  assert.equal(nextOf(replanned).action, 'replan');
  assert.match(writebackOf(replanned.dir).reason, /the run re-planned/);
  assert.equal(writebackOf(path.join(root, 'no-such-run')).writeback, 'none');
  const bare = path.join(root, 'bare');
  fs.mkdirSync(bare);
  fs.writeFileSync(path.join(bare, 'ledger.jsonl'), 'not json\n');
  const broken = writebackOf(bare);
  assert.equal(broken.writeback, 'none');
  assert.equal(broken.unchanged, false);
});

test('writebackOf says none for a run whose task file moved, and not unchanged', () => {
  const task = taskFileOf();
  const run = started(task);
  acceptAll(run);
  fs.renameSync(task, `${task}.moved`);
  const found = writebackOf(run.dir);
  assert.equal(found.writeback, 'none');
  assert.equal(found.unchanged, false);
  assert.match(found.reason, /task file is no longer at/);
});

test('writebackOf keeps the refusal for a stopped run holding a decision that changes its steps, with the Next Steps still as planned', () => {
  const task = taskFileOf();
  const run = started(task, { groups: [['01', '02'], ['03']], turns: gatedTurns() });
  const action = nextOf(run);
  answerCall(run, callOf(action, '01'), 'needs-decision', STOPPED);
  recorded(run, { kind: 'decision', attempt: callOf(action, '01').attempt, answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  recorded(run, { kind: 'observation', attempt: callOf(action, '02').attempt, what: 'launch-refused', reason: 'permission', detail: 'denied by the permission layer' });
  assert.equal(nextOf(run).action, 'stop');
  const found = writebackOf(run.dir);
  assert.equal(found.writeback, 'none');
  assert.equal(found.unchanged, true);
  assert.match(found.reason, /the run holds an answer that changes its remaining steps, and no re-plan took it up/);
  refused(cli(['next-steps', '--run', run.dir]), /holds an answer that changes its remaining steps/, 'next-steps of the same run');
});

test('writebackOf says settle after the body was replaced, whether the printed body left some items or none', () => {
  const partialTask = taskFileOf();
  const partial = started(partialTask);
  acceptNext(partial);
  refuseLaunch(partial);
  assert.equal(writebackOf(partial.dir).writeback, 'applies');
  applyBody(partialTask, printed(partial, partialTask).body);
  const half = writebackOf(partial.dir);
  assert.equal(half.writeback, 'settle');
  assert.equal(half.kept, 2);
  const emptyTask = taskFileOf();
  const finished = started(emptyTask);
  acceptAll(finished);
  applyBody(emptyTask, printed(finished, emptyTask).body);
  const none = writebackOf(finished.dir);
  assert.equal(none.writeback, 'settle');
  assert.equal(none.kept, 0);
  fs.writeFileSync(emptyTask, taskText('discuss the options with the user'));
  assert.equal(writebackOf(finished.dir).writeback, 'none', 'a Next Steps that holds other items than the chain leaves is not the written-back body');
});

test('writebackOf says none for a run of a document, and not unchanged', () => {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'));
  const input = {
    plan: 'r0', approvalRef: 'ap1', source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
  };
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(bound(input)));
  const made = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(made.status, 0, made.err);
  const found = writebackOf(dir);
  assert.equal(found.writeback, 'none');
  assert.equal(found.unchanged, false);
  assert.equal(found.task, null);
  assert.match(found.reason, /not made from a taskflow task/);
});
NODE
