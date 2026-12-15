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
const { spawnSync, spawn } = require('node:child_process');

const scriptsDir = process.env.MO_SCRIPTS_DIR;
const state = require(path.join(scriptsDir, 'run_state.js'));
const { deliverablePath } = require(path.join(scriptsDir, 'turn_call.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'exec-ops-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));
fs.cpSync(path.join(scriptsDir, '..', 'modes'), path.join(root, 'modes'), { recursive: true });

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const cc = { harness: 'cc', agent: 'general-purpose', model: 'sonnet' };
const pi = { harness: 'pi', agent: 'general-purpose', expectedResolution: 'host-ref-x', timeout: 1800 };
const SELECTION = {
  pi: { source: 'skill', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, grounds: 'profile pro' },
  cc: { source: 'skill', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'sonnet', thinking: { state: 'undisclosed' }, grounds: 'profile pro' },
};

const ROUTE = { state: 'available', constraints: null, grounds: 'the native route is listed' };

function agentRecords(turns, host) {
  const wanted = new Map([[host.agent + '\u0000', { name: host.agent, scope: null }]]);
  for (const turn of turns) if (turn.mode !== null) wanted.set((turn.agent ?? host.agent) + '\u0000' + (turn.agentScope ?? ''), { name: turn.agent ?? host.agent, scope: turn.agentScope ?? null });
  return [...wanted.values()]
    .filter(({ name, scope }) => host.harness === 'cc' || name !== 'general-purpose' || scope !== null)
    .map(({ name, scope }) => (host.harness === 'cc'
      ? { name, scope: null, state: 'found', tools: null, disallowedTools: ['Agent'], grounds: 'the listing shows ' + name }
      : { name, scope, state: 'found', effective_scope: scope, project_trusted: scope === null ? null : true, source: 'user', file: 'agents/' + name + '.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned ' + name }));
}

function bound(input, host, extra = {}) {
  const selection = host.harness === 'pi' ? { ...SELECTION.pi, resolutionRef: host.expectedResolution } : { ...SELECTION.cc, model: host.model };
  return {
    ...input,
    host: { harness: host.harness, agent: host.agent, deadline: host.timeout ?? 1800 },
    selections: { pro: selection, ...extra },
    route: ROUTE,
    agents: input.agents ?? agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro' })),
  };
}

const ccConfig = path.join(root, 'cc-config');
const childEnv = (env = {}) => ({ ...process.env, CLAUDE_CODE_SESSION_ID: '', CLAUDE_CONFIG_DIR: ccConfig, ...env });

function cli(args, scripts = scriptsDir, env = {}) {
  const done = spawnSync(process.execPath, [path.join(scripts, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: childEnv(env) });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const DOC = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change');
const SERIAL = [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'] },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];

function stage({ turns = SERIAL, items, groups, gates, started = true, doc = DOC, kind = 'user-plan', auto, decider, ws, at, host = pi, selections } = {}) {
  const dir = at ?? path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const input = bound({
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: items ?? [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns,
  }, host, selections);
  if (groups !== undefined) input.groups = groups;
  if (gates !== undefined) input.gates = gates;
  if (auto !== undefined) input.auto = auto;
  if (decider !== undefined) input.decider = decider;
  if (ws !== undefined) input.ws = ws;
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  if (started) {
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', kind, '--evidence', 'user message: run r0']);
    assert.equal(approved.status, 0, approved.err);
  }
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), host, env: { CLAUDE_CODE_SESSION_ID: `sess-${counter}` } };
}

function parsed(result) {
  const lines = result.out.trim().split('\n');
  return lines.length > 1 ? JSON.parse(lines[1]) : null;
}

function next(staged) {
  const result = cli(['next', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return parsed(result);
}

function recordRaw(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  return cli(['record', '--run', staged.dir, '--input', file], scriptsDir, staged.env);
}

let doubling = false;

function record(staged, body) {
  const result = recordRaw(staged, body);
  assert.equal(result.status, 0, `record ${body.kind} failed: ${result.err}`);
  if (doubling) {
    const named = `${body.kind}${body.what === undefined ? '' : ` ${body.what}`}${body.phase === undefined ? '' : ` ${body.phase}`}`;
    const before = fs.readFileSync(staged.ledger, 'utf8');
    const again = recordRaw(staged, body);
    assert.equal(again.status, 0, `${named} recorded a second time failed: ${again.err}`);
    assert.match(again.out, /duplicate/, `${named} recorded a second time is not named a duplicate: ${again.out}`);
    assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before, `${named} recorded a second time changed the ledger`);
  }
  return result;
}

function twice(build) {
  doubling = true;
  try {
    return build();
  } finally {
    doubling = false;
  }
}

function refused(result, pattern, label) {
  assert.equal(result.status, 1, `${label}: expected a refusal, got ${result.status}: ${result.out}${result.err}`);
  assert.match(result.err, pattern, label);
}

function misused(result, pattern, label) {
  assert.equal(result.status, 64, `${label}: expected a usage error, got ${result.status}: ${result.out}${result.err}`);
  assert.match(result.err, pattern, label);
}

const rows = (staged) => state.readRecords(staged.ledger).map((entry) => entry.record);
const turnOf = (key, mode) => ({ key, mode, inputs: [] });

function deliverable(staged, key, mode, body = lf('# Report', 'done', '', '## Verification', 'ran the suite: 12 passed', '', '## Notes', 'none'), n = 1) {
  const file = deliverablePath(staged.dir, { key, mode }, n);
  fs.writeFileSync(file, body);
  return file;
}

const replyOf = (status, file, gist = 'did the work') => lf(gist, `status: ${status}; file: ${file}`);

function dispatchOne(staged) {
  const action = next(staged);
  assert.equal(action.action, 'dispatch', `expected a dispatch, got ${JSON.stringify(action)}`);
  return action;
}

const FAILURE = lf('# Change report', '', '## Failure report', '**Error**: the suite fails', '**Reproduction**: npm test', '**Error output**: 1 failed', '**Target file(s)**: src/a.js', '**Context**: node 24', '', '## Verification', 'ran npm test: 1 failed');
const DECISION = (workState = 'complete', impact = 'none') => lf('# Change report', '', '## Decision request', '**Question**: which store?', '**Options**: A (fast), B (safe)', `**Impact on remaining steps**: ${impact}`, `**Work state**: ${workState}`);

function sendAndReply(staged, action, { status = 'ok', host = staged.host, write = true, reply, call, body } = {}) {
  const sent = [];
  for (const entry of action.calls) {
    record(staged, { kind: 'sent', attempt: entry.attempt, call_id: call ?? (host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}`) });
    const mode = entry.mode;
    const own = Number(entry.attempt.split('#')[1]);
    const file = write ? deliverable(staged, entry.turn, mode.replace(/^auto-/, ''), body, own) : slashed(deliverablePath(staged.dir, { key: entry.turn, mode }, own));
    record(staged, { kind: 'response', attempt: entry.attempt, reply: reply ?? replyOf(status, slashed(file)) });
    sent.push(entry.attempt);
  }
  return sent;
}

function accept(staged, attempt, accepted = true, host = staged.host) {
  if (host.harness === 'cc') record(staged, { kind: 'observation', attempt, what: 'deny-scan', verdict: 'CLEAN' });
  record(staged, { kind: 'judgement', attempt, accept: accepted, reason: accepted ? 'meets the item' : 'does not meet the item' });
}

function runTurn(staged, host = staged.host) {
  const action = dispatchOne(staged);
  const attempts = sendAndReply(staged, action, { host });
  for (const attempt of attempts) accept(staged, attempt, true, host);
  return action;
}

test('next on a plan that was not started is refused and writes nothing', () => {
  const staged = stage({ started: false });
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const result = cli(['next', '--run', staged.dir]);
  refused(result, /not been started/, 'unstarted plan');
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
});

test('next reserves the first turn with one claim and returns the native arguments with a token', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  assert.equal(action.calls.length, 1);
  assert.equal(action.calls[0].attempt, '01#1');
  assert.equal(action.calls[0].turn, '01');
  assert.equal(action.calls[0].args.nested, false);
  assert.equal(action.calls[0].args.task.includes('Task: survey the layout'), true);
  assert.match(action.token, /^[0-9a-f]{32}$/);
  const claims = rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
  assert.equal(claims.length, 1);
  assert.deepEqual(claims[0].keys, ['01#1']);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8').includes(action.token), false, 'the ledger keeps only the token hash');
});

test('a second next while the reservation is unsent waits and appends nothing', () => {
  const staged = stage();
  dispatchOne(staged);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const action = next(staged);
  assert.equal(action.action, 'wait');
  assert.deepEqual(action.attempts.map((entry) => entry.attempt), ['01#1']);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
});

test('a sent attempt with no response keeps next waiting', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-1' });
  assert.equal(next(staged).action, 'wait');
  assert.equal(action.calls.length, 1);
});

test('an ok reply opens a judgement with a material the parent reads instead of the deliverable', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action);
  const judge = next(staged);
  assert.equal(judge.action, 'judge');
  assert.equal(judge.attempts.length, 1);
  const material = judge.attempts[0].material;
  assert.equal(material.item.text.startsWith('survey the layout'), true);
  assert.equal(material.reply.status, 'ok');
  assert.equal(material.deliverable.exists, true);
  assert.equal(material.deliverable.bytes > 0, true);
  assert.deepEqual(material.deliverable.headings, ['# Report', '## Verification', '## Notes']);
  assert.equal(material.verification.includes('12 passed'), true);
  assert.equal(material.verification.includes('## Notes'), false, 'the section stops at the next heading');
  assert.equal(material.self_reported.includes('verification'), true);
  assert.equal(material.observed.includes('deliverable'), true);
});

test('a deliverable with no verification section says so in the material', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-1' });
  const file = deliverable(staged, '01', 'survey', lf('# Report', 'only prose'));
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('ok', slashed(file)) });
  const material = next(staged).attempts[0].material;
  assert.equal(material.verification, null);
  assert.equal(action.calls.length, 1);
});

test('accepting the judgement completes the turn and releases the next one with its input path', () => {
  const staged = stage();
  runTurn(staged);
  const action = dispatchOne(staged);
  assert.equal(action.calls[0].attempt, '02#1');
  assert.equal(action.calls[0].args.task.includes(`Context to read: ${slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }))}`), true);
});

test('a run left after a failed execute and an ok diagnosis is waiting for the re-execution and counts the failed turn incomplete', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  const report = cli(['report', '--run', staged.dir]);
  assert.equal(report.status, 0, report.err);
  assert.match(report.out, /OK report state=waiting turns=3 complete=1 next=dispatch/);
  assert.equal(/\| 02 \| execute \| complete /.test(report.out), false, 'the failed turn is not complete');
});

test('a turn that ended ok or needs-human is never reserved again by next', () => {
  const accepted = stage();
  runTurn(accepted);
  assert.deepEqual(dispatchOne(accepted).calls.map((entry) => entry.attempt), ['02#1']);
  const held = stage();
  sendAndReply(held, dispatchOne(held), { status: 'needs-human', body: lf('# Report', 'Human request: choose the survey scope') });
  assert.equal(next(held).action, 'stop');
  assert.equal(next(held).action, 'stop');
  assert.equal(claimsOf(held).length, 1, 'asking again reserves nothing');
  refused(recordRaw(held, { kind: 'sent', attempt: '01#1', call_id: 'run-again' }), /already sent/, 'sending the ended attempt again');
});

test('a plan whose turns are all accepted ends', () => {
  const staged = stage();
  runTurn(staged);
  runTurn(staged);
  runTurn(staged);
  assert.equal(next(staged).action, 'done');
  const report = cli(['report', '--run', staged.dir]);
  assert.equal(report.status, 0, report.err);
  assert.match(report.out, /OK report state=ended turns=3 complete=3/);
});

test('rejecting an ok reply stops the run and reserves nothing more', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  accept(staged, attempt, false);
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'rejected');
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 1);
});

test('an ok reply with no deliverable is rejected by the code without asking the parent', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { write: false });
  const judgements = rows(staged).filter((row) => row.record === 'judgement');
  assert.equal(judgements.length, 1);
  assert.equal(judgements[0].accept, false);
  assert.equal(judgements[0].by, 'code');
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'rejected');
});

test('a status line that is not the last line is aborted, never read as a status', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const file = slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }));
  sendAndReply(staged, action, { reply: lf(`status: ok; file: ${file}`, 'and then some prose') });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'stop-unconfirmable');
});

test('a status outside the mode vocabulary is aborted', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const file = slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }));
  sendAndReply(staged, action, { reply: replyOf('success', file) });
  assert.equal(next(staged).causes[0].why, 'stop-unconfirmable');
});

test('failed from a mode that never offers it is needs-human', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { status: 'failed', body: FAILURE });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(stop.causes[0].reported, 'failed');
});

function failAt(staged, body = FAILURE) {
  runTurn(staged);
  const action = dispatchOne(staged);
  return sendAndReply(staged, action, { status: 'failed', body });
}

function runInserted(staged, expectedAttempt, { status = 'ok', body, judge = null } = {}) {
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), [expectedAttempt]);
  const [attempt] = sendAndReply(staged, action, { status, body });
  if (judge !== null) accept(staged, attempt, judge);
  return action;
}

const claimsOf = (staged) => rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');

test('a failed execute turn with a full failure report is followed by a recovery-debug turn carrying that report', () => {
  const staged = stage();
  failAt(staged);
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02a#1']);
  assert.equal(action.calls[0].mode, 'debug');
  assert.equal(action.calls[0].args.task.includes('mode: debug'), true);
  assert.equal(action.calls[0].args.task.includes(`Context to read: ${slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))}`), true);
  assert.equal(action.calls[0].args.task.includes(`Write your deliverable to: ${slashed(deliverablePath(staged.dir, { key: '02a', mode: 'debug' }))}`), true);
});

test('a failed report that lacks a required field is needs-human and starts no recovery', () => {
  const staged = stage();
  failAt(staged, lf('# Change report', '## Failure report', '**Error**: it broke'));
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(claimsOf(staged).length, 2);
});

test('a diagnosis that is ok is not judged and releases a re-execution fed by the diagnosis', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  refused(recordRaw(staged, { kind: 'judgement', attempt: '02a#1', accept: true, reason: 'x' }), /not awaiting a judgement/, 'judging a diagnosis');
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02b#1']);
  assert.equal(action.calls[0].mode, 'execute');
  assert.equal(action.calls[0].args.task.includes(`Context to read: ${slashed(deliverablePath(staged.dir, { key: '02a', mode: 'debug' }))}`), true);
});

test('a re-execution that is accepted completes the turn and the next turn reads its deliverable, not the failed one', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  runInserted(staged, '02b#1', { judge: true });
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['03#1']);
  const task = action.calls[0].args.task;
  assert.equal(task.includes(slashed(deliverablePath(staged.dir, { key: '02b', mode: 'execute' }))), true);
  assert.equal(task.includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))), false);
});

test('a rejected execute turn enters recovery with a reason file the diagnosis reads', () => {
  const staged = stage();
  runTurn(staged);
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  accept(staged, attempt, false);
  const insert = dispatchOne(staged);
  assert.deepEqual(insert.calls.map((entry) => entry.attempt), ['02a#1']);
  const reason = path.join(staged.dir, '02a-reason.md');
  assert.equal(fs.existsSync(reason), true);
  assert.equal(fs.readFileSync(reason, 'utf8').includes('does not meet the item'), true);
  assert.equal(insert.calls[0].args.task.includes(slashed(reason)), true);
});

test('the second failed cycle is the last: the third failure is blocked and no third diagnosis is reserved', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  runInserted(staged, '02b#1', { status: 'failed', body: FAILURE });
  runInserted(staged, '02c#1');
  runInserted(staged, '02d#1', { status: 'failed', body: FAILURE });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'blocked');
  assert.equal(stop.causes[0].why, 'recovery-cap');
  assert.equal(claimsOf(staged).length, 6);
});

test('a failed non-execute turn never enters recovery', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { status: 'failed', body: FAILURE });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(claimsOf(staged).length, 1);
});

test('two next calls racing to insert the same diagnosis give the arguments to one', () => {
  const staged = stage();
  failAt(staged);
  const { nextAction } = require(path.join(scriptsDir, 'exec_ops.js'));
  const result = nextAction(staged.dir, {
    beforeClaim: () => { assert.equal(state.claim(staged.ledger, { kind: 'attempt', keys: ['02a#1'], data: { at: Date.now(), harness: 'pi', inserts: [{ key: '02a', kind: 'recovery-debug', role: 'debug', origin: '02', mode: 'debug', parent: '02#1', inherits: null, inputs: [] }] }, withToken: true }).won, true); },
  });
  assert.notEqual(result.action, 'dispatch');
  assert.equal(result.token, undefined);
});

test('a Decision request names the question and waits for a person, offering no way to skip it', () => {
  const staged = stage();
  runTurn(staged);
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { status: 'needs-decision', body: DECISION() });
  const question = next(staged);
  assert.equal(question.action, 'decision-question');
  assert.equal(question.attempt, '02#1');
  assert.equal(question.request.includes('which store?'), true);
  assert.equal(question.work_state, 'complete');
  assert.equal(next(staged).action, 'decision-question');
  assert.equal(claimsOf(staged).length, 2);
});

test('a Decision request missing a field is needs-human', () => {
  const staged = stage();
  runTurn(staged);
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { status: 'needs-decision', body: lf('## Decision request', '**Question**: which store?', '**Options**: A, B') });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'needs-human');
});

function askDecision(staged, body = DECISION()) {
  runTurn(staged);
  const action = dispatchOne(staged);
  return sendAndReply(staged, action, { status: 'needs-decision', body })[0];
}

test('a listed option with the work complete and the plan unchanged adopts the asking turn for judgement', () => {
  const staged = stage();
  const attempt = askDecision(staged);
  const result = record(staged, { kind: 'decision', attempt, answer: 'use B, the safe one', option: 'listed', changes_plan: false });
  assert.match(result.out, /next=judge/);
  assert.equal(fs.existsSync(path.join(staged.dir, '02-decision-1.md')), true);
  assert.equal(fs.readFileSync(path.join(staged.dir, '02-decision-1.md'), 'utf8').includes('use B, the safe one'), true);
  const judge = next(staged);
  assert.equal(judge.action, 'judge');
  assert.equal(judge.attempts[0].material.decision.answer, 'use B, the safe one');
  accept(staged, attempt);
  const after = dispatchOne(staged);
  assert.equal(after.calls[0].attempt, '03#1');
  assert.equal(after.calls[0].args.task.includes(slashed(path.join(staged.dir, '02-decision-1.md'))), true, 'the next turn receives the decision evidence');
});

test('work that was only stopped is run again as a decision-rerun reading the answer, and consumes no recovery', () => {
  const staged = stage();
  const attempt = askDecision(staged, DECISION('stopped'));
  record(staged, { kind: 'decision', attempt, answer: 'use B', option: 'listed', changes_plan: false });
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02a#1']);
  assert.equal(action.calls[0].mode, 'execute');
  const task = action.calls[0].args.task;
  assert.equal(task.includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))), true);
  assert.equal(task.includes(slashed(path.join(staged.dir, '02-decision-1.md'))), true);
  sendAndReply(staged, action, { status: 'failed', body: FAILURE });
  const recovery = dispatchOne(staged);
  assert.deepEqual(recovery.calls.map((entry) => entry.attempt), ['02b#1']);
  assert.equal(recovery.calls[0].mode, 'debug');
});

test('an option the request did not list is run again even when the work was complete', () => {
  const staged = stage();
  const attempt = askDecision(staged);
  record(staged, { kind: 'decision', attempt, answer: 'use C instead', option: 'unlisted', changes_plan: false });
  assert.deepEqual(dispatchOne(staged).calls.map((entry) => entry.attempt), ['02a#1']);
});

function replanOf(staged) {
  const action = next(staged);
  assert.equal(action.action, 'replan', JSON.stringify(action));
  return action;
}

const openOf = (action) => Object.fromEntries(action.remaining.open.map((entry) => [entry.turn, entry]));
const replanClaims = (staged) => rows(staged).filter((row) => row.record === 'claim' && row.kind === 'replan');

test('an answer that changes the remaining steps of stopped work replans at once with that work remaining', () => {
  const staged = stage();
  const attempt = askDecision(staged, DECISION('stopped'));
  const result = record(staged, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  assert.match(result.out, /next=replan/);
  const action = replanOf(staged);
  assert.equal(action.cause.attempt, '02#1');
  assert.deepEqual(action.remaining.done.map((entry) => entry.turn), ['01']);
  assert.deepEqual(action.remaining.open.map((entry) => entry.turn), ['02', '03']);
  assert.equal(openOf(action)['02'].state, 'asked');
  assert.equal(openOf(action)['02'].work_state, 'stopped');
  assert.equal(openOf(action)['02'].answer, 'drop the review');
  assert.equal(openOf(action)['02'].evidence.includes(slashed(path.join(staged.dir, '02-decision-1.md'))), true);
  assert.equal(openOf(action)['03'].state, 'not-started');
  assert.equal(claimsOf(staged).length, 2);
});

test('complete work whose answer changes the remaining steps is judged first, and accepted work is not remaining', () => {
  const staged = stage();
  const attempt = askDecision(staged);
  const result = record(staged, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  assert.match(result.out, /next=judge/);
  const judge = next(staged);
  assert.equal(judge.action, 'judge');
  assert.deepEqual(judge.attempts.map((entry) => entry.attempt), ['02#1']);
  assert.equal(judge.attempts[0].material.decision.answer, 'drop the review');
  accept(staged, attempt);
  const action = replanOf(staged);
  assert.deepEqual(action.remaining.done.map((entry) => entry.turn), ['01', '02']);
  assert.deepEqual(action.remaining.open.map((entry) => entry.turn), ['03']);
  assert.equal(claimsOf(staged).length, 2);
});

test('complete work the parent does not accept stays remaining and enters no recovery', () => {
  const staged = stage();
  const attempt = askDecision(staged);
  record(staged, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  accept(staged, attempt, false);
  const action = replanOf(staged);
  assert.deepEqual(action.remaining.open.map((entry) => entry.turn), ['02', '03']);
  assert.equal(openOf(action)['02'].state, 'asked');
  assert.equal(openOf(action)['02'].evidence.includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))), true);
  assert.equal(claimsOf(staged).length, 2, 'no diagnosis is reserved');
});

test('a diagnosis whose answer changes the remaining steps is not judged and hands its diagnosis on', () => {
  const staged = stage();
  failAt(staged);
  const action = dispatchOne(staged);
  const [debug] = sendAndReply(staged, action, { status: 'needs-decision', body: DECISION() });
  record(staged, { kind: 'decision', attempt: debug, answer: 'redesign the store', option: 'listed', changes_plan: true });
  const replan = replanOf(staged);
  assert.equal(openOf(replan)['02'].state, 'in-recovery');
  assert.equal(openOf(replan)['02'].evidence.includes(slashed(deliverablePath(staged.dir, { key: '02a', mode: 'debug' }))), true);
  assert.equal(rows(staged).some((row) => row.record === 'judgement' && row.attempt === debug), false);
});

test('next records the replan once, names this run as the one to continue and writes the remaining work', () => {
  const staged = stage();
  const attempt = askDecision(staged, DECISION('stopped'));
  record(staged, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  const first = replanOf(staged);
  const second = replanOf(staged);
  assert.equal(replanClaims(staged).length, 1);
  assert.deepEqual(second, first);
  assert.equal(first.continues, slashed(staged.dir));
  assert.equal(fs.existsSync(first.remaining_file), true);
  const text = fs.readFileSync(first.remaining_file, 'utf8');
  assert.equal(text.includes('drop the review'), true);
  assert.match(cli(['report', '--run', staged.dir]).out, /state=replan/);
});

test('in a parallel group the sibling is collected and judged before the replan, whichever answers first', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  for (const askerFirst of [true, false]) {
    const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
    dispatchOne(staged);
    record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
    record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
    const ask = () => {
      const file = deliverable(staged, '01', 'survey', DECISION('stopped'));
      record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('needs-decision', slashed(file)) });
      record(staged, { kind: 'decision', attempt: '01#1', answer: 'survey c instead', option: 'unlisted', changes_plan: true });
    };
    const finish = () => {
      const file = deliverable(staged, '02', 'survey');
      record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('ok', slashed(file)) });
    };
    if (askerFirst) {
      ask();
      assert.equal(next(staged).action, 'wait', 'the running sibling is collected first');
      finish();
    } else {
      finish();
      ask();
    }
    assert.equal(next(staged).action, 'judge');
    accept(staged, '02#1');
    const action = replanOf(staged);
    assert.deepEqual(action.remaining.done.map((entry) => entry.turn), ['02'], `asker first: ${askerFirst}`);
    assert.deepEqual(action.remaining.open.map((entry) => entry.turn), ['01', '03'], `asker first: ${askerFirst}`);
    assert.equal(claimsOf(staged).length, 1);
  }
});

test('a sibling that failed beside the asker is handed on as started work with its failure report, not recovered first', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'execute'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. fix b', '3. review both') });
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
  const asked = deliverable(staged, '01', 'survey', DECISION('stopped'));
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('needs-decision', slashed(asked)) });
  record(staged, { kind: 'decision', attempt: '01#1', answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  const failed = deliverable(staged, '02', 'execute', FAILURE);
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('failed', slashed(failed)) });
  const action = replanOf(staged);
  assert.equal(openOf(action)['02'].state, 'incomplete');
  assert.deepEqual(openOf(action)['02'].evidence, [slashed(failed)]);
  assert.equal(claimsOf(staged).length, 1, 'no diagnosis is reserved in a run that re-plans');
});

test('a stop outranks a replan and nothing is recorded as a replan', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
  const asked = deliverable(staged, '01', 'survey', DECISION('stopped'));
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('needs-decision', slashed(asked)) });
  record(staged, { kind: 'decision', attempt: '01#1', answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  const failed = deliverable(staged, '02', 'survey');
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('failed', slashed(failed)) });
  assert.equal(next(staged).action, 'stop');
  assert.equal(replanClaims(staged).length, 0);
});

test('a gate answer after the replan is refused: the remaining work already belongs to the next plan', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], gates: [{ target: '02', holds: ['03'] }], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
  const asked = deliverable(staged, '01', 'survey', DECISION('stopped'));
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('needs-decision', slashed(asked)) });
  record(staged, { kind: 'decision', attempt: '01#1', answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  const done = deliverable(staged, '02', 'survey');
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('ok', slashed(done)) });
  accept(staged, '02#1');
  const action = replanOf(staged);
  assert.deepEqual(action.remaining.gates.map((entry) => [entry.target, entry.state]), [['02', 'question']]);
  refused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' }), /re-planned/, 'an answer after the replan');
  assert.deepEqual(replanOf(staged), action);
});

test('the replan says whether the next plan may start unapproved: none without --auto, granted under it', () => {
  for (const [auto, limit, granted] of [[undefined, 0, false], [0, 0, false], [2, 2, true]]) {
    const staged = stage({ auto });
    const attempt = askDecision(staged, DECISION('stopped'));
    record(staged, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
    assert.deepEqual(replanOf(staged).auto, { limit, used: 0, granted }, `auto ${auto}`);
  }
});

test('a diagnosis that asks a decision is run again as a diagnosis and then re-executes as the implementer', () => {
  const staged = stage({ turns: [SERIAL[0], { ...SERIAL[1], agent: 'builder' }, SERIAL[2]] });
  failAt(staged);
  const action = dispatchOne(staged);
  const [debug] = sendAndReply(staged, action, { status: 'needs-decision', body: DECISION('stopped') });
  record(staged, { kind: 'decision', attempt: debug, answer: 'take the narrow fix', option: 'listed', changes_plan: false });
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02b#1']);
  assert.equal(rerun.calls[0].mode, 'debug');
  assert.equal(rerun.calls[0].args.agent, pi.agent, 'a re-run of the diagnosis runs as the agent the diagnosis ran as');
  sendAndReply(staged, rerun);
  const reexecute = dispatchOne(staged);
  assert.deepEqual(reexecute.calls.map((entry) => entry.attempt), ['02c#1']);
  assert.equal(reexecute.calls[0].args.agent, 'builder');
});

test('a decision is only taken for an attempt that asked one, once', () => {
  const staged = stage();
  const asked = askDecision(staged);
  refused(recordRaw(staged, { kind: 'decision', attempt: '01#1', answer: 'x', option: 'listed', changes_plan: false }), /did not ask a decision/, 'a turn that asked nothing');
  record(staged, { kind: 'decision', attempt: asked, answer: 'x', option: 'listed', changes_plan: false });
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'y', option: 'listed', changes_plan: false }), /already answered/, 'a second answer');
  misused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'y', option: 'maybe', changes_plan: false }), /option/, 'an option value out of range');
});

const ADJUDICATION = (work = 'complete', option = 'listed', plan = 'unchanged') => `adjudication: work-state=${work}; option=${option}; plan=${plan}`;
const decisionTurnFile = (staged, key) => slashed(deliverablePath(staged.dir, { key, mode: 'review-dev' }));

function adjudicate(staged, action, { line = ADJUDICATION(), status = 'ok', reply, host = staged.host, body = lf('# Decision', 'Decision: B', 'Reason: the safer store') } = {}) {
  const [entry] = action.calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
  const file = slashed(deliverable(staged, entry.turn, 'review-dev', body));
  record(staged, { kind: 'response', attempt: entry.attempt, reply: reply ?? lf('picked B', line, `status: ${status}; file: ${file}`) });
  return entry.attempt;
}

function askUnderLlm(staged, body = DECISION()) {
  const asked = askDecision(staged, body);
  const action = dispatchOne(staged);
  return { asked, action };
}

test('under --decider=llm a Decision request is answered by an inserted review-dev turn that reads the remaining steps', () => {
  const staged = stage({ decider: 'llm' });
  const { asked, action } = askUnderLlm(staged);
  assert.equal(asked, '02#1');
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02a#1']);
  assert.equal(action.calls[0].mode, 'review-dev');
  assert.equal(action.calls[0].kind, 'decision-turn');
  assert.equal(action.calls[0].args.agent, 'general-purpose');
  const remaining = path.join(staged.dir, '02a-remaining.md');
  assert.equal(fs.existsSync(remaining), true, 'the remaining steps are written by the code');
  const text = fs.readFileSync(remaining, 'utf8');
  assert.match(text, /turn 02 \(item 2/);
  assert.match(text, /turn 03 \(item 3/);
  assert.doesNotMatch(text.split('## Open')[1], /turn 01 /, 'done work is not among the open steps');
  const sent = JSON.stringify(action.calls[0].args);
  assert.equal(sent.includes(slashed(remaining)), true, 'the decision turn is told where the remaining steps are');
  assert.equal(sent.includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))), true, 'it reads the asking deliverable');
  assert.equal(sent.includes('adjudication: work-state='), true);
});

test('an adjudication that keeps the plan on finished work sends the asking turn to the parent judgement with the decision turn as evidence', () => {
  const staged = stage({ decider: 'llm' });
  const { action } = askUnderLlm(staged);
  adjudicate(staged, action);
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.deepEqual(judge.attempts.map((entry) => entry.attempt), ['02#1'], 'the decision turn itself is not judged');
  assert.equal(judge.attempts[0].material.decision.path, decisionTurnFile(staged, '02a'));
  assert.equal(judge.attempts[0].material.decision.by, 'llm');
  accept(staged, '02#1');
  const after = dispatchOne(staged);
  assert.deepEqual(after.calls.map((entry) => entry.attempt), ['03#1']);
  assert.equal(after.calls[0].args.task.includes(decisionTurnFile(staged, '02a')), true, 'the next turn receives the decision evidence');
  assert.equal(rows(staged).some((row) => row.record === 'judgement' && row.attempt === '02a#1'), false);
});

test('an adjudication on stopped work, or on an option the request did not list, re-runs the asking turn', () => {
  for (const line of [ADJUDICATION('stopped'), ADJUDICATION('complete', 'unlisted')]) {
    const staged = stage({ decider: 'llm' });
    const { action } = askUnderLlm(staged, DECISION('stopped'));
    adjudicate(staged, action, { line });
    const rerun = dispatchOne(staged);
    assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02b#1'], line);
    assert.equal(rerun.calls[0].kind, 'decision-rerun');
    assert.equal(rerun.calls[0].mode, 'execute');
    assert.equal(rerun.calls[0].args.task.includes(decisionTurnFile(staged, '02a')), true, 'the rerun reads the adjudication');
    const inserted = claimsOf(staged).flatMap((row) => row.data.inserts ?? []).find((entry) => entry.key === '02b');
    assert.equal(inserted.parent, '02a#1', 'the rerun is permitted by the decision turn');
    assert.equal(inserted.inherits, '02');
    sendAndReply(staged, rerun);
    const judge = next(staged);
    assert.deepEqual(judge.attempts.map((entry) => entry.attempt), ['02b#1']);
  }
});

test('an adjudication that changes the remaining steps re-plans with the asking turn as its cause', () => {
  const staged = stage({ decider: 'llm' });
  const { action } = askUnderLlm(staged, DECISION('stopped'));
  adjudicate(staged, action, { line: ADJUDICATION('stopped', 'listed', 'changed') });
  const replan = next(staged);
  assert.equal(replan.action, 'replan', JSON.stringify(replan));
  assert.equal(replan.cause.attempt, '02#1');
  const open = Object.fromEntries(replan.remaining.open.map((entry) => [entry.turn, entry]));
  assert.equal(open['02'].state, 'asked');
  assert.equal(open['02'].evidence.includes(decisionTurnFile(staged, '02a')), true);
});

test('a decision turn whose ok carries no well-formed adjudication line right above its status line stops needs-human', () => {
  const file = (staged) => decisionTurnFile(staged, '02a');
  const replies = [
    (staged) => lf('picked B', `status: ok; file: ${file(staged)}`),
    (staged) => lf('picked B', ADJUDICATION(), '', `status: ok; file: ${file(staged)}`),
    (staged) => lf(ADJUDICATION(), 'picked B', `status: ok; file: ${file(staged)}`),
    (staged) => lf('picked B', 'adjudication: work-state=complete; option=listed; plan=maybe', `status: ok; file: ${file(staged)}`),
  ];
  for (const [index, make] of replies.entries()) {
    const staged = stage({ decider: 'llm' });
    const { action } = askUnderLlm(staged);
    adjudicate(staged, action, { reply: make(staged) });
    const stop = next(staged);
    assert.equal(stop.action, 'stop', `reply ${index}: ${JSON.stringify(stop)}`);
    assert.equal(stop.causes[0].attempt, '02a#1');
    assert.equal(stop.causes[0].effective, 'needs-human');
    assert.equal(stop.causes[0].why, 'no-adjudication', `reply ${index}`);
  }
});

test('a decision turn that asks a decision or fails is needs-human, and one that is blocked stays blocked', () => {
  for (const [status, effective] of [['needs-decision', 'needs-human'], ['failed', 'needs-human'], ['blocked', 'blocked'], ['needs-human', 'needs-human']]) {
    const staged = stage({ decider: 'llm' });
    const { action } = askUnderLlm(staged);
    adjudicate(staged, action, { status, body: status === 'needs-decision' ? DECISION() : FAILURE });
    const stop = next(staged);
    assert.equal(stop.action, 'stop', `${status}: ${JSON.stringify(stop)}`);
    assert.equal(stop.causes[0].attempt, '02a#1', status);
    assert.equal(stop.causes[0].effective, effective, status);
  }
});

test('two decision turns per originating turn: the third fork stops needs-human', () => {
  const staged = stage({ decider: 'llm' });
  const { action } = askUnderLlm(staged, DECISION('stopped'));
  adjudicate(staged, action, { line: ADJUDICATION('stopped') });
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02b#1']);
  sendAndReply(staged, rerun, { status: 'needs-decision', body: DECISION('stopped') });
  const second = dispatchOne(staged);
  assert.deepEqual(second.calls.map((entry) => entry.attempt), ['02c#1']);
  assert.equal(second.calls[0].kind, 'decision-turn');
  adjudicate(staged, second, { line: ADJUDICATION('stopped') });
  const again = dispatchOne(staged);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['02d#1']);
  sendAndReply(staged, again, { status: 'needs-decision', body: DECISION('stopped') });
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.equal(stop.causes[0].why, 'decision-cap');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(stop.causes[0].attempt, '02d#1');
});

test('the decision cap and the recovery cap are counted apart', () => {
  const staged = stage({ decider: 'llm' });
  failAt(staged);
  const debug = dispatchOne(staged);
  assert.deepEqual(debug.calls.map((entry) => entry.attempt), ['02a#1']);
  sendAndReply(staged, debug, { status: 'needs-decision', body: DECISION('stopped') });
  const decision = dispatchOne(staged);
  assert.deepEqual(decision.calls.map((entry) => entry.attempt), ['02b#1']);
  assert.equal(decision.calls[0].kind, 'decision-turn');
  adjudicate(staged, decision, { line: ADJUDICATION('stopped') });
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02c#1']);
  assert.equal(rerun.calls[0].mode, 'debug', 'a diagnosis that asked is run again as a diagnosis');
  sendAndReply(staged, rerun);
  const reexecute = dispatchOne(staged);
  assert.deepEqual(reexecute.calls.map((entry) => entry.attempt), ['02d#1']);
  assert.equal(reexecute.calls[0].kind, 'recovery-reexecute');
});

test('under --decider=llm the parent does not answer a Decision request itself', () => {
  const staged = stage({ decider: 'llm' });
  const asked = askDecision(staged);
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'use B', option: 'listed', changes_plan: false }), /decider=llm/, 'before the decision turn');
  const action = dispatchOne(staged);
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'use B', option: 'listed', changes_plan: false }), /decider=llm/, 'while the decision turn runs');
  adjudicate(staged, action);
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'use B', option: 'listed', changes_plan: false }), /decider=llm|already answered/, 'after it adjudicated');
});

test('a decision turn runs as the default agent, and the rerun it permits as the agent the plan named', () => {
  const turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'], agent: 'builder' }, { key: '03', mode: 'review-dev', inputs: ['02'] }];
  const staged = stage({ decider: 'llm', turns });
  const host = pi;
  runTurn(staged, host);
  const ask = dispatchOne(staged, host);
  assert.equal(ask.calls[0].args.agent, 'builder');
  sendAndReply(staged, ask, { status: 'needs-decision', body: DECISION('stopped') });
  const action = dispatchOne(staged, host);
  assert.equal(action.calls[0].kind, 'decision-turn');
  assert.equal(action.calls[0].args.agent, 'general-purpose');
  adjudicate(staged, action, { line: ADJUDICATION('stopped') });
  const rerun = dispatchOne(staged, host);
  assert.equal(rerun.calls[0].kind, 'decision-rerun');
  assert.equal(rerun.calls[0].args.agent, 'builder');
});

test('a human gate still asks a person under --decider=llm', () => {
  const staged = stage({ decider: 'llm', gates: [{ target: '01', holds: ['02'] }] });
  runTurn(staged);
  const question = next(staged);
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
});

test('on Claude Code a decision turn is deny-scanned before its adjudication is taken', () => {
  for (const [verdict, expected] of [['CLEAN', 'judge'], ['DENIED', 'stop']]) {
    const staged = stage({ host: cc, decider: 'llm' });
    runTurn(staged, cc);
    const ask = dispatchOne(staged, cc);
    const [asked] = sendAndReply(staged, ask, { status: 'needs-decision', body: DECISION(), host: cc });
    record(staged, { kind: 'observation', attempt: asked, what: 'deny-scan', verdict: 'CLEAN' });
    const action = dispatchOne(staged, cc);
    const attempt = adjudicate(staged, action, { host: cc });
    refused(recordRaw(staged, { kind: 'judgement', attempt: asked, accept: true, reason: 'meets the item' }), /not awaiting a judgement/, 'judging the asking turn before the decision turn is scanned');
    const scan = next(staged, cc);
    assert.equal(scan.action, 'deny-scan', JSON.stringify(scan));
    assert.deepEqual(scan.attempts.map((entry) => entry.attempt), [attempt]);
    record(staged, { kind: 'observation', attempt, what: 'deny-scan', verdict });
    const after = next(staged, cc);
    assert.equal(after.action, expected, verdict);
    if (expected === 'stop') assert.equal(after.causes[0].effective, 'blocked');
  }
});

function piSession(staged, text, stopReason = 'stop', tools = [], usage = null) {
  const file = path.join(path.dirname(staged.dir), `session-${++counter}.jsonl`);
  const entries = [
    { type: 'session', id: 's0', parentId: null },
    { type: 'message', id: 'm1', parentId: 's0', message: { role: 'user', content: [{ type: 'text', text: 'the task' }] } },
  ];
  let parent = 'm1';
  tools.forEach((tool, index) => {
    const call = { type: 'message', id: `c${index}`, parentId: parent, message: { role: 'assistant', content: [{ type: 'toolCall', id: `t${index}`, name: tool.name ?? 'bash', arguments: { command: tool.command } }], stopReason: 'toolUse', ...(tool.usage === undefined ? {} : { usage: tool.usage }) } };
    entries.push(call);
    parent = call.id;
    if (tool.result !== undefined) {
      const result = { type: 'message', id: `r${index}`, parentId: parent, message: { role: 'toolResult', toolCallId: `t${index}`, toolName: tool.name ?? 'bash', isError: tool.result.error, content: [{ type: 'text', text: tool.result.text }] } };
      entries.push(result);
      parent = result.id;
    }
  });
  entries.push({ type: 'message', id: 'm2', parentId: parent, message: { role: 'assistant', content: [{ type: 'text', text }], stopReason, ...(usage === null ? {} : { usage }) } });
  fs.writeFileSync(file, entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
  return slashed(file);
}

function ccTranscript(staged, description, text, tools = []) {
  const agents = path.join(ccConfig, 'projects', 'proj', staged.env.CLAUDE_CODE_SESSION_ID, 'subagents');
  fs.mkdirSync(agents, { recursive: true });
  const id = `a${++counter}`;
  fs.writeFileSync(path.join(agents, `agent-${id}.meta.json`), JSON.stringify({ description }));
  const entries = [];
  tools.forEach((tool, index) => {
    entries.push({ type: 'assistant', message: { id: `c${index}`, role: 'assistant', content: [{ type: 'tool_use', id: `t${index}`, name: tool.name ?? 'Bash', input: { command: tool.command } }], stop_reason: 'tool_use' } });
    if (tool.result !== undefined) entries.push({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: `t${index}`, is_error: tool.result.error, content: tool.result.text } ] } });
  });
  entries.push({ type: 'assistant', message: { id: 'm1', role: 'assistant', content: [{ type: 'text', text }], stop_reason: 'end_turn' } });
  fs.writeFileSync(path.join(agents, `agent-${id}.jsonl`), entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
}

const recordChecks = (staged, attempt) => rows(staged).filter((row) => row.record === 'observation' && row.what === 'record-reply' && row.attempt === attempt);

function sendOne(staged, action, { host = staged.host, status = 'ok', body } = {}) {
  const [entry] = action.calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
  const file = slashed(deliverable(staged, entry.turn, entry.mode.replace(/^auto-/, ''), body));
  return { entry, reply: replyOf(status, file) };
}

function inOrder(staged, order, entry, reply, sessionPath) {
  const observe = () => record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: sessionPath });
  const respond = () => record(staged, { kind: 'response', attempt: entry.attempt, reply });
  if (order === 'path-first') { observe(); respond(); } else { respond(); observe(); }
}

test('on Pi the child session path lets the code check the reply against the record, in either order', () => {
  for (const order of ['path-first', 'reply-first']) {
    const staged = stage();
    const { entry, reply } = sendOne(staged, dispatchOne(staged));
    inOrder(staged, order, entry, reply, piSession(staged, reply));
    const checks = recordChecks(staged, entry.attempt);
    assert.equal(checks.length, 1, order);
    assert.equal(checks[0].verdict, 'match', order);
    const judge = next(staged);
    assert.equal(judge.action, 'judge', order);
    assert.equal(judge.attempts[0].material.reply.record, 'match');
    assert.equal(judge.attempts[0].material.observed.includes('child-record'), true);
  }
});

test('a reply that differs from the record holds the attempt needs-human, and line ends and trailing blanks are no difference', () => {
  for (const order of ['path-first', 'reply-first']) {
    const staged = stage();
    const { entry, reply } = sendOne(staged, dispatchOne(staged));
    inOrder(staged, order, entry, reply, piSession(staged, reply.replace('did the work', 'did half the work')));
    assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'mismatch', order);
    const stop = next(staged);
    assert.equal(stop.action, 'stop', `${order}: ${JSON.stringify(stop)}`);
    assert.equal(stop.causes[0].why, 'record-mismatch');
    assert.equal(stop.causes[0].effective, 'needs-human');
    assert.equal(stop.causes[0].attempt, entry.attempt);
    refused(recordRaw(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'fine' }), /not awaiting a judgement/, `${order}: judging a held attempt`);
  }
  const staged = stage();
  const { entry, reply } = sendOne(staged, dispatchOne(staged));
  inOrder(staged, 'path-first', entry, reply, piSession(staged, `${reply.replace(/\n/g, '\r\n')}  \n\n`));
  assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'match');
});

test('an attempt with no record keeps its reply', () => {
  const memory = stage();
  const first = sendOne(memory, dispatchOne(memory));
  inOrder(memory, 'path-first', first.entry, first.reply, 'none');
  assert.equal(recordChecks(memory, first.entry.attempt)[0].verdict, 'none');
  assert.match(recordChecks(memory, first.entry.attempt)[0].detail, /in memory/);
  const empty = stage();
  const blank = sendOne(empty, dispatchOne(empty));
  inOrder(empty, 'path-first', blank.entry, blank.reply, piSession(empty, '  '));
  assert.equal(recordChecks(empty, blank.entry.attempt)[0].verdict, 'none', 'a record whose last text is blank holds no reply');
  const judged = next(memory);
  assert.equal(judged.action, 'judge');
  assert.equal(judged.attempts[0].material.reply.record, 'none');
  assert.equal(judged.attempts[0].material.observed.includes('child-record'), false);
  const unknown = stage();
  const second = sendOne(unknown, dispatchOne(unknown));
  record(unknown, { kind: 'response', attempt: second.entry.attempt, reply: second.reply });
  assert.equal(recordChecks(unknown, second.entry.attempt).length, 0, 'no path recorded, no check');
  const plain = next(unknown);
  assert.equal(plain.action, 'judge');
  assert.equal(plain.attempts[0].material.reply.record, null);
  const claude = stage({ host: cc });
  const third = sendOne(claude, dispatchOne(claude, cc), { host: cc });
  record(claude, { kind: 'response', attempt: third.entry.attempt, reply: third.reply });
  assert.equal(recordChecks(claude, third.entry.attempt)[0].verdict, 'none');
});

test('on Claude Code the code finds the record by the attempt description', () => {
  for (const [text, expected] of [[null, 'match'], ['another reply\nstatus: ok; file: -', 'mismatch']]) {
    const staged = stage({ host: cc });
    const { entry, reply } = sendOne(staged, dispatchOne(staged, cc), { host: cc });
    ccTranscript(staged, entry.args.description, text ?? reply);
    record(staged, { kind: 'response', attempt: entry.attempt, reply });
    assert.equal(recordChecks(staged, entry.attempt)[0].verdict, expected);
    record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
    const after = next(staged, cc);
    assert.equal(after.action, expected === 'match' ? 'judge' : 'stop', JSON.stringify(after));
  }
});

test('two runs in one Claude Code session give the same turn different descriptions, so each reply is checked against its own record', () => {
  const first = stage({ host: cc, at: path.join(root, `case${++counter}`, '2026-12-15_one') });
  const second = stage({ host: cc, at: path.join(root, `case${++counter}`, '2026-12-15_two') });
  second.env = first.env;
  const one = dispatchOne(first, cc);
  const two = dispatchOne(second, cc);
  assert.notEqual(one.calls[0].args.description, two.calls[0].args.description);
  const a = sendOne(first, one, { host: cc });
  ccTranscript(first, a.entry.args.description, a.reply);
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 50);
  const b = sendOne(second, two, { host: cc });
  ccTranscript(second, b.entry.args.description, 'another reply\nstatus: ok; file: -');
  record(first, { kind: 'response', attempt: a.entry.attempt, reply: a.reply });
  assert.equal(recordChecks(first, a.entry.attempt)[0].verdict, 'match');
});

test('a child session path is taken for a sent Pi attempt only, once', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const attempt = action.calls[0].attempt;
  const first = piSession(staged, 'x');
  refused(recordRaw(staged, { kind: 'observation', attempt, what: 'child-session', path: first }), /never recorded as sent/, 'before the send');
  record(staged, { kind: 'sent', attempt, call_id: 'run-1' });
  misused(recordRaw(staged, { kind: 'observation', attempt, what: 'child-session', path: 'sessions/a.jsonl' }), /absolute/, 'a relative path');
  misused(recordRaw(staged, { kind: 'observation', attempt, what: 'child-session' }), /path/, 'no path');
  misused(recordRaw(staged, { kind: 'observation', attempt, what: 'steer-accepted', path: first }), /path/, 'a path on another observation');
  record(staged, { kind: 'observation', attempt, what: 'child-session', path: first });
  assert.match(record(staged, { kind: 'observation', attempt, what: 'child-session', path: first }).out, /duplicate/);
  assert.match(record(staged, { kind: 'observation', attempt, what: 'child-session', path: piSession(staged, 'y') }).out, /conflict/);
  record(staged, { kind: 'response', attempt, reply: replyOf('ok', slashed(deliverable(staged, '01', 'survey'))) });
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.equal(stop.causes[0].why, 'conflicting-results');
  const claude = stage({ host: cc });
  const ccAction = dispatchOne(claude, cc);
  record(claude, { kind: 'sent', attempt: ccAction.calls[0].attempt, call_id: ccAction.calls[0].args.description });
  refused(recordRaw(claude, { kind: 'observation', attempt: ccAction.calls[0].attempt, what: 'child-session', path: first }), /description/, 'Claude Code');
});

function gitRepo() {
  const dir = path.join(root, `repo${++counter}`);
  fs.mkdirSync(dir, { recursive: true });
  const git = (...args) => {
    const done = spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...args], { cwd: dir, encoding: 'utf8' });
    assert.equal(done.status, 0, done.stderr);
    return done.stdout.trim();
  };
  git('init', '-q');
  git('config', 'core.autocrlf', 'false');
  fs.writeFileSync(path.join(dir, 'a.txt'), 'one\n');
  fs.writeFileSync(path.join(dir, 'b.txt'), 'two\n');
  git('add', '.');
  git('commit', '-q', '-m', 'base');
  return { dir, ws: slashed(dir), git, top: slashed(path.resolve(git('rev-parse', '--show-toplevel'))), file: (name) => path.join(dir, name) };
}

function executeAttempt(staged, edit, host = staged.host) {
  runTurn(staged, host);
  const action = dispatchOne(staged, host);
  edit();
  const { entry, reply } = sendOne(staged, action, { host });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  if (host.harness === 'cc') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
  return entry;
}

const changedOf = (staged) => {
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  return judge.attempts[0].material;
};

test('an editing attempt shows the files the work tree gained, lost or changed between its reservation and its response', () => {
  const repo = gitRepo();
  fs.writeFileSync(repo.file('a.txt'), 'dirty before\n');
  fs.writeFileSync(repo.file('stale.txt'), 'untracked before\n');
  const staged = stage({ ws: repo.ws });
  const entry = executeAttempt(staged, () => {
    fs.writeFileSync(repo.file('a.txt'), 'changed\n');
    fs.rmSync(repo.file('b.txt'));
    fs.writeFileSync(repo.file('new.txt'), 'x\n');
  });
  const material = changedOf(staged);
  assert.deepEqual(material.changed_files, {
    scope: 'attempt', repo: repo.top, omitted: 0, head_moved: false,
    files: [{ path: 'a.txt', change: 'modified' }, { path: 'b.txt', change: 'deleted' }, { path: 'new.txt', change: 'added' }],
  });
  assert.equal(material.observed.includes('changed-files'), true);
  assert.equal(material.unknown.includes('changed-files'), false);
  assert.equal(material.self_reported.includes('changed-files'), false);
  const observed = rows(staged).filter((row) => row.record === 'observation' && row.attempt === entry.attempt && row.what.startsWith('tree-'));
  assert.deepEqual(observed.map((row) => [row.what, row.by]), [['tree-before', 'code'], ['tree-after', 'code']]);
  misused(recordRaw(staged, { kind: 'observation', attempt: entry.attempt, what: 'tree-after' }), /observation what must be one of/, 'the parent records no tree observation');
});

test('a read-only attempt takes no snapshot and has no changed files to show or to count unknown', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws });
  const action = dispatchOne(staged);
  const { entry, reply } = sendOne(staged, action);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  const material = changedOf(staged);
  assert.equal(material.changed_files, null);
  assert.equal('changed_files_note' in material, false);
  assert.equal(material.unknown.includes('changed-files'), false);
  assert.equal(material.observed.includes('changed-files'), false);
  assert.equal(rows(staged).some((row) => row.what === 'tree-before'), false);
});

test('an editing attempt of a plan with no work place, or one outside git, says its changed files are unknown', () => {
  const bare = stage();
  executeAttempt(bare, () => {});
  const none = changedOf(bare);
  assert.equal(none.changed_files, null);
  assert.match(none.changed_files_note, /names no work place/);
  assert.equal(none.unknown.includes('changed-files'), true);
  assert.equal(none.observed.includes('changed-files'), false);
  const plain = path.join(root, `plain${++counter}`);
  fs.mkdirSync(plain, { recursive: true });
  const outside = stage({ ws: slashed(plain) });
  outside.env = { ...outside.env, GIT_CEILING_DIRECTORIES: slashed(root) };
  executeAttempt(outside, () => {});
  const unobserved = changedOf(outside);
  assert.equal(unobserved.changed_files, null);
  assert.match(unobserved.changed_files_note, /git rev-parse failed/);
  assert.equal(unobserved.unknown.includes('changed-files'), true);
});

test('the changes of a parallel group are the group\'s, shown on every editing attempt of it', () => {
  const repo = gitRepo();
  const turns = [turnOf('01', 'execute'), turnOf('02', 'execute'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'execute', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. fix a', '2. fix b', '3. review both'), ws: repo.ws });
  const action = dispatchOne(staged);
  assert.equal(action.calls.length, 2);
  for (const entry of action.calls) record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  const [one, two] = action.calls;
  fs.writeFileSync(repo.file('a.txt'), 'by one\n');
  record(staged, { kind: 'response', attempt: one.attempt, reply: replyOf('ok', slashed(deliverable(staged, '01', 'execute'))) });
  fs.writeFileSync(repo.file('b.txt'), 'by two\n');
  record(staged, { kind: 'response', attempt: two.attempt, reply: replyOf('ok', slashed(deliverable(staged, '02', 'execute'))) });
  const judge = next(staged);
  assert.equal(judge.action, 'judge');
  for (const view of judge.attempts) {
    assert.equal(view.material.changed_files.scope, 'group', view.attempt);
    assert.deepEqual(view.material.changed_files.files.map((row) => row.path), ['a.txt', 'b.txt'], view.attempt);
  }
  assert.equal(rows(staged).filter((row) => row.what === 'tree-before').length, 2);
  assert.equal(new Set(rows(staged).filter((row) => row.what === 'tree-before').map((row) => row.file)).size, 1, 'one snapshot serves the group');
});

test('what the run writes under the work tree is not a change the child made', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws, at: path.join(repo.dir, 'runs', 'r1') });
  executeAttempt(staged, () => fs.writeFileSync(repo.file('a.txt'), 'edited\n'));
  assert.deepEqual(changedOf(staged).changed_files.files.map((row) => row.path), ['a.txt']);
});

test('a commit the child made counts as the files it changed, and the move of HEAD is reported', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws });
  executeAttempt(staged, () => {
    fs.writeFileSync(repo.file('a.txt'), 'committed\n');
    repo.git('commit', '-q', '-am', 'by the child');
  });
  const shown = changedOf(staged).changed_files;
  assert.deepEqual(shown.files, [{ path: 'a.txt', change: 'modified' }]);
  assert.equal(shown.head_moved, true);
});

test('only the first two hundred changed files are listed and the rest are counted', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws });
  executeAttempt(staged, () => {
    for (let index = 0; index < 205; index += 1) fs.writeFileSync(repo.file(`f${String(index).padStart(3, '0')}.txt`), 'x\n');
  });
  const shown = changedOf(staged).changed_files;
  assert.equal(shown.files.length, 200);
  assert.equal(shown.omitted, 5);
  assert.equal(shown.files[0].path, 'f000.txt');
  assert.equal(shown.files[199].path, 'f199.txt');
});

test('a snapshot that cannot be written does not stop the dispatch and leaves the changed files unknown', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws });
  runTurn(staged);
  fs.mkdirSync(path.join(staged.dir, '02-execute-tree-before.json'));
  const action = dispatchOne(staged);
  assert.match(rows(staged).find((row) => row.what === 'tree-before').unavailable, /snapshot failed/);
  const { entry, reply } = sendOne(staged, action);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  const material = changedOf(staged);
  assert.equal(material.changed_files, null);
  assert.match(material.changed_files_note, /snapshot failed/);
  assert.equal(material.unknown.includes('changed-files'), true);
});

test('a snapshot that cannot be read afterwards leaves the changed files unknown instead of guessed', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws });
  runTurn(staged);
  const action = dispatchOne(staged);
  const snapshot = rows(staged).find((row) => row.what === 'tree-before').file;
  fs.rmSync(snapshot);
  const { entry, reply } = sendOne(staged, action);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  const material = changedOf(staged);
  assert.equal(material.changed_files, null);
  assert.match(material.changed_files_note, /does not read/);
  assert.equal(material.unknown.includes('changed-files'), true);
});

const COMMANDS = [
  { command: 'npm test', result: { error: true, text: 'not ok 1\nCommand exited with code 2' } },
  { command: 'git status --short', result: { error: false, text: ' M src/a.js' } },
  { command: 'sleep 600' },
  { name: 'read', command: 'ignored', result: { error: false, text: 'x' } },
  { command: 'make', result: { error: true, text: 'something went wrong' } },
  { command: 'lint', result: { text: 'no flag' } },
];

function judgedWithRecord(host, tools) {
  const staged = stage({ host });
  const { entry, reply } = sendOne(staged, dispatchOne(staged, host), { host });
  if (host.harness === 'pi') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply, 'stop', tools) });
  else ccTranscript(staged, entry.args.description, reply, tools);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  if (host.harness === 'cc') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
  const judge = next(staged, host);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  return judge.attempts[0].material;
}

test('a Pi attempt whose record matches shows the commands the child ran and how each ended', () => {
  const material = judgedWithRecord(pi, COMMANDS);
  assert.deepEqual(material.commands.calls, [
    { command: 'npm test', outcome: 'failed', exit: 2 },
    { command: 'git status --short', outcome: 'ok', exit: null },
    { command: 'sleep 600', outcome: 'unknown', exit: null },
    { command: 'make', outcome: 'failed', exit: null },
    { command: 'lint', outcome: 'unknown', exit: null },
  ]);
  assert.equal(material.commands.omitted, 0);
  assert.equal(material.observed.includes('commands'), true);
  assert.equal(material.unknown.includes('commands'), false);
  assert.equal(material.unknown.includes('changed-files'), false, 'a read-only turn has no changed files to know');
  assert.equal(material.changed_files, null);
  assert.equal(material.self_reported.includes('commands'), false);
});

test('a Claude Code attempt shows its commands from the transcript, for a text or a block result', () => {
  const material = judgedWithRecord(cc, [
    { command: 'node --test', result: { error: true, text: 'Exit code 127\nnode: command not found' } },
    { command: 'ls', result: { error: false, text: [{ type: 'text', text: 'a.js' }] } },
    { command: 'pwd', result: { error: true, text: [{ type: 'text', text: 'Exit code 1\nno' }] } },
    { command: 'false', result: { error: true, text: 'cancelled' } },
    { name: 'Read', command: 'not a command', result: { error: false, text: 'x' } },
    { command: 'echo done', result: { error: true, text: 'the log said Exit code 9' } },
  ]);
  assert.deepEqual(material.commands.calls.map((row) => [row.command, row.outcome, row.exit]), [
    ['node --test', 'failed', 127], ['ls', 'ok', null], ['pwd', 'failed', 1], ['false', 'failed', null], ['echo done', 'failed', null],
  ]);
  assert.equal(material.observed.includes('commands'), true);
});

test('a record with no command is shown as no command, and an attempt with no usable record says unknown', () => {
  const none = judgedWithRecord(pi, []);
  assert.deepEqual(none.commands, { calls: [], omitted: 0 });
  assert.equal(none.observed.includes('commands'), true);
  const memory = stage();
  const first = sendOne(memory, dispatchOne(memory));
  inOrder(memory, 'path-first', first.entry, first.reply, 'none');
  const unreadable = next(memory).attempts[0].material;
  assert.equal(unreadable.commands, null);
  assert.equal(unreadable.unknown.includes('commands'), true);
  assert.equal(unreadable.observed.includes('commands'), false);
  const plain = stage();
  const second = sendOne(plain, dispatchOne(plain));
  record(plain, { kind: 'response', attempt: second.entry.attempt, reply: second.reply });
  const unnamed = next(plain).attempts[0].material;
  assert.equal(unnamed.commands, null);
  assert.equal(unnamed.unknown.includes('commands'), true);
  const blank = stage();
  const third = sendOne(blank, dispatchOne(blank));
  inOrder(blank, 'path-first', third.entry, third.reply, piSession(blank, '  ', 'stop', [{ command: 'ls', result: { error: false, text: 'a' } }]));
  const unverified = next(blank).attempts[0].material;
  assert.equal(unverified.reply.record, 'none');
  assert.equal(unverified.commands, null, 'commands come only from a record that was checked against the reply');
});

test('the commands shown are the last thirty, each cut to two hundred characters', () => {
  const many = Array.from({ length: 35 }, (_, index) => ({ command: index === 34 ? `echo ${'x'.repeat(300)}` : `step ${index}`, result: { error: false, text: 'ok' } }));
  const material = judgedWithRecord(pi, many);
  assert.equal(material.commands.calls.length, 30);
  assert.equal(material.commands.omitted, 5);
  assert.equal(material.commands.calls[0].command, 'step 5');
  const last = material.commands.calls[29].command;
  assert.equal(last.length <= 200, true);
  assert.equal(last.startsWith('echo xxx'), true);
});

const costLines = (staged) => {
  const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(report.status, 0, report.err);
  return report.out.split('\n').filter((line) => line.startsWith('- '));
};

const costLine = (staged, label) => {
  const line = costLines(staged).find((entry) => entry.startsWith(`- ${label}:`));
  assert.notEqual(line, undefined, `the report has no ${label} line`);
  return line;
};

const CLOCK = 1800000000000;

function restamp(staged, assign = (row, index) => CLOCK + index * 1000) {
  const entries = fs.readFileSync(staged.ledger, 'utf8').trimEnd().split('\n').map((line) => JSON.parse(line));
  entries.forEach((row, index) => {
    if (row.record === 'claim') {
      if (row.data !== undefined && 'at' in row.data) row.data.at = assign(row, index);
    } else if ('at' in row) row.at = assign(row, index);
  });
  fs.writeFileSync(staged.ledger, entries.map((row) => JSON.stringify(row)).join('\n') + '\n');
}

const rowIndex = (staged, matches) => rows(staged).findIndex(matches);

test('the report counts the children that were launched by purpose and keeps what never started apart', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  runInserted(staged, '02b#1', { judge: true });
  const action = dispatchOne(staged);
  record(staged, { kind: 'cancel', attempt: '03#1', token: action.token });
  runInserted(staged, '03#2', { judge: true });
  assert.equal(costLine(staged, 'Launches'), '- Launches: 5 (planned 3, retries 0, inserted 2: recovery-debug 1, recovery-reexecute 1)');
  assert.equal(costLine(staged, 'Not launches'), '- Not launches: 1 cancelled, 0 reserved and not sent, 0 with unknown start');
  assert.equal(costLine(staged, 'Parent'), '- Parent: 3 accepted, 0 not accepted (by the parent 0, by the code 0), 1 recovery');
});

test('a reservation not yet sent and an abandoned one are not launches either', () => {
  const staged = stage();
  dispatchOne(staged);
  assert.equal(costLine(staged, 'Launches'), '- Launches: 0 (planned 0, retries 0, inserted 0)');
  assert.equal(costLine(staged, 'Not launches'), '- Not launches: 0 cancelled, 1 reserved and not sent, 0 with unknown start');
  record(staged, { kind: 'abandon', attempt: '01#1' });
  assert.equal(costLine(staged, 'Not launches'), '- Not launches: 0 cancelled, 0 reserved and not sent, 1 with unknown start');
});

test('a second launched attempt of the same turn is a retry, not a planned launch', () => {
  const staged = stage();
  runTurn(staged);
  state.claim(staged.ledger, { kind: 'attempt', keys: ['01#2'], data: { at: Date.now(), harness: 'pi', group: 1 }, withToken: true });
  state.appendRecord(staged.ledger, { record: 'sent', attempt: '01#2', call_id: 'run-again', at: Date.now() });
  assert.equal(costLine(staged, 'Launches'), '- Launches: 2 (planned 1, retries 1, inserted 0)');
});

test('what the parent did not accept is counted by who refused it', () => {
  const byParent = stage();
  runTurn(byParent);
  const entry = sendAndReply(byParent, dispatchOne(byParent))[0];
  accept(byParent, entry, false);
  assert.equal(costLine(byParent, 'Parent'), '- Parent: 1 accepted, 1 not accepted (by the parent 1, by the code 0), 0 recoveries');
  const byCode = stage();
  runTurn(byCode);
  sendAndReply(byCode, dispatchOne(byCode), { write: false });
  assert.equal(costLine(byCode, 'Parent'), '- Parent: 1 accepted, 1 not accepted (by the parent 0, by the code 1), 0 recoveries');
});

test('the report times the run from its records and sums the children from send to response', () => {
  const staged = stage();
  runTurn(staged);
  runTurn(staged);
  restamp(staged);
  const all = rows(staged);
  const stamps = all.map((row) => (row.record === 'claim' ? row.data?.at : row.at)).filter((value) => value !== undefined);
  const children = [1, 2].map((number) => {
    const sent = all.find((row) => row.record === 'sent' && row.attempt === `0${number}#1`);
    const response = all.find((row) => row.record === 'response' && row.attempt === `0${number}#1`);
    return response.at - sent.at;
  }).reduce((total, value) => total + value, 0);
  const span = (Math.max(...stamps) - Math.min(...stamps)) / 1000;
  assert.equal(costLine(staged, 'Time'), `- Time: ${span.toFixed(1)} s from the first to the last record; children ${(children / 1000).toFixed(1)} s summed from send to response`);
});

test('the waiting time of a human answer runs from the moment the question could be asked to the answer', () => {
  const decided = stage();
  const attempt = askDecision(decided, DECISION('stopped'));
  record(decided, { kind: 'decision', attempt, answer: 'use B', option: 'listed', changes_plan: false });
  restamp(decided);
  const asked = rowIndex(decided, (row) => row.record === 'response' && row.attempt === attempt);
  const answered = rowIndex(decided, (row) => row.record === 'decision' && row.attempt === attempt);
  assert.equal(costLine(decided, 'Human'), `- Human: 1 answer (gate 0, decision 1), waited ${(answered - asked).toFixed(1)} s on 1 of 1`);
  const gated = stage(GATED);
  runTurn(gated);
  runTurn(gated);
  record(gated, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' });
  restamp(gated);
  const accepted = rowIndex(gated, (row) => row.record === 'judgement' && row.attempt === '02#1');
  const replied = rowIndex(gated, (row) => row.record === 'answer');
  assert.equal(costLine(gated, 'Human'), `- Human: 1 answer (gate 1, decision 0), waited ${(replied - accepted).toFixed(1)} s on 1 of 1`);
  assert.equal(costLine(stage(), 'Human'), '- Human: 0 answers');
});

const PI_USAGE = (input, output, cacheRead, cacheWrite, total) => ({ input, output, cacheRead, cacheWrite, reasoning: 1, totalTokens: input + output, cost: { total } });

function measuredTurn(staged, { usage = null, tools = [], inMemory = false } = {}) {
  const action = dispatchOne(staged);
  const { entry, reply } = sendOne(staged, action);
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: inMemory ? 'none' : piSession(staged, reply, 'stop', tools, usage) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  accept(staged, entry.attempt);
}

test('the tokens and fees of the children come from the records that matched their replies, and the rest is said to be unmeasured', () => {
  const staged = stage();
  measuredTurn(staged, { usage: PI_USAGE(200, 20, 60, 0, 0.002), tools: [{ command: 'ls', result: { error: false, text: 'a' }, usage: PI_USAGE(100, 10, 50, 5, 0.001) }] });
  measuredTurn(staged, { usage: PI_USAGE(300, 30, 0, 0, 0.0035) });
  measuredTurn(staged, { inMemory: true });
  assert.equal(costLine(staged, 'Tokens'), '- Tokens: children input 600 output 60 cache-read 110 cache-write 5 on 2 of 3 launches; parent not measured');
  assert.equal(costLine(staged, 'Fees'), '- Fees: $0.0065 observed on 2 of 3 launches');
});

test('a record that holds no usage leaves the tokens unmeasured and a launch with no record is not guessed', () => {
  const staged = stage();
  measuredTurn(staged, {});
  measuredTurn(staged, { inMemory: true });
  assert.equal(costLine(staged, 'Tokens'), '- Tokens: not measured on any of 2 launches (no matched child record holds usage); parent not measured');
  assert.equal(costLine(staged, 'Fees'), '- Fees: not observed on any of 2 launches');
});

function ccUsageTranscript(staged, description, reply, messages, last) {
  const agents = path.join(ccConfig, 'projects', 'proj', staged.env.CLAUDE_CODE_SESSION_ID, 'subagents');
  fs.mkdirSync(agents, { recursive: true });
  const id = `a${++counter}`;
  fs.writeFileSync(path.join(agents, `agent-${id}.meta.json`), JSON.stringify({ description }));
  const entries = [];
  messages.forEach((lines, index) => {
    for (const line of lines) entries.push({ type: 'assistant', message: { id: `u${index}`, role: 'assistant', content: [{ type: 'text', text: 'working' }], usage: line.usage, stop_reason: line.stop ?? null } });
  });
  entries.push({ type: 'assistant', message: { id: 'last', role: 'assistant', content: [{ type: 'text', text: reply }], usage: last, stop_reason: 'end_turn' } });
  fs.writeFileSync(path.join(agents, `agent-${id}.jsonl`), entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
}

const CC_USAGE = (input, output, read, write) => ({ input_tokens: input, output_tokens: output, cache_read_input_tokens: read, cache_creation_input_tokens: write });

test('on Claude Code the final line of a message gives its output, a message with none is a lower bound, and no fee is recorded', () => {
  const staged = stage({ host: cc });
  const first = sendOne(staged, dispatchOne(staged, cc), { host: cc });
  ccUsageTranscript(staged, first.entry.args.description, first.reply, [[{ usage: CC_USAGE(2, 1, 0, 1000) }, { usage: CC_USAGE(2, 40, 0, 1000), stop: 'tool_use' }]], CC_USAGE(3, 60, 1000, 200));
  record(staged, { kind: 'response', attempt: first.entry.attempt, reply: first.reply });
  accept(staged, first.entry.attempt, true, cc);
  const second = sendOne(staged, dispatchOne(staged, cc), { host: cc });
  ccUsageTranscript(staged, second.entry.args.description, second.reply, [[{ usage: CC_USAGE(4, 2, 500, 0) }]], CC_USAGE(3, 20, 500, 0));
  record(staged, { kind: 'response', attempt: second.entry.attempt, reply: second.reply });
  accept(staged, second.entry.attempt, true, cc);
  const lines = costLines(staged);
  assert.equal(lines.find((line) => line.startsWith('- Tokens:')), '- Tokens: children input 12 output 122 cache-read 2000 cache-write 1200 on 2 of 2 launches; output is a lower bound on 1 message; parent not measured');
  assert.equal(lines.find((line) => line.startsWith('- Fees:')), '- Fees: not observed on any of 2 launches');
});

test('a run with nothing launched yet measures nothing and says so', () => {
  const staged = stage();
  assert.equal(costLine(staged, 'Tokens'), '- Tokens: none (nothing was launched); parent not measured');
  assert.equal(costLine(staged, 'Fees'), '- Fees: none (nothing was launched)');
  assert.equal(costLine(staged, 'Time'), '- Time: not measured');
});

test('an adjudication by a decision turn is a launch of its own and not a human answer', () => {
  const staged = stage({ decider: 'llm' });
  const { action } = askUnderLlm(staged);
  adjudicate(staged, action);
  assert.equal(costLine(staged, 'Human'), '- Human: 0 answers');
  assert.equal(costLine(staged, 'Launches'), '- Launches: 3 (planned 2, retries 0, inserted 1: decision-turn 1)');
});

test('usage is not read from a record that differs from the reply', () => {
  const staged = stage();
  const { entry, reply } = sendOne(staged, dispatchOne(staged));
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply.replace('did the work', 'did half the work'), 'stop', [], PI_USAGE(100, 10, 0, 0, 0.5)) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  assert.equal(costLine(staged, 'Tokens'), '- Tokens: not measured on any of 1 launch (no matched child record holds usage); parent not measured');
  assert.equal(costLine(staged, 'Fees'), '- Fees: not observed on any of 1 launch');
});

const PARENT_PLAN = {
  turns: [turnOf('01', 'survey'), { key: '02', mode: null, inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
  items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
  doc: lf('# Plan', '1. survey the layout', '2. commit the change', '3. review the change'),
};

const parentStaged = (extra = {}) => stage({ ...PARENT_PLAN, ...extra });

function toParentStep(staged) {
  runTurn(staged);
  const action = next(staged);
  assert.equal(action.action, 'parent-step', JSON.stringify(action));
  return action;
}

const parentReport = (staged, text = lf('# Parent step', 'committed')) => {
  const file = deliverablePath(staged.dir, { key: '02', mode: null });
  fs.writeFileSync(file, text);
  return file;
};

const beginParent = (staged, attempt) => record(staged, { kind: 'parent-step', attempt, phase: 'begin' });
const endParent = (staged, attempt, body = {}) => recordRaw(staged, { kind: 'parent-step', attempt, phase: 'end', status: 'ok', ...body });

test('a parent step is handed to the parent as its own action, reserved once, with its inputs and the report path', () => {
  const staged = parentStaged();
  const action = toParentStep(staged);
  assert.equal(action.attempt, '02#1');
  assert.equal(action.turn, '02');
  assert.equal(action.group, 2);
  assert.match(action.token, /^[0-9a-f]{32}$/);
  assert.deepEqual(action.item, { item: 2, text: 'commit the change' });
  assert.deepEqual(action.inputs, [slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }))]);
  assert.equal(action.report, slashed(deliverablePath(staged.dir, { key: '02', mode: null })));
  assert.equal(claimsOf(staged).length, 2);
  const again = next(staged);
  assert.equal(again.action, 'wait');
  assert.deepEqual(again.attempts, [{ attempt: '02#1', turn: '02', phase: 'reserved', parent: true }]);
  assert.equal(claimsOf(staged).length, 2);
});

test('a parent step closes on its own end record: it is not judged, and the next group is released', () => {
  const staged = parentStaged();
  const action = toParentStep(staged);
  assert.match(beginParent(staged, action.attempt).out, /next=wait/);
  assert.equal(next(staged).action, 'wait');
  const report = parentReport(staged);
  const ended = endParent(staged, action.attempt, { gist: 'committed as abc123' });
  assert.equal(ended.status, 0, ended.err);
  assert.match(ended.out, /next=dispatch/);
  assert.equal(rows(staged).some((row) => row.record === 'judgement' && row.attempt === '02#1'), false);
  const response = rows(staged).find((row) => row.record === 'response' && row.attempt === '02#1');
  assert.equal(response.reply, `committed as abc123\nstatus: ok; file: ${slashed(report)}`);
  assert.equal(rows(staged).find((row) => row.record === 'sent' && row.attempt === '02#1').call_id, 'parent');
  assert.deepEqual(dispatchOne(staged).calls.map((entry) => entry.attempt), ['03#1']);
});

test('a parent step is ended only after it began, with a report for ok and a status a parent step has', () => {
  const staged = parentStaged();
  const { attempt } = toParentStep(staged);
  refused(endParent(staged, attempt), /was never begun/, 'an end before the begin');
  beginParent(staged, attempt);
  refused(endParent(staged, attempt), /report .* does not exist/, 'ok without a report');
  misused(endParent(staged, attempt, { status: 'failed' }), /status must be ok, blocked or needs-human/, 'a status a parent step does not have');
  misused(endParent(staged, attempt, { status: undefined }), /status must be ok, blocked or needs-human/, 'no status');
  misused(recordRaw(staged, { kind: 'parent-step', attempt, phase: 'later' }), /phase must be begin or end/, 'another phase');
  misused(recordRaw(staged, { kind: 'parent-step', attempt, phase: 'begin', status: 'ok' }), /begin takes no status or gist/, 'a status with a begin');
  assert.equal(rows(staged).filter((row) => row.record === 'response').length, 1, 'only the survey turn answered');
});

test('a parent step that ends blocked or needs-human stops the run with that result and releases nothing', () => {
  for (const status of ['blocked', 'needs-human']) {
    const staged = parentStaged();
    const { attempt } = toParentStep(staged);
    beginParent(staged, attempt);
    const ended = endParent(staged, attempt, { status, gist: 'the commit hook fails' });
    assert.equal(ended.status, 0, ended.err);
    const stop = next(staged);
    assert.equal(stop.action, 'stop', status);
    assert.equal(stop.causes[0].effective, status);
    assert.equal(stop.causes[0].turn, '02');
    assert.equal(claimsOf(staged).length, 2, 'no later turn is reserved');
    const response = rows(staged).find((row) => row.record === 'response' && row.attempt === '02#1');
    assert.equal(response.reply, `the commit hook fails\nstatus: ${status}; file: -`);
    assert.equal(costLine(staged, 'Parent').includes('parent step'), false, 'a parent step that stopped is not counted as done');
  }
});

test('the same end of a parent step is one record and a different one is a conflict that stops', () => {
  const staged = parentStaged();
  const { attempt } = toParentStep(staged);
  beginParent(staged, attempt);
  parentReport(staged);
  assert.equal(endParent(staged, attempt, { gist: 'done' }).status, 0);
  assert.match(endParent(staged, attempt, { gist: 'done' }).out, /duplicate/);
  assert.match(endParent(staged, attempt, { gist: 'done differently' }).out, /conflict/);
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'conflicting-results');
  const twice = parentStaged();
  const second = toParentStep(twice);
  beginParent(twice, second.attempt);
  assert.match(beginParent(twice, second.attempt).out, /duplicate/);
});

test('a parent step is not sent or answered as a delegated turn, and a delegated turn takes no parent-step record', () => {
  const staged = parentStaged();
  const first = dispatchOne(staged);
  refused(recordRaw(staged, { kind: 'parent-step', attempt: first.calls[0].attempt, phase: 'begin' }), /is not a parent step/, 'a parent-step record for a delegated attempt');
  const sent = sendAndReply(staged, first);
  accept(staged, sent[0]);
  const parent = next(staged);
  assert.equal(parent.action, 'parent-step');
  const { attempt } = parent;
  refused(recordRaw(staged, { kind: 'sent', attempt, call_id: 'run-x' }), /is a parent step/, 'a send for a parent step');
  refused(recordRaw(staged, { kind: 'response', attempt, reply: replyOf('ok', 'x.md') }), /is a parent step/, 'a response for a parent step');
  refused(recordRaw(staged, { kind: 'observation', attempt, what: 'steer-accepted' }), /is a parent step/, 'an observation for a parent step');
});

test('what a parent step changed in the work tree is recorded between its begin and its end and shown by the report', () => {
  const repo = gitRepo();
  const staged = parentStaged({ ws: repo.ws });
  const { attempt } = toParentStep(staged);
  beginParent(staged, attempt);
  fs.writeFileSync(repo.file('a.txt'), 'committed\n');
  fs.writeFileSync(repo.file('new.txt'), 'x\n');
  const report = parentReport(staged);
  assert.equal(endParent(staged, attempt).status, 0);
  const out = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
  assert.match(out, /^Parent steps:$/m);
  assert.equal(out.split('\n').includes(`- 02#1 ok: changed a.txt (modified), new.txt (added); report ${slashed(report)}`), true, out);
  const bare = parentStaged();
  const other = toParentStep(bare);
  beginParent(bare, other.attempt);
  parentReport(bare);
  endParent(bare, other.attempt);
  assert.match(cli(['report', '--run', bare.dir], scriptsDir, bare.env).out, /^- 02#1 ok: changed files not observed \(the plan names no work place \(ws\)\); report /m);
});

test('a parent step is not a launch and is counted on its own', () => {
  const staged = parentStaged();
  const { attempt } = toParentStep(staged);
  beginParent(staged, attempt);
  parentReport(staged);
  endParent(staged, attempt);
  runTurn(staged);
  assert.equal(costLine(staged, 'Launches'), '- Launches: 2 (planned 2, retries 0, inserted 0)');
  assert.equal(costLine(staged, 'Not launches'), '- Not launches: 0 cancelled, 0 reserved and not sent, 0 with unknown start');
  assert.equal(costLine(staged, 'Parent'), '- Parent: 2 accepted, 0 not accepted (by the parent 0, by the code 0), 0 recoveries, 1 parent step done');
  const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env);
  assert.match(report.out, /OK report state=ended turns=3 complete=3/);
  assert.match(report.out, /\| 02 \| parent \| complete \| 02#1 \|/);
});

function askWithRecord(staged, host, withRecord) {
  runTurn(staged, host);
  const { entry, reply } = sendOne(staged, dispatchOne(staged, host), { host, status: 'needs-decision', body: DECISION('stopped') });
  if (withRecord && host.harness === 'pi') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply) });
  if (withRecord && host.harness === 'cc') ccTranscript(staged, entry.args.description, reply);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  if (host.harness === 'cc') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
  record(staged, { kind: 'decision', attempt: entry.attempt, answer: 'use B', option: 'listed', changes_plan: false });
  return reply;
}

test('a decision-rerun reads the asking attempt\'s last reply, which the code pulls from its record', () => {
  const staged = stage();
  const reply = askWithRecord(staged, pi, true);
  const rerun = dispatchOne(staged);
  const lastReply = slashed(path.join(staged.dir, '02-execute-last-reply.md'));
  assert.equal(rerun.calls[0].kind, 'decision-rerun');
  assert.equal(rerun.calls[0].last_reply, lastReply);
  assert.equal(rerun.calls[0].args.contextMode, 'handoff');
  assert.equal(rerun.calls[0].args.handoff.includes(lastReply), true);
  const text = fs.readFileSync(lastReply, 'utf8');
  assert.equal(text.includes(reply.trimEnd()), true);
  assert.equal(text.includes('## Decision request'), true);
  record(staged, { kind: 'cancel', attempt: rerun.calls[0].attempt, token: rerun.token });
  const again = dispatchOne(staged);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['02a#2']);
  assert.equal(again.calls[0].last_reply, lastReply, 'every attempt of the rerun reads the same file');
  assert.equal(fs.readFileSync(lastReply, 'utf8'), text);
  const claude = stage({ host: cc });
  askWithRecord(claude, cc, true);
  const ccRerun = dispatchOne(claude, cc);
  const ccLast = slashed(path.join(claude.dir, '02-execute-last-reply.md'));
  assert.equal(ccRerun.calls[0].last_reply, ccLast);
  assert.equal(ccRerun.calls[0].args.prompt.includes(ccLast), true);
  assert.equal(ccRerun.calls[0].args.handoff, undefined);
});

test('a decision-rerun whose asking attempt left no record goes without a last reply', () => {
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    askWithRecord(staged, host, false);
    const rerun = dispatchOne(staged, host);
    assert.equal(rerun.calls[0].kind, 'decision-rerun');
    assert.equal(rerun.calls[0].last_reply, null, host.harness);
    assert.equal(rerun.calls[0].args.handoff, undefined);
    assert.equal(fs.existsSync(path.join(staged.dir, '02-execute-last-reply.md')), false);
  }
});

test('no turn but a decision-rerun is given a last reply', () => {
  const staged = stage();
  runTurn(staged);
  const { entry, reply } = sendOne(staged, dispatchOne(staged), { status: 'failed', body: FAILURE });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  const debug = dispatchOne(staged);
  assert.equal(debug.calls[0].kind, 'recovery-debug');
  assert.equal(debug.calls[0].last_reply, null);
  assert.equal(debug.calls[0].args.handoff, undefined);
});

test('every prefix of a recovered run replays to a defined state', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  runInserted(staged, '02b#1', { judge: true });
  runTurn(staged);
  const lines = fs.readFileSync(staged.ledger, 'utf8').trimEnd().split('\n');
  for (let count = 2; count <= lines.length; count += 1) {
    const copy = path.join(root, `prefix${++counter}`);
    fs.cpSync(staged.dir, copy, { recursive: true });
    fs.writeFileSync(path.join(copy, 'ledger.jsonl'), lines.slice(0, count).join('\n') + '\n');
    const report = cli(['report', '--run', copy]);
    assert.equal(report.status, 0, `prefix of ${count} lines: ${report.err}`);
    assert.notEqual(/next=([a-z-]+)/.exec(report.out), null);
  }
  assert.match(cli(['report', '--run', staged.dir]).out, /state=ended/);
});

test('a steer the host accepted turns an ok reply into needs-human', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  record(staged, { kind: 'observation', attempt, what: 'steer-accepted' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(stop.causes[0].reported, 'ok');
});

test('on Claude Code every response is followed by a deny scan before anything else', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  assert.equal(action.calls[0].args.run_in_background, true);
  assert.match(action.calls[0].args.description, /01#1/);
  sendAndReply(staged, action, { host: cc });
  const scan = next(staged, cc);
  assert.equal(scan.action, 'deny-scan');
  assert.equal(scan.attempts[0].attempt, '01#1');
  refused(recordRaw(staged, { kind: 'judgement', attempt: '01#1', accept: true, reason: 'x' }), /deny scan/, 'judgement before the scan');
  record(staged, { kind: 'observation', attempt: '01#1', what: 'deny-scan', verdict: 'CLEAN' });
  assert.equal(next(staged, cc).action, 'judge');
});

test('a DENIED scan makes an ok reply blocked and offers no judgement', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  const [attempt] = sendAndReply(staged, action, { host: cc });
  record(staged, { kind: 'observation', attempt, what: 'deny-scan', verdict: 'DENIED' });
  const stop = next(staged, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'blocked');
});

test('a NO-TRANSCRIPT scan lets the reply be judged and is named in the material', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  const [attempt] = sendAndReply(staged, action, { host: cc });
  record(staged, { kind: 'observation', attempt, what: 'deny-scan', verdict: 'NO-TRANSCRIPT' });
  const judge = next(staged, cc);
  assert.equal(judge.action, 'judge');
  assert.equal(judge.attempts[0].material.deny_scan, 'NO-TRANSCRIPT');
});

test('a parallel group is reserved by one claim line and collected before anything is decided', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['01#1', '02#1']);
  const claims = rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
  assert.equal(claims.length, 1, 'one line for the whole group');
  assert.deepEqual(claims[0].keys, ['01#1', '02#1']);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
  const first = deliverable(staged, '01', 'survey');
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('failed', slashed(first)) });
  assert.equal(next(staged).action, 'wait', 'the failed sibling does not hide the one still running');
  const second = deliverable(staged, '02', 'survey');
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('ok', slashed(second)) });
  const judge = next(staged);
  assert.equal(judge.action, 'judge');
  assert.deepEqual(judge.attempts.map((entry) => entry.attempt), ['02#1']);
  accept(staged, '02#1');
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 1, 'the second group is never reserved');
});

test('the second group waits until every turn of the first group is accepted', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  const action = dispatchOne(staged);
  const attempts = sendAndReply(staged, action);
  accept(staged, attempts[0]);
  assert.equal(next(staged).action, 'judge');
  accept(staged, attempts[1]);
  const after = dispatchOne(staged);
  assert.equal(after.calls[0].attempt, '03#1');
});

test('a cancelled member of a group is reserved again before the next group is touched', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  const action = dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  const file = deliverable(staged, '01', 'survey');
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('ok', slashed(file)) });
  accept(staged, '01#1');
  record(staged, { kind: 'cancel', attempt: '02#1', token: action.token });
  const again = dispatchOne(staged);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['02#2']);
});

const GATED = {
  gates: [{ target: '02', holds: ['03'] }],
};

test('a human gate asks its question once the target is accepted and reserves nothing behind it', () => {
  const staged = stage(GATED);
  runTurn(staged);
  runTurn(staged);
  const question = next(staged);
  assert.equal(question.action, 'gate-question');
  assert.equal(question.gate.target, '02');
  assert.deepEqual(question.gate.holds, ['03']);
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 2);
});

test('a question names the deliverable it asks about: the asking attempt\'s, or the accepted work its gate holds back', () => {
  const staged = stage();
  askDecision(staged);
  assert.equal(next(staged).deliverable, deliverablePath(staged.dir, { key: '02', mode: 'execute' }));
  const gated = stage(GATED);
  runTurn(gated);
  runTurn(gated);
  assert.equal(next(gated).deliverable, deliverablePath(gated.dir, { key: '02', mode: 'execute' }));
});

test('a step\'s metadata marks leave its Task line, so a project mark never stops a dispatch', () => {
  const staged = stage({ doc: lf('# Plan', '1. survey the layout (pj: none) (effort: pro) (model: opus)', '2. implement the fix', '3. review the change') });
  const action = dispatchOne(staged);
  assert.equal(action.calls[0].args.task.includes('Task: survey the layout\n'), true, action.calls[0].args.task.slice(0, 3000));
  assert.equal(action.calls[0].args.task.includes('(pj:'), false);
});

test('only an approving answer to that gate releases the held turn', () => {
  const staged = stage(GATED);
  runTurn(staged);
  runTurn(staged);
  misused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: '' }), /evidence/, 'an answer with no evidence');
  refused(recordRaw(staged, { kind: 'answer', gate: '09', answer: 'approve', evidence: 'the user said so' }), /no gate/, 'an unknown gate');
  assert.equal(next(staged).action, 'gate-question');
  record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved the design' });
  const action = dispatchOne(staged);
  assert.equal(action.calls[0].attempt, '03#1');
});

test('the turn a gate held is told that a person approved the gate\'s accepted deliverable; the target is not', () => {
  const staged = stage(GATED);
  runTurn(staged);
  const target = runTurn(staged).calls[0].args.task;
  assert.ok(!target.includes('A person approved'), 'the target turn itself says it was approved');
  const written = /^Write your deliverable to: (.+)$/m.exec(target)[1];
  record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved the design' });
  const held = dispatchOne(staged).calls[0].args.task;
  assert.ok(held.includes(`\n\nA person approved the work in ${written} before this turn was sent.\n\n`), held);
});

test('a gate whose target is not yet accepted cannot be answered', () => {
  const staged = stage(GATED);
  runTurn(staged);
  refused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' }), /not accepted/, 'answer before the target is accepted');
});

test('a rejecting answer ends the run with a replan action and reserves nothing', () => {
  const staged = stage(GATED);
  runTurn(staged);
  runTurn(staged);
  record(staged, { kind: 'answer', gate: '02', answer: 'reject', evidence: 'user message: redo the design' });
  const action = next(staged);
  assert.equal(action.action, 'replan');
  assert.equal(action.cause.gate, '02');
  assert.deepEqual(action.remaining.done.map((entry) => entry.turn), ['01', '02']);
  assert.deepEqual(action.remaining.gates, [{
    id: '02', target: '02', holds: ['03'], state: 'rejected', answer: 'reject', evidence: 'user message: redo the design',
    outputs: [slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))],
  }]);
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 2);
});

test('the replan record lists the answers the run holds, each under a token a continuing step can cite', () => {
  const rejected = stage(GATED);
  runTurn(rejected);
  runTurn(rejected);
  record(rejected, { kind: 'answer', gate: '02', answer: 'reject', evidence: 'user message: redo the design' });
  assert.deepEqual(replanOf(rejected).remaining.answers, [
    { token: 'gate:02', kind: 'gate', by: 'human', answer: 'reject', evidence: 'user message: redo the design', changes_plan: true },
  ]);
  const decided = stage();
  const attempt = askDecision(decided, DECISION('stopped'));
  record(decided, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  const [answer] = replanOf(decided).remaining.answers;
  assert.deepEqual({ ...answer, evidence: undefined }, { token: `decision:${attempt}`, kind: 'decision', by: 'human', answer: 'drop the review', evidence: undefined, changes_plan: true });
  assert.equal(fs.existsSync(answer.evidence), true, 'the evidence of a decision is its record file');
  const mixed = stage(GATED);
  runTurn(mixed);
  runTurn(mixed);
  record(mixed, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: fine' });
  record(mixed, { kind: 'interrupt', evidence: 'user message: add a step first' });
  const action = replanOf(mixed);
  assert.deepEqual(action.remaining.answers, [
    { token: 'gate:02', kind: 'gate', by: 'human', answer: 'approve', evidence: 'user message: fine', changes_plan: false },
    { token: 'interrupt', kind: 'interrupt', by: 'human', answer: null, evidence: 'user message: add a step first', changes_plan: true },
  ]);
  const lines = fs.readFileSync(action.remaining_file, 'utf8').split('\n');
  assert.equal(lines.includes('## Answers'), true);
  assert.equal(lines.includes('- gate:02: by human; answer: approve; changes the remaining steps: no; evidence: user message: fine'), true);
  assert.equal(lines.includes('- interrupt: by human; changes the remaining steps: yes; evidence: user message: add a step first'), true);
});

test('a plan started by auto-invocation still waits at a human gate', () => {
  const staged = stage({ ...GATED, kind: 'auto-invocation', auto: 0 });
  assert.equal(rows(staged).find((row) => row.record === 'claim' && row.kind === 'start').data.approval, 'auto-invocation');
  runTurn(staged);
  runTurn(staged);
  assert.equal(next(staged).action, 'gate-question');
  assert.equal(next(staged).action, 'gate-question');
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 2);
});

test('a competing reservation recorded between the read and the claim leaves the loser without arguments', () => {
  const staged = stage();
  const { nextAction } = require(path.join(scriptsDir, 'exec_ops.js'));
  const result = nextAction(staged.dir, {
    beforeClaim: () => {
      const won = state.claim(staged.ledger, { kind: 'attempt', keys: ['01#1'], data: { at: Date.now(), harness: 'pi' }, withToken: true });
      assert.equal(won.won, true);
    },
  });
  assert.notEqual(result.action, 'dispatch');
  assert.equal(result.calls, undefined);
  assert.equal(result.token, undefined);
  const claims = rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
  assert.equal(claims.length, 2, 'both claims are in the history');
  const valid = state.replay(state.readRecords(staged.ledger)).valid;
  assert.equal(claims.filter((row) => valid.has(row.id)).length, 1, 'only the earlier attempt claim is valid');
  assert.equal(valid.has(claims[0].id), true, 'the earlier claim is the valid one');
});

test('three processes calling next at once get the arguments exactly once', async () => {
  for (let round = 0; round < 4; round += 1) {
    const staged = stage();
    const runs = [0, 1, 2].map(() => new Promise((resolve) => {
      const child = spawn(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), 'next', '--run', staged.dir], { stdio: ['ignore', 'pipe', 'pipe'], env: childEnv(staged.env) });
      let out = '';
      child.stdout.on('data', (chunk) => { out += chunk; });
      child.on('close', (code) => resolve({ code, out }));
    }));
    const results = await Promise.all(runs);
    for (const result of results) assert.equal(result.code, 0);
    const dispatched = results.filter((result) => result.out.includes('action=dispatch'));
    assert.equal(dispatched.length, 1, `round ${round}: ${results.map((result) => result.out.split('\n')[0]).join(' | ')}`);
  }
});

test('cancelling needs the token the winner received, and a cancelled turn is reserved again as attempt 2', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  refused(recordRaw(staged, { kind: 'cancel', attempt: '01#1', token: 'f'.repeat(32) }), /token/, 'wrong token');
  assert.equal(next(staged).action, 'wait');
  record(staged, { kind: 'cancel', attempt: '01#1', token: action.token });
  const again = dispatchOne(staged);
  assert.equal(again.calls[0].attempt, '01#2');
});

test('a sent attempt cannot be cancelled', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-1' });
  refused(recordRaw(staged, { kind: 'cancel', attempt: '01#1', token: action.token }), /already sent/, 'cancel after send');
});

test('an abandoned reservation stops the run and is never reserved again', () => {
  const staged = stage();
  dispatchOne(staged);
  record(staged, { kind: 'abandon', attempt: '01#1' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(stop.causes[0].why, 'abandoned');
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 1);
});

test('a reservation never sent within its period is needs-human, never sent again by the code', () => {
  const staged = stage();
  dispatchOne(staged);
  const lines = fs.readFileSync(staged.ledger, 'utf8').trimEnd().split('\n').map((line) => JSON.parse(line));
  for (const row of lines) if (row.record === 'claim' && row.kind === 'attempt') row.data.at -= 24 * 3600 * 1000;
  fs.writeFileSync(staged.ledger, lines.map((row) => JSON.stringify(row)).join('\n') + '\n');
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'reservation-expired');
});

test('the same response recorded twice is one record and a different one is a conflict that stops', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const file = slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }));
  const again = record(staged, { kind: 'response', attempt, reply: replyOf('ok', file) });
  assert.match(again.out, /duplicate/);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
  record(staged, { kind: 'response', attempt, reply: replyOf('blocked', file) });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'conflicting-results');
});

test('records that name no such attempt or come out of order are refused', () => {
  const staged = stage();
  refused(recordRaw(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-1' }), /no attempt 01#1/, 'sent with no reservation');
  dispatchOne(staged);
  refused(recordRaw(staged, { kind: 'response', attempt: '01#1', reply: replyOf('ok', '-') }), /never recorded as sent/, 'response before sent');
  refused(recordRaw(staged, { kind: 'judgement', attempt: '01#1', accept: true, reason: 'x' }), /not awaiting a judgement/, 'judgement before a response');
  misused(recordRaw(staged, { kind: 'sent', attempt: '01#1', call_id: '' }), /call_id/, 'sent without a call id');
  misused(recordRaw(staged, { kind: 'nonsense' }), /kind/, 'unknown kind');
});

test('a judgement is recorded once: the same one again is a duplicate and a different one is refused', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  accept(staged, attempt);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  assert.match(recordRaw(staged, { kind: 'judgement', attempt, accept: true, reason: 'meets the item, again' }).out, /duplicate/);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
  refused(recordRaw(staged, { kind: 'judgement', attempt, accept: false, reason: 'changed my mind' }), /already judged accepted: a different judgement is not recorded/, 'second judgement');
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
});

test('a decision is recorded once: the same answer again is a duplicate and a different one is refused', () => {
  const staged = stage();
  const asker = askDecision(staged);
  const answer = { kind: 'decision', attempt: asker, answer: 'use B', option: 'listed', changes_plan: false };
  record(staged, answer);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  assert.match(recordRaw(staged, answer).out, /duplicate/);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
  refused(recordRaw(staged, { ...answer, answer: 'use A' }), /was already answered/, 'another answer');
  refused(recordRaw(staged, { ...answer, changes_plan: true }), /was already answered/, 'another reading of the plan');
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
});

test('every prefix of a finished run replays to a defined state', () => {
  const staged = stage(GATED);
  runTurn(staged);
  runTurn(staged);
  record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' });
  runTurn(staged);
  const lines = fs.readFileSync(staged.ledger, 'utf8').trimEnd().split('\n');
  const known = ['dispatch', 'wait', 'judge', 'deny-scan', 'gate-question', 'stop', 'done', 'replan'];
  for (let count = 2; count <= lines.length; count += 1) {
    const copy = path.join(root, `prefix${++counter}`);
    fs.cpSync(staged.dir, copy, { recursive: true });
    fs.writeFileSync(path.join(copy, 'ledger.jsonl'), lines.slice(0, count).join('\n') + '\n');
    const report = cli(['report', '--run', copy]);
    assert.equal(report.status, 0, `prefix of ${count} lines: ${report.err}`);
    const action = /next=([a-z-]+)/.exec(report.out);
    assert.notEqual(action, null, `prefix of ${count} lines: no next action in ${report.out}`);
    assert.equal(known.includes(action[1]), true, `prefix of ${count} lines: ${action[1]}`);
  }
  const last = cli(['report', '--run', staged.dir]);
  assert.match(last.out, /state=ended/);
});

test('report names what the child said, what the code observed and what the parent decided', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  accept(staged, attempt, false);
  const report = cli(['report', '--run', staged.dir]);
  assert.equal(report.status, 0, report.err);
  assert.match(report.out, /OK report state=stopped turns=3 complete=0/);
  assert.match(report.out, /reported=ok/);
  assert.match(report.out, /judged=rejected/);
});

test('a ledger that does not read is refused and nothing is guessed', () => {
  const staged = stage();
  fs.appendFileSync(staged.ledger, 'not json\n');
  refused(cli(['next', '--run', staged.dir]), /not valid JSON/, 'broken ledger');
});

test('record refuses a field it does not know', () => {
  const staged = stage();
  dispatchOne(staged);
  misused(recordRaw(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-1', extra: 1 }), /unknown field/, 'unknown field');
});

const interruptRows = (staged) => rows(staged).filter((row) => row.record === 'interrupt');
const INTERRUPT = { kind: 'interrupt', evidence: 'user message: stop, I want to add a step' };

test('an interruption with nothing outstanding replans at once and the unstarted turns remain', () => {
  const staged = stage();
  runTurn(staged);
  const result = record(staged, INTERRUPT);
  assert.match(result.out, /next=replan/);
  const action = replanOf(staged);
  assert.deepEqual(action.cause, { interrupt: INTERRUPT.evidence });
  assert.deepEqual(action.remaining.done.map((entry) => entry.turn), ['01']);
  assert.deepEqual(action.remaining.open.map((entry) => [entry.turn, entry.state]), [['02', 'not-started'], ['03', 'not-started']]);
  assert.equal(claimsOf(staged).length, 1, 'nothing new is reserved');
  assert.match(cli(['report', '--run', staged.dir]).out, /state=replan/);
});

test('a sent turn is collected and judged before the replan, and accepted work is not remaining', () => {
  const staged = stage();
  runTurn(staged);
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-02' });
  record(staged, INTERRUPT);
  assert.equal(next(staged).action, 'wait', 'the sent attempt is collected first');
  const file = deliverable(staged, '02', 'execute');
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('ok', slashed(file)) });
  assert.equal(next(staged).action, 'judge');
  accept(staged, '02#1');
  const action = replanOf(staged);
  assert.deepEqual(action.remaining.done.map((entry) => entry.turn), ['01', '02']);
  assert.deepEqual(action.remaining.open.map((entry) => entry.turn), ['03']);
  assert.equal(claimsOf(staged).length, 2);
});

test('an unsent reservation is cancelled with its token before the replan and its turn remains unstarted', () => {
  const staged = stage();
  const reserved = dispatchOne(staged);
  record(staged, INTERRUPT);
  assert.equal(next(staged).action, 'wait');
  record(staged, { kind: 'cancel', attempt: '01#1', token: reserved.token });
  const action = replanOf(staged);
  assert.deepEqual(action.remaining.open.map((entry) => [entry.turn, entry.state]), [['01', 'not-started'], ['02', 'not-started'], ['03', 'not-started']]);
});

test('a reservation that lands after the interruption is void and its caller gets the replan, not arguments', () => {
  const staged = stage();
  const { nextAction } = require(path.join(scriptsDir, 'exec_ops.js'));
  const result = nextAction(staged.dir, { beforeClaim: () => { record(staged, INTERRUPT); } });
  assert.equal(result.action, 'replan', JSON.stringify(result));
  assert.equal(result.token, undefined);
  const replayed = state.replay(state.readRecords(staged.ledger));
  const late = claimsOf(staged)[0];
  assert.equal(replayed.valid.has(late.id), false, 'the late reservation does not replay as held');
  assert.equal(replanClaims(staged).length, 1);
  assert.deepEqual(result.remaining.open.map((entry) => entry.turn), ['01', '02', '03']);
});

test('a second interruption is one record, also after the replan, and a replan from an answer refuses one', () => {
  const staged = stage();
  runTurn(staged);
  record(staged, INTERRUPT);
  assert.match(record(staged, { kind: 'interrupt', evidence: 'user message: stop again' }).out, /duplicate/);
  replanOf(staged);
  assert.match(record(staged, INTERRUPT).out, /duplicate/);
  assert.equal(interruptRows(staged).length, 1);
  assert.equal(interruptRows(staged)[0].evidence, INTERRUPT.evidence, 'the first one stands');
  const racing = stage();
  state.appendRecord(racing.ledger, { record: 'interrupt', evidence: 'user message: first' });
  state.appendRecord(racing.ledger, { record: 'interrupt', evidence: 'user message: second' });
  assert.deepEqual(replanOf(racing).cause, { interrupt: 'user message: first' }, 'two lines that raced give the first one');
  const other = stage();
  const attempt = askDecision(other, DECISION('stopped'));
  record(other, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  replanOf(other);
  refused(recordRaw(other, INTERRUPT), /re-planned/, 'an interruption after another replan');
});

test('an interruption of a run that was not started or has ended is refused', () => {
  const idle = stage({ started: false });
  refused(recordRaw(idle, INTERRUPT), /not been started/, 'unstarted');
  const staged = stage();
  runTurn(staged);
  runTurn(staged);
  runTurn(staged);
  assert.equal(next(staged).action, 'done');
  refused(recordRaw(staged, INTERRUPT), /ended/, 'ended');
  assert.equal(interruptRows(staged).length, 0);
});

test('a stop reason outranks the interruption and no replan is recorded', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { status: 'failed' });
  record(staged, INTERRUPT);
  assert.equal(next(staged).action, 'stop');
  assert.equal(replanClaims(staged).length, 0);
});

test('a failed execute turn is not recovered once the run is interrupted: its failure report is handed on', () => {
  const staged = stage();
  failAt(staged);
  record(staged, INTERRUPT);
  const action = replanOf(staged);
  assert.equal(openOf(action)['02'].state, 'incomplete');
  assert.equal(openOf(action)['02'].evidence.includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))), true);
  assert.equal(claimsOf(staged).length, 2, 'no diagnosis is reserved');
});

test('a decision question and a gate question are not put once the run is interrupted', () => {
  const asked = stage();
  askDecision(asked);
  assert.equal(next(asked).action, 'decision-question');
  record(asked, INTERRUPT);
  const first = replanOf(asked);
  assert.equal(openOf(first)['02'].state, 'incomplete');
  const gated = stage({ gates: [{ target: '01', holds: ['02'] }] });
  runTurn(gated);
  assert.equal(next(gated).action, 'gate-question');
  record(gated, INTERRUPT);
  const second = replanOf(gated);
  assert.deepEqual(second.remaining.gates.map((entry) => [entry.target, entry.state]), [['01', 'question']]);
});

test('an interruption names its evidence and takes no attempt', () => {
  const staged = stage();
  misused(recordRaw(staged, { kind: 'interrupt' }), /non-empty evidence/, 'no evidence');
  misused(recordRaw(staged, { kind: 'interrupt', evidence: 'user message: stop', attempt: '01#1' }), /unknown field/, 'an attempt');
});

const stemOf = (staged, key, n) => slashed(path.join(staged.dir, `${key}-${n}`));
const pathAt = (staged, key, mode, n) => slashed(deliverablePath(staged.dir, { key, mode }, n));

function stopFile(staged, key, n, { verdict = 'CONFIRMED', cause = 'ended' } = {}) {
  fs.writeFileSync(`${stemOf(staged, key, n)}-stop.json`, JSON.stringify({ stem: stemOf(staged, key, n), facet: 'cc', cause, deadline: 3300, window: 60, task_stop: 'stopped', verdict, reasons: [] }));
}

const judgeFile = (staged, key, n) => fs.writeFileSync(`${stemOf(staged, key, n)}-judge.md`, lf('# Restart judge', 'verdict: allow'));

function sendOnly(staged, action, host = staged.host) {
  for (const entry of action.calls) record(staged, { kind: 'sent', attempt: entry.attempt, call_id: host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
}

const timeBound = (staged, attempt, cause = 'stall') => record(staged, { kind: 'observation', attempt, what: 'time-bound', cause });
const scanClean = (staged, attempt, verdict = 'CLEAN') => record(staged, { kind: 'observation', attempt, what: 'deny-scan', verdict });

function observeStop(staged, key, n, { verdict = 'CONFIRMED', cause = 'ended' } = {}) {
  stopFile(staged, key, n, { verdict, cause });
  record(staged, { kind: 'observation', attempt: `${key}#${n}`, what: 'stop-observed', verdict });
}

function allowRestart(staged, key, n, seconds = 3300) {
  judgeFile(staged, key, n);
  record(staged, { kind: 'observation', attempt: `${key}#${n}`, what: 'restart-judge', verdict: 'ALLOW', seconds });
}

function stalledFirst(staged, { cause = 'stall' } = {}) {
  const action = dispatchOne(staged, cc);
  sendOnly(staged, action);
  timeBound(staged, '01#1', cause);
  return action;
}

const malformed = (staged) => lf(`status: ok; file: ${slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }))}`, 'and then some prose');

test('a Claude Code attempt past its time bound asks for the stop observation instead of waiting', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  sendOnly(staged, action);
  assert.equal(next(staged, cc).action, 'wait');
  timeBound(staged, '01#1');
  const observe = next(staged, cc);
  assert.equal(observe.action, 'stop-observe');
  assert.deepEqual(observe.attempts.map((entry) => ({ attempt: entry.attempt, stem: entry.stem, cause: entry.cause, task_stop: entry.task_stop, desc: entry.desc })), [
    { attempt: '01#1', stem: stemOf(staged, '01', 1), cause: 'ended', task_stop: 'call', desc: `01#1 survey ${path.basename(staged.dir)}` },
  ]);
});

test('a stop observation names the deadline its attempt was sent with, a second attempt the ALLOW seconds', () => {
  const staged = stage({ host: cc });
  const first = stalledFirst(staged);
  assert.equal(next(staged, cc).attempts[0].deadline, first.calls[0].deadline);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  allowRestart(staged, '01', 1, 1234);
  dispatchOne(staged, cc);
  record(staged, { kind: 'sent', attempt: '01#2', call_id: `01#2 survey ${path.basename(staged.dir)}` });
  timeBound(staged, '01#2');
  const observe = next(staged, cc);
  assert.equal(observe.action, 'stop-observe');
  assert.equal(observe.attempts[0].attempt, '01#2');
  assert.equal(observe.attempts[0].deadline, 1234);
});

test('a deadline notice names the deadline as the cause of the stop', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged, { cause: 'deadline' });
  assert.equal(next(staged, cc).attempts[0].cause, 'deadline');
});

test('a time bound is recorded only for a sent Claude Code attempt with no reply', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'stall' }), /never recorded as sent/, 'not sent');
  sendOnly(staged, action);
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'late' }), /cause/, 'unknown cause');
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound' }), /cause/, 'no cause');
  timeBound(staged, '01#1');
  assert.match(record(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'stall' }).out, /duplicate/);
  const before = rows(staged).length;
  record(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'deadline' });
  assert.equal(rows(staged).some((row) => row.record === 'conflict' && row.what === 'time-bound'), true);
  assert.equal(rows(staged).length, before + 1);
});

test('a time bound is refused for a replied attempt and for a Pi attempt', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  sendAndReply(staged, action, { host: cc });
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'stall' }), /already replied/, 'replied');
  const viaPi = stage();
  const sent = dispatchOne(viaPi);
  sendOnly(viaPi, sent, pi);
  refused(recordRaw(viaPi, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'stall' }), /Claude Code/, 'pi');
});

test('a confirmed stop, a clean deny scan and an ALLOW judge give the same turn a second attempt with its own deliverable and the ALLOW deadline', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  stopFile(staged, '01', 1);
  record(staged, { kind: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' });
  const scan = next(staged, cc);
  assert.equal(scan.action, 'deny-scan');
  assert.deepEqual(scan.attempts.map((entry) => entry.attempt), ['01#1']);
  scanClean(staged, '01#1');
  const judge = next(staged, cc);
  assert.equal(judge.action, 'restart-judge');
  assert.deepEqual(judge.attempts.map((entry) => ({ attempt: entry.attempt, stem: entry.stem, deliverable: entry.deliverable })), [
    { attempt: '01#1', stem: stemOf(staged, '01', 1), deliverable: pathAt(staged, '01', 'survey', 1) },
  ]);
  allowRestart(staged, '01', 1, 1234);
  const again = dispatchOne(staged, cc);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['01#2']);
  assert.equal(again.calls[0].deadline, 1234);
  assert.equal(again.calls[0].restart_of, '01#1');
  assert.equal(again.calls[0].args.description, `01#2 survey ${path.basename(staged.dir)}`);
  assert.equal(again.calls[0].args.prompt.includes(`Write your deliverable to: ${pathAt(staged, '01', 'survey', 2)}`), true);
  assert.equal(pathAt(staged, '01', 'survey', 2).endsWith('/01-survey-attempt2.md'), true);
});

test('every dispatched call names the deliverable its prompt names, inserted and second attempts included', () => {
  const staged = stage();
  const first = dispatchOne(staged);
  assert.equal(first.calls[0].deliverable, pathAt(staged, '01', 'survey', 1));
  assert.equal(first.calls[0].args.task.includes(`Write your deliverable to: ${first.calls[0].deliverable}`), true);
  const failed = stage();
  failAt(failed);
  const debug = dispatchOne(failed);
  assert.equal(debug.calls[0].deliverable, pathAt(failed, '02a', 'debug', 1));
  const stalled = stage({ host: cc });
  stalledFirst(stalled);
  observeStop(stalled, '01', 1);
  scanClean(stalled, '01#1');
  allowRestart(stalled, '01', 1, 1234);
  const again = dispatchOne(stalled, cc);
  assert.equal(again.calls[0].deliverable, pathAt(stalled, '01', 'survey', 2));
  assert.equal(again.calls[0].args.prompt.includes(`Write your deliverable to: ${again.calls[0].deliverable}`), true);
});

test('the second attempt is the work of its item: its deliverable is the input of the next turn', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  allowRestart(staged, '01', 1);
  dispatchOne(staged, cc);
  record(staged, { kind: 'sent', attempt: '01#2', call_id: `01#2 survey ${path.basename(staged.dir)}` });
  const second = pathAt(staged, '01', 'survey', 2);
  fs.writeFileSync(second, lf('# Report', 'done', '', '## Verification', 'ran the suite: 12 passed'));
  record(staged, { kind: 'response', attempt: '01#2', reply: replyOf('ok', second) });
  accept(staged, '01#2', true, cc);
  const action = dispatchOne(staged, cc);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02#1']);
  assert.equal(action.calls[0].args.prompt.includes(`Context to read: ${second}`), true);
});

test('a malformed reply on Claude Code is scanned, then its stop is observed with the turn already ended', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  sendAndReply(staged, action, { host: cc, reply: malformed(staged) });
  assert.equal(next(staged, cc).action, 'deny-scan');
  scanClean(staged, '01#1');
  const observe = next(staged, cc);
  assert.equal(observe.action, 'stop-observe');
  assert.equal(observe.attempts[0].task_stop, 'completed');
  assert.equal(observe.attempts[0].cause, 'ended');
  observeStop(staged, '01', 1);
  assert.equal(next(staged, cc).action, 'restart-judge');
  allowRestart(staged, '01', 1);
  assert.deepEqual(dispatchOne(staged, cc).calls.map((entry) => entry.attempt), ['01#2']);
});

test('an unconfirmed stop is never run again and says so', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  observeStop(staged, '01', 1, { verdict: 'UNCONFIRMED' });
  scanClean(staged, '01#1');
  const stop = next(staged, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'stop-unconfirmed');
  assert.equal(stop.causes[0].effective, 'needs-human');
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }), /confirmed/, 'judge after an unconfirmed stop');
});

test('a stop at the deadline is never run again', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged, { cause: 'deadline' });
  observeStop(staged, '01', 1, { cause: 'deadline' });
  scanClean(staged, '01#1');
  const stop = next(staged, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'deadline');
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }), /deadline/, 'judge after a deadline stop');
});

test('a denial on an attempt the parent stopped is needs-human, on an attempt that was never stopped it is blocked', () => {
  const stopped = stage({ host: cc });
  stalledFirst(stopped);
  observeStop(stopped, '01', 1);
  scanClean(stopped, '01#1', 'DENIED');
  const first = next(stopped, cc);
  assert.equal(first.action, 'stop');
  assert.equal(first.causes[0].why, 'stop-not-denial');
  assert.equal(first.causes[0].effective, 'needs-human');
  const ended = stage({ host: cc });
  const action = dispatchOne(ended, cc);
  sendAndReply(ended, action, { host: cc, reply: malformed(ended) });
  scanClean(ended, '01#1', 'DENIED');
  const second = next(ended, cc);
  assert.equal(second.action, 'stop');
  assert.equal(second.causes[0].effective, 'blocked');
});

test('a refused judge stops the run with needs-human', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  record(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'REFUSED' });
  const stop = next(staged, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'restart-refused');
  assert.equal(stop.causes[0].effective, 'needs-human');
});

test('a second attempt that aborts is observed, then refused for good', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  allowRestart(staged, '01', 1);
  dispatchOne(staged, cc);
  record(staged, { kind: 'sent', attempt: '01#2', call_id: `01#2 survey ${path.basename(staged.dir)}` });
  record(staged, { kind: 'response', attempt: '01#2', reply: malformed(staged) });
  scanClean(staged, '01#2');
  const observe = next(staged, cc);
  assert.equal(observe.action, 'stop-observe');
  assert.equal(observe.attempts[0].stem, stemOf(staged, '01', 2));
  observeStop(staged, '01', 2);
  const stop = next(staged, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'restart-cap');
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#2', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }), /second attempt|once/, 'judge for a second attempt');
  assert.equal(claimsOf(staged).length, 2);
});

test('a reply in hand before the stop observation classifies the turn; one after it is late and stops the run', () => {
  const inHand = stage({ host: cc });
  stalledFirst(inHand);
  const file = deliverable(inHand, '01', 'survey');
  record(inHand, { kind: 'response', attempt: '01#1', reply: replyOf('ok', slashed(file)) });
  refused(recordRaw(inHand, { kind: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' }), /classif|well-formed|reply/, 'stop of a classified reply');
  assert.equal(next(inHand, cc).action, 'deny-scan');
  scanClean(inHand, '01#1');
  assert.equal(next(inHand, cc).action, 'judge');

  const late = stage({ host: cc });
  stalledFirst(late);
  observeStop(late, '01', 1);
  const lateFile = deliverable(late, '01', 'survey');
  const answered = record(late, { kind: 'response', attempt: '01#1', reply: replyOf('ok', slashed(lateFile)) });
  assert.match(answered.out, /late/);
  const stop = next(late, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'late-reply');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(claimsOf(late).length, 1);
});

test('on Pi an aborted attempt cannot be stopped and observed, so it stops with needs-human', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { reply: malformed(staged) });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'stop-unconfirmable');
  assert.equal(stop.causes[0].effective, 'needs-human');
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' }), /Claude Code/, 'stop on pi');
});

test('the stop and judge observations are checked against the records the helpers wrote', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' }), /stop record/, 'no stop record');
  stopFile(staged, '01', 1, { verdict: 'UNCONFIRMED' });
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' }), /UNCONFIRMED/, 'record disagrees');
  stopFile(staged, '01', 1, { verdict: 'CONFIRMED', cause: 'deadline' });
  fs.rmSync(`${stemOf(staged, '01', 1)}-stop.json`);
  stopFile(staged, '01', 1, { verdict: 'CONFIRMED', cause: 'deadline' });
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' }), /cause/, 'cause differs');
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'stop-observed' }), /verdict/, 'no verdict');
  fs.rmSync(`${stemOf(staged, '01', 1)}-stop.json`);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }), /judge record/, 'no judge record');
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW' }), /seconds/, 'no seconds');
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'REFUSED', seconds: 3300 }), /seconds/, 'seconds on a refusal');
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'MAYBE' }), /verdict/, 'unknown verdict');
});

test('the judge is asked only after the stop is observed and the deny scan is clean', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  judgeFile(staged, '01', 1);
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }), /stop/, 'before the stop');
  observeStop(staged, '01', 1);
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }), /deny scan/, 'before the scan');
  scanClean(staged, '01#1');
  record(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 });
  assert.match(record(staged, { kind: 'observation', attempt: '01#1', what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 }).out, /duplicate/);
});

test('an inserted turn that aborts is run again as the same inserted turn with its own deliverable', () => {
  const staged = stage({ host: cc });
  runTurn(staged, cc);
  const action = dispatchOne(staged, cc);
  sendAndReply(staged, action, { status: 'failed', body: FAILURE, host: cc });
  scanClean(staged, '02#1');
  const debug = dispatchOne(staged, cc);
  assert.deepEqual(debug.calls.map((entry) => entry.attempt), ['02a#1']);
  sendOnly(staged, debug);
  timeBound(staged, '02a#1');
  assert.equal(next(staged, cc).attempts[0].stem, stemOf(staged, '02a', 1));
  observeStop(staged, '02a', 1);
  scanClean(staged, '02a#1');
  allowRestart(staged, '02a', 1);
  const again = dispatchOne(staged, cc);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['02a#2']);
  assert.equal(again.calls[0].mode, 'debug');
  assert.equal(again.calls[0].restart_of, '02a#1');
  assert.equal(again.calls[0].args.prompt.includes('mode: debug'), true);
  assert.equal(again.calls[0].args.prompt.includes(`Write your deliverable to: ${pathAt(staged, '02a', 'debug', 2)}`), true);
  assert.equal(again.calls[0].args.prompt.includes(`Context to read: ${pathAt(staged, '02', 'execute', 1)}`), true);
});

test('a stalled attempt in a parallel group is observed while its sibling still runs', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ host: cc, turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  const action = dispatchOne(staged, cc);
  sendOnly(staged, action);
  assert.equal(next(staged, cc).action, 'wait');
  timeBound(staged, '01#1');
  const observe = next(staged, cc);
  assert.equal(observe.action, 'stop-observe');
  assert.deepEqual(observe.attempts.map((entry) => entry.attempt), ['01#1']);
});

test('a restart is counted as an extra attempt and the ledger of a restarted run audits clean', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  allowRestart(staged, '01', 1);
  dispatchOne(staged, cc);
  record(staged, { kind: 'sent', attempt: '01#2', call_id: `01#2 survey ${path.basename(staged.dir)}` });
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 0, audited.out + audited.err);
  assert.match(costLine(staged, 'Launches'), /retries 1/);
});

test('a reservation of a second attempt with no ALLOW judge before it is a finding of the audit', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  state.claim(staged.ledger, { kind: 'attempt', keys: ['01#2'], data: { at: Date.now(), harness: 'cc', group: null }, withToken: true });
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 1);
  assert.match(audited.out, /reserved 01#2, but the plan allowed/);
});

test('a denial found after the parent stopped an attempt is shown as needs-human even when its reply arrived in time', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  const file = deliverable(staged, '01', 'survey');
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('ok', slashed(file)) });
  scanClean(staged, '01#1', 'DENIED');
  const stop = next(staged, cc);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'stop-not-denial');
  const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env);
  assert.match(report.out, /\| 01#1 \| reported=ok \| effective=needs-human \|/);
});

test('a restart of an inserted turn takes the binding of the turn it belongs to', () => {
  const deep = { ...SELECTION.cc, model: 'opus', grounds: 'profile ultra' };
  const turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'], selection: 'deep', deadline: 900 }, { key: '03', mode: 'review-dev', inputs: ['02'] }];
  const staged = stage({ host: cc, turns, selections: { deep } });
  runTurn(staged, cc);
  const failed = dispatchOne(staged, cc);
  sendAndReply(staged, failed, { status: 'failed', body: FAILURE, host: cc });
  scanClean(staged, '02#1');
  const debug = dispatchOne(staged, cc);
  sendAndReply(staged, debug, { host: cc });
  scanClean(staged, '02a#1');
  const reexecute = dispatchOne(staged, cc);
  assert.deepEqual(reexecute.calls.map((entry) => entry.attempt), ['02b#1']);
  sendOnly(staged, reexecute);
  timeBound(staged, '02b#1');
  observeStop(staged, '02b', 1);
  scanClean(staged, '02b#1');
  allowRestart(staged, '02b', 1);
  const again = next(staged);
  assert.equal(again.action, 'dispatch');
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['02b#2']);
  assert.equal(again.calls[0].args.model, 'opus');
  assert.equal(again.calls[0].deadline, 3300, 'the restart carries the seconds the ALLOW line gave');
  assert.equal(again.calls[0].kind, 'recovery-reexecute');
});

const launchRefused = (staged, attempt, reason, detail = 'the host said it did not start the turn') => record(staged, { kind: 'observation', attempt, what: 'launch-refused', reason, detail });
const textOf = (entry) => entry.args.task ?? entry.args.prompt;

for (const host of [pi, cc]) {
  for (const reason of ['permission', 'unavailable']) {
    test(`a launch the host refused for ${reason} on ${host.harness} is blocked, carries the host's words and is never sent again`, () => {
      const staged = stage({ host });
      dispatchOne(staged, host);
      launchRefused(staged, '01#1', reason, 'denied by the permission layer');
      const stop = next(staged, host);
      assert.equal(stop.action, 'stop');
      assert.deepEqual(stop.causes.map((entry) => ({ attempt: entry.attempt, why: entry.why, effective: entry.effective, reason: entry.reason, detail: entry.detail })), [
        { attempt: '01#1', why: 'launch-refused', effective: 'blocked', reason, detail: 'denied by the permission layer' },
      ]);
      assert.equal(claimsOf(staged).length, 1);
    });
  }

  test(`a launch rejected with no permission cause on ${host.harness} is run again once, as the next attempt with its own deliverable`, () => {
    const staged = stage({ host });
    dispatchOne(staged, host);
    launchRefused(staged, '01#1', 'rejected', 'model value outside the allowed list');
    const again = dispatchOne(staged, host);
    assert.deepEqual(again.calls.map((entry) => entry.attempt), ['01#2']);
    assert.equal(again.calls[0].relaunch_of, '01#1');
    assert.equal(again.calls[0].deadline, 1800, 'a launch run again keeps the deadline the plan fixed');
    assert.equal(textOf(again.calls[0]).includes(`Write your deliverable to: ${pathAt(staged, '01', 'survey', 2)}`), true);
    launchRefused(staged, '01#2', 'rejected');
    const stop = next(staged, host);
    assert.equal(stop.action, 'stop');
    assert.equal(stop.causes[0].why, 'relaunch-cap');
    assert.equal(stop.causes[0].effective, 'needs-human');
    assert.equal(claimsOf(staged).length, 2);
  });
}

test('the run again of a rejected launch is the work of its item: the next turn reads its deliverable', () => {
  const staged = stage();
  dispatchOne(staged);
  launchRefused(staged, '01#1', 'rejected');
  const again = dispatchOne(staged);
  sendAndReply(staged, again);
  accept(staged, '01#2');
  const second = dispatchOne(staged);
  assert.deepEqual(second.calls.map((entry) => entry.attempt), ['02#1']);
  assert.equal(second.calls[0].args.task.includes(`Context to read: ${pathAt(staged, '01', 'survey', 2)}`), true);
});

test('a launch refused because the resolution changed stops the run and replans, and --auto never grants the next plan', () => {
  const staged = stage({ auto: 2 });
  runTurn(staged);
  dispatchOne(staged);
  launchRefused(staged, '02#1', 'stale', 'resolution host-ref-x was replaced by host-ref-y');
  const replan = next(staged);
  assert.equal(replan.action, 'replan');
  assert.deepEqual(replan.cause, { stale_plan: '02#1', detail: 'resolution host-ref-x was replaced by host-ref-y' });
  assert.deepEqual(replan.auto, { limit: 2, used: 0, granted: false });
  assert.deepEqual(replan.remaining.done.map((entry) => entry.turn), ['01']);
  const open = openOf(replan);
  assert.equal(open['02'].state, 'not-started');
  assert.equal(open['03'].state, 'not-started');
  assert.equal(replanClaims(staged).length, 1);
  assert.match(fs.readFileSync(replan.remaining_file, 'utf8'), /host-ref-y/);
  assert.match(cli(['report', '--run', staged.dir]).out, /state=replan/);
});

test('a stale launch in a parallel group is replanned only after the running sibling is collected', () => {
  const turns = [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
  launchRefused(staged, '01#1', 'stale', 'resolution changed');
  const waiting = next(staged);
  assert.equal(waiting.action, 'wait');
  assert.deepEqual(waiting.attempts.map((entry) => entry.attempt), ['02#1']);
  const file = deliverable(staged, '02', 'survey');
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('ok', slashed(file)) });
  accept(staged, '02#1');
  const replan = next(staged);
  assert.equal(replan.action, 'replan');
  assert.deepEqual(replan.remaining.done.map((entry) => entry.turn), ['02']);
  assert.equal(openOf(replan)['01'].state, 'not-started');
});

test('a launch refusal needs a known reason and the host\'s words, and is recorded once', () => {
  const staged = stage();
  dispatchOne(staged);
  const base = { kind: 'observation', attempt: '01#1', what: 'launch-refused' };
  misused(recordRaw(staged, { ...base, reason: 'nope', detail: 'x' }), /reason/, 'unknown reason');
  misused(recordRaw(staged, { ...base, reason: 'rejected' }), /detail/, 'no detail');
  misused(recordRaw(staged, { ...base, reason: 'rejected', detail: '   ' }), /detail/, 'blank detail');
  misused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'time-bound', cause: 'stall', reason: 'rejected' }), /takes no reason/, 'reason on another fact');
  launchRefused(staged, '01#1', 'rejected');
  assert.match(record(staged, { ...base, reason: 'rejected', detail: 'again' }).out, /duplicate/);
  record(staged, { ...base, reason: 'permission', detail: 'a different class' });
  assert.equal(rows(staged).some((row) => row.record === 'conflict' && row.what === 'launch-refused'), true);
  assert.equal(next(staged).causes[0].why, 'conflicting-results');
});

test('a launch refusal is refused for an attempt that replied, and a refused attempt takes no send, cancel, abandon or response', () => {
  const replied = stage();
  sendAndReply(replied, dispatchOne(replied));
  refused(recordRaw(replied, { kind: 'observation', attempt: '01#1', what: 'launch-refused', reason: 'rejected', detail: 'x' }), /already replied/, 'replied');
  const staged = stage();
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  launchRefused(staged, '01#1', 'rejected');
  refused(recordRaw(staged, { kind: 'response', attempt: '01#1', reply: replyOf('ok', 'x') }), /refused/, 'response');
  refused(recordRaw(staged, { kind: 'cancel', attempt: '01#1', token: 't' }), /refused at launch/, 'cancel');
  refused(recordRaw(staged, { kind: 'abandon', attempt: '01#1' }), /refused/, 'abandon');
  refused(recordRaw(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-b' }), /refused/, 'sent');
});

test('an attempt that already hit its time bound started, so no launch refusal is recorded for it', () => {
  const staged = stage({ host: cc });
  stalledFirst(staged);
  refused(recordRaw(staged, { kind: 'observation', attempt: '01#1', what: 'launch-refused', reason: 'rejected', detail: 'x' }), /started/, 'time bound');
});

test('a refused launch is not a launch: the report counts it apart and the audit passes the run again', () => {
  const staged = stage();
  dispatchOne(staged);
  launchRefused(staged, '01#1', 'rejected');
  sendAndReply(staged, dispatchOne(staged));
  assert.equal(costLine(staged, 'Launches'), '- Launches: 1 (planned 1, retries 0, inserted 0)');
  assert.equal(costLine(staged, 'Not launches'), '- Not launches: 0 cancelled, 0 reserved and not sent, 0 with unknown start, 1 refused at launch');
  assert.match(cli(['report', '--run', staged.dir]).out, /\| 01 \| survey \| refused \| 01#1 \|/);
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 0, audited.out + audited.err);
});

function mutant(file, original, replacement) {
  const source = fs.readFileSync(path.join(scriptsDir, file), 'utf8');
  assert.equal(source.includes(original), true, `the mutation target is missing: ${original}`);
  const dir = path.join(root, `mutant${++counter}`);
  fs.mkdirSync(dir);
  for (const name of fs.readdirSync(scriptsDir)) {
    if (name.endsWith('.js') || name.endsWith('.json')) fs.copyFileSync(path.join(scriptsDir, name), path.join(dir, name));
  }
  fs.writeFileSync(path.join(dir, file), source.replace(original, () => replacement));
  return dir;
}

test('control: returning the arguments without checking the claim lets the loser dispatch', () => {
  const dir = mutant('exec_ops.js', 'if (!result.won) return lostClaim(run);', 'if (false) return lostClaim(run);');
  const staged = stage();
  const { nextAction } = require(path.join(dir, 'exec_ops.js'));
  const result = nextAction(staged.dir, {
    beforeClaim: () => { state.claim(staged.ledger, { kind: 'attempt', keys: ['01#1'], data: { at: Date.now(), harness: 'pi' }, withToken: true }); },
  });
  assert.equal(result.action, 'dispatch');
});

test('control: without the deny-scan gate a Claude Code reply is judged unscanned', () => {
  const dir = mutant('exec_state.js', 'needsScan: attempt.claim.data.harness === "cc",', 'needsScan: false,');
  const staged = stage({ host: cc });
  const action = dispatchOne(staged, cc);
  sendAndReply(staged, action, { host: cc });
  const result = cli(['report', '--run', staged.dir], dir);
  assert.match(result.out, /next=judge/);
});

test('control: replanning without judging complete work leaves accepted work remaining', () => {
  const dir = mutant('exec_state.js', 'view.effective === "needs-decision" && view.decision !== null', 'false && view.decision !== null');
  const staged = stage();
  const attempt = askDecision(staged);
  record(staged, { kind: 'decision', attempt, answer: 'drop the review', option: 'listed', changes_plan: true });
  assert.match(cli(['report', '--run', staged.dir], dir).out, /next=replan/);
});

test('control: reading the status from anywhere in the reply accepts a mispositioned line', () => {
  const dir = mutant('exec_state.js', 'const last = lines[lines.length - 1];', 'const last = lines.find((line) => /^status: /.test(line)) ?? "";');
  const staged = stage();
  const action = dispatchOne(staged);
  const file = slashed(deliverablePath(staged.dir, { key: '01', mode: 'survey' }));
  sendAndReply(staged, action, { reply: lf(`status: ok; file: ${file}`, 'trailing prose') });
  const result = cli(['report', '--run', staged.dir], dir);
  assert.match(result.out, /next=judge/);
});

const DEEP = {
  pi: { ...SELECTION.pi, model: 'pi-claude-agent-sdk/opus', thinking: { state: 'fixed', value: 'xhigh' }, resolutionRef: 'host-ref-deep', grounds: 'profile ultra' },
  cc: { ...SELECTION.cc, model: 'opus', grounds: 'profile ultra' },
};
const DEEP_TURNS = (extra = {}) => [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'], selection: 'deep', deadline: 900, ...extra },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];

test('next takes no host file: the plan fixes the harness, the agent, the binding and the deadline', () => {
  const staged = stage();
  const file = path.join(staged.dir, 'host.json');
  fs.writeFileSync(file, JSON.stringify(pi));
  misused(cli(['next', '--run', staged.dir, '--host', file], scriptsDir, staged.env), /unknown argument: --host/, 'host file');
  assert.equal(claimsOf(staged).length, 0);
});

test('every dispatched call names the deadline of its turn, and on Pi it is also the timeout of the call', () => {
  const staged = stage({ turns: DEEP_TURNS(), selections: { deep: DEEP.pi } });
  const first = runTurn(staged).calls[0];
  assert.deepEqual([first.deadline, first.args.timeout, first.args.expectedResolution], [1800, 1800, 'host-ref-x']);
  const second = runTurn(staged).calls[0];
  assert.deepEqual([second.deadline, second.args.timeout, second.args.expectedResolution], [900, 900, 'host-ref-deep']);
});

test('on Claude Code the call carries the alias of its selection and the deadline rides beside the call, for the watchdog', () => {
  const staged = stage({ host: cc, turns: DEEP_TURNS(), selections: { deep: DEEP.cc } });
  const first = runTurn(staged).calls[0];
  assert.deepEqual([first.deadline, first.args.model, first.args.timeout], [1800, 'sonnet', undefined]);
  const second = runTurn(staged).calls[0];
  assert.deepEqual([second.deadline, second.args.model], [900, 'opus']);
});

for (const host of [pi, cc]) {
  test(`a diagnosis and a re-implementation run on the binding and the deadline of the turn that failed on ${host.harness}, a diagnosis as the default agent`, () => {
    const staged = stage({ host, turns: DEEP_TURNS({ agent: 'builder' }), selections: { deep: DEEP[host.harness] } });
    failAt(staged);
    if (host.harness === 'cc') scanClean(staged, '02#1');
    const debug = dispatchOne(staged).calls[0];
    const bindingOf = (entry) => (host.harness === 'pi' ? [entry.args.expectedResolution, entry.args.timeout, entry.deadline] : [entry.args.model, undefined, entry.deadline]);
    const wanted = host.harness === 'pi' ? ['host-ref-deep', 900, 900] : ['opus', undefined, 900];
    assert.equal(debug.kind, 'recovery-debug');
    assert.deepEqual(bindingOf(debug), wanted);
    assert.equal(debug.args.agent ?? debug.args.subagent_type, 'general-purpose');
    sendAndReply(staged, { calls: [debug] });
    if (host.harness === 'cc') scanClean(staged, debug.attempt);
    const rerun = dispatchOne(staged).calls[0];
    assert.equal(rerun.kind, 'recovery-reexecute');
    assert.deepEqual(bindingOf(rerun), wanted);
    assert.equal(rerun.args.agent ?? rerun.args.subagent_type, 'builder');
  });
}

test('a launch run again after a rejection resends the binding the plan approved, the same reference, timeout and agent', () => {
  const staged = stage({ turns: DEEP_TURNS({ agent: 'builder' }), selections: { deep: DEEP.pi } });
  runTurn(staged);
  const first = dispatchOne(staged).calls[0];
  launchRefused(staged, '02#1', 'rejected', 'the model value was refused');
  const again = dispatchOne(staged).calls[0];
  assert.equal(again.attempt, '02#2');
  for (const field of ['expectedResolution', 'timeout', 'agent']) assert.equal(again.args[field], first.args[field], field);
  assert.equal(again.deadline, first.deadline);
});
const execState = require(path.join(scriptsDir, 'exec_state.js'));

function everyPrefixDecides(staged) {
  const entries = state.readRecords(staged.ledger);
  let decided = 0;
  for (let count = 1; count <= entries.length; count += 1) {
    const loaded = execState.loadRun(staged.dir, entries.slice(0, count));
    if (!loaded.started) continue;
    const action = execState.decide(loaded).action;
    assert.equal(typeof action === 'string' && action !== '', true, 'prefix of ' + count + ' lines decides nothing');
    decided += 1;
  }
  assert.equal(decided > 0, true, 'no prefix of the run was started');
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 0, audited.out + audited.err);
}

test('a gated and a recovered Pi run: every record sent a second time changes nothing, and every prefix decides', () => {
  const gated = stage(GATED);
  twice(() => {
    runTurn(gated);
    runTurn(gated);
    record(gated, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' });
    runTurn(gated);
  });
  everyPrefixDecides(gated);
  const recovered = stage();
  twice(() => {
    failAt(recovered);
    runInserted(recovered, '02a#1');
    runInserted(recovered, '02b#1', { judge: true });
    runTurn(recovered);
  });
  everyPrefixDecides(recovered);
});

test('a Pi run with a human decision, a launch refused and run again, a parent step and an interruption: the same', () => {
  const decided = stage();
  twice(() => {
    const asker = askDecision(decided);
    record(decided, { kind: 'decision', attempt: asker, answer: 'use B', option: 'listed', changes_plan: false });
    accept(decided, asker, true);
    runTurn(decided);
  });
  everyPrefixDecides(decided);
  const refused = stage();
  twice(() => {
    dispatchOne(refused);
    launchRefused(refused, '01#1', 'rejected', 'the host did not start the turn');
    const again = dispatchOne(refused);
    sendAndReply(refused, again);
    accept(refused, '01#2', true);
    runTurn(refused);
    runTurn(refused);
  });
  everyPrefixDecides(refused);
  const parent = parentStaged();
  twice(() => {
    const action = toParentStep(parent);
    beginParent(parent, action.attempt);
    parentReport(parent);
    assert.equal(endParent(parent, action.attempt, { gist: 'done' }).status, 0);
    runTurn(parent);
  });
  everyPrefixDecides(parent);
  const interrupted = stage();
  twice(() => {
    runTurn(interrupted);
    record(interrupted, INTERRUPT);
  });
  everyPrefixDecides(interrupted);
});

test('a Claude Code run with scans, a stalled attempt, its stop, its judge and its restart: the same', () => {
  const staged = stage({ host: cc });
  twice(() => {
    stalledFirst(staged);
    observeStop(staged, '01', 1);
    scanClean(staged, '01#1');
    allowRestart(staged, '01', 1);
    const second = dispatchOne(staged);
    sendAndReply(staged, second);
    accept(staged, '01#2', true);
    runTurn(staged);
    runTurn(staged);
  });
  everyPrefixDecides(staged);
});

test('two siblings of a parallel group answering in either order give the same state', () => {
  const turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'survey', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['01', '02'] }];
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
  const outcome = (order) => {
    const staged = stage({ turns, items, groups: [['01', '02'], ['03']], doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both') });
    const action = dispatchOne(staged);
    for (const attempt of order) {
      const entry = action.calls.find((call) => call.attempt === attempt);
      sendAndReply(staged, { calls: [entry] });
    }
    for (const attempt of order) accept(staged, attempt, true);
    const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
    everyPrefixDecides(staged);
    return { next: /next=([a-z-]+)/.exec(report)[1], table: report.split('\n').filter((line) => /^\|/.test(line)).sort() };
  };
  assert.deepEqual(outcome(['01#1', '02#1']), outcome(['02#1', '01#1']));
});
NODE
