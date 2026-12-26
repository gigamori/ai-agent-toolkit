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
  pi: { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, grounds: 'profile pro' },
  cc: { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'sonnet', thinking: { state: 'undisclosed' }, grounds: 'profile pro' },
};

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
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
    host: { harness: host.harness, agent: host.agent, deadline: host.timeout ?? 1800, ...(host.harness === 'pi' ? { environment: ENV_ABSENT } : {}) },
    selections: { pro: selection, ...extra },
    route: ROUTE,
    agents: input.agents ?? agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro', effort: 'effort' in turn ? turn.effort : 'pro' })),
  };
}

const ccConfig = path.join(root, 'cc-config');
const childEnv = (env = {}) => ({ ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '', CLAUDE_CONFIG_DIR: ccConfig, ...env });
const sessionEnv = (host, n) => (host.harness === 'cc' ? { CLAUDE_CODE_SESSION_ID: `sess-${n}`, PI_SESSION_ID: '' } : { CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: `pi-sess-${n}` });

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

function gateBasis(text, items, gate) {
  const index = items.findIndex((row) => row.turns.includes(gate.target ?? gate.holds[0]));
  const prefix = `${index + 1}. `;
  const line = text.split('\n').find((entry) => entry.startsWith(prefix));
  return line.slice(prefix.length).replace(/\s*\((from|split|when): .*$/, '').trim();
}

function stage({ turns = SERIAL, items, groups, gates, started = true, doc = DOC, steps, kind = 'user-plan', auto, decider, flags: given, ws, at, host = pi, selections, env: given_env } = {}) {
  const dir = at ?? path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const flags = [...(given ?? []), ...(auto === undefined ? [] : [`--auto=${auto}`]), ...(decider === undefined ? [] : [`--decider=${decider}`])];
  fs.writeFileSync(path.join(dir, 'request.md'), lf('# Request', ...(flags.length === 0 ? [] : [flags.join(' ')]), 'run the plan'));
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const stepsFile = path.join(dir, 'steps.md');
  if (steps !== undefined) fs.writeFileSync(stepsFile, steps);
  const input = bound({
    plan: 'r0', approvalRef: 'ap1',
    source: steps === undefined ? { kind: 'document', file: slashed(file), heading_line: 1 }
      : { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(file), heading_line: 1 } },
    items: items ?? [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns,
  }, host, selections);
  if (groups !== undefined) input.groups = groups;
  if (gates !== undefined) input.gates = gates.map((gate) => ({ basis: gateBasis(steps ?? doc, input.items, gate), ...gate }));
  input.flags = flags;
  if (ws !== undefined) input.ws = ws;
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const env = given_env ?? sessionEnv(host, counter);
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  const staged = { dir, ledger: path.join(dir, 'ledger.jsonl'), host, env, hash, table: init.out };
  if (started) {
    const evidence = kind === 'auto-invocation' ? /^(?:Continues|Start): .*$/m.exec(init.out)[0] : 'user message: run r0';
    if (kind === 'user-plan') fs.writeFileSync(path.join(dir, 'approval.md'), evidence);
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', kind], scriptsDir, env);
    assert.equal(approved.status, 0, approved.err);
  }
  return staged;
}

function begin(staged, { approval = 'user-plan', evidence = 'user message: run r0', until = null, released = [], flags = [] } = {}) {
  state.claim(staged.ledger, { kind: 'start', keys: ['r0'], data: { approval, evidence, hash: staged.hash, session: staged.env.CLAUDE_CODE_SESSION_ID || staged.env.PI_SESSION_ID, at: Date.now(), until, released, flags } });
}

function inSession(staged, work) {
  const names = ['CLAUDE_CODE_SESSION_ID', 'PI_SESSION_ID'];
  const saved = names.map((name) => process.env[name]);
  Object.assign(process.env, staged.env);
  try {
    return work();
  } finally {
    names.forEach((name, index) => { if (saved[index] === undefined) delete process.env[name]; else process.env[name] = saved[index]; });
  }
}

function parsed(result) {
  const lines = result.out.trim().split('\n');
  return lines.length > 1 ? JSON.parse(lines[1]) : null;
}

const ledgerText = (staged) => fs.readFileSync(staged.ledger, 'utf8');

function returnedBy(result) {
  const lines = result.out.split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at < 0 ? null : JSON.parse(lines[at + 1]);
}

function remember(staged, action) {
  if (action === null || action.action !== 'dispatch') return action;
  staged.calls = staged.calls ?? new Map();
  for (const call of action.calls) staged.calls.set(call.attempt, call);
  staged.latest = action.calls[action.calls.length - 1];
  return action;
}

function unread(staged, action) {
  assert.notEqual(action == null ? null : action.action, 'read', `next returned a read: ${JSON.stringify(action)}`);
  return action;
}

function next(staged) {
  const held = staged.returned ?? null;
  staged.returned = null;
  if (held !== null && held.ledger === ledgerText(staged)) return remember(staged, unread(staged, held.action));
  const result = cli(['next', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return remember(staged, unread(staged, parsed(result)));
}

function submit(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  return cli(['record', '--run', staged.dir, '--input', file], scriptsDir, staged.env);
}

const stillReserved = (held, action) => held !== null && held.action.action === 'dispatch' && action !== null && action.action === 'wait'
  && held.action.calls.every((call) => action.attempts.some((entry) => entry.attempt === call.attempt && entry.phase === 'reserved'));

function recordRaw(staged, body) {
  const result = submit(staged, body);
  if (result.status === 0) {
    const action = returnedBy(result);
    const held = staged.returned ?? null;
    staged.returned = stillReserved(held, action) ? { action: held.action, ledger: ledgerText(staged) } : action === null ? null : { action, ledger: ledgerText(staged) };
  }
  return result;
}

let doubling = false;

function record(staged, body) {
  const result = recordRaw(staged, body);
  assert.equal(result.status, 0, `record ${body.kind} failed: ${result.err}`);
  if (doubling) {
    const named = `${body.kind}${body.what === undefined ? '' : ` ${body.what}`}${body.phase === undefined ? '' : ` ${body.phase}`}`;
    const before = fs.readFileSync(staged.ledger, 'utf8');
    const again = submit(staged, body);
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
const taskBody = (entry) => (typeof entry.task_file === 'string' ? fs.readFileSync(entry.task_file, 'utf8') : '');
const textOf = (entry) => [entry.args.task ?? entry.args.prompt, taskBody(entry)].join('\n\n');
const HOST_COMPLETED = lf('[subagent] evidence=host-ref-x', '[subagent] outcome=completed');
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

test('a second next while the reservation is unsent waits and appends nothing', () => {
  const staged = stage();
  dispatchOne(staged);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const action = next(staged);
  assert.equal(action.action, 'wait');
  assert.deepEqual(action.attempts.map((entry) => entry.attempt), ['01#1']);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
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

test('a turn that ended ok or needs-human is never reserved again by next', () => {
  const accepted = stage();
  runTurn(accepted);
  assert.deepEqual(dispatchOne(accepted).calls.map((entry) => entry.attempt), ['02#1']);
  const held = stage();
  sendAndReply(held, dispatchOne(held), { status: 'needs-human', body: lf('# Report', 'Human request: choose the survey scope') });
  assert.equal(next(held).action, 'decision-question');
  assert.equal(next(held).action, 'decision-question');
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
  sendAndReply(staged, action, { reply: HOST_COMPLETED + lf(`status: ok; file: ${file}`, 'and then some prose') });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.work_state, 'stopped');
  assert.equal(question.request.includes('and then some prose'), true, 'the person is shown what the child said');
  assert.equal(rows(staged).some((row) => row.record === 'judgement'), false, 'the reply was never read as a status');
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
  assert.equal(textOf(action.calls[0]).includes('mode: debug'), true);
  assert.equal(textOf(action.calls[0]).includes(`Context to read: ${slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))}`), true);
  assert.equal(textOf(action.calls[0]).includes(`Write your deliverable to: ${slashed(deliverablePath(staged.dir, { key: '02a', mode: 'debug' }))}`), true);
});

test('a diagnosis that is ok is not judged and releases a re-execution fed by the diagnosis', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  refused(recordRaw(staged, { kind: 'judgement', attempt: '02a#1', accept: true, reason: 'x' }), /not awaiting a judgement/, 'judging a diagnosis');
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02b#1']);
  assert.equal(action.calls[0].mode, 'execute');
  assert.equal(textOf(action.calls[0]).includes(`Context to read: ${slashed(deliverablePath(staged.dir, { key: '02a', mode: 'debug' }))}`), true);
});

test('a re-execution that is accepted completes the turn and the next turn reads its deliverable, not the failed one', () => {
  const staged = stage();
  failAt(staged);
  runInserted(staged, '02a#1');
  runInserted(staged, '02b#1', { judge: true });
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['03#1']);
  const task = textOf(action.calls[0]);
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
  assert.equal(textOf(insert.calls[0]).includes(slashed(reason)), true);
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
  sendAndReply(staged, action, { status: 'failed', body: lf('# Survey', 'it failed') });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.work_state, 'stopped');
  assert.equal(question.request.includes('Failure report'), false, 'a mode that is not execute is never asked for a Failure report');
  assert.equal(claimsOf(staged).length, 1);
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
  assert.equal(textOf(after.calls[0]).includes(slashed(path.join(staged.dir, '02-decision-1.md'))), true, 'the next turn receives the decision evidence');
});

test('work that was only stopped is run again as a decision-rerun reading the answer, and consumes no recovery', () => {
  const staged = stage();
  const attempt = askDecision(staged, DECISION('stopped'));
  record(staged, { kind: 'decision', attempt, answer: 'use B', option: 'listed', changes_plan: false });
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02a#1']);
  assert.equal(action.calls[0].mode, 'execute');
  const task = textOf(action.calls[0]);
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
  assert.doesNotMatch(text, /first line:|mark:/, 'a decision turn\'s remaining steps carry no first line and no mark');
  const sent = textOf(action.calls[0]);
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
  assert.equal(textOf(after.calls[0]).includes(decisionTurnFile(staged, '02a')), true, 'the next turn receives the decision evidence');
  assert.equal(rows(staged).some((row) => row.record === 'judgement' && row.attempt === '02a#1'), false);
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

function startedWith(staged, words) {
  fs.writeFileSync(path.join(staged.dir, 'approval.md'), words);
  const approved = cli(['approve', '--run', staged.dir, '--plan', 'r0', '--hash', staged.hash, '--kind', 'user-plan'], scriptsDir, staged.env);
  assert.equal(approved.status, 0, approved.err);
  return approved.out;
}

test('a plan made with no decider takes --decider=llm from the words that start it: the decision turn answers, the report and the audit agree', () => {
  const staged = stage({ started: false });
  const out = startedWith(staged, '--decider=llm C:/runs/the-run');
  assert.match(out, /^Settings: re-plans 0 \(as planned\); decider llm \(--decider=llm from approval\.md\)$/m);
  const { action } = askUnderLlm(staged);
  assert.deepEqual(action.calls.map((entry) => [entry.attempt, entry.kind]), [['02a#1', 'decision-turn']]);
  assert.match(cli(['report', '--run', staged.dir], scriptsDir, staged.env).out, /^Settings: re-plans 0 \(as planned\); decider llm \(--decider=llm from approval\.md\)$/m);
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 0, audited.out + audited.err);
});

test('a re-plan limit given in the words that start the run grants the automatic start of the next plan, and the plan\'s own limit does without it', () => {
  const plain = stage({ started: false });
  assert.doesNotMatch(startedWith(plain, 'run it'), /^Settings:/m, 'a start that changes no setting prints no Settings line');
  record(plain, { kind: 'decision', attempt: askDecision(plain, DECISION('stopped')), answer: 'drop step 3', option: 'unlisted', changes_plan: true });
  assert.deepEqual(replanOf(plain).auto, { limit: 0, used: 0, granted: false });
  const given = stage({ started: false });
  startedWith(given, '--replans=1 go');
  record(given, { kind: 'decision', attempt: askDecision(given, DECISION('stopped')), answer: 'drop step 3', option: 'unlisted', changes_plan: true });
  assert.deepEqual(replanOf(given).auto, { limit: 1, used: 0, granted: true });
});

test('a plan token outside the leading tokens of the words that start the run starts nothing, and one in backticks is a mention', () => {
  const staged = stage({ started: false });
  fs.writeFileSync(path.join(staged.dir, 'approval.md'), '承認。README に --auto の説明も足せ');
  const refusedStart = cli(['approve', '--run', staged.dir, '--plan', 'r0', '--hash', staged.hash, '--kind', 'user-plan'], scriptsDir, staged.env);
  assert.equal(refusedStart.status, 1, refusedStart.out + refusedStart.err);
  assert.match(refusedStart.err, /needs-human: approval\.md holds --auto outside its leading tokens, so it is not known whether the user sets it or mentions it; plan r0 was not started\. Ask the user: a setting is written before the path and the text, a mention in backticks/);
  assert.equal(rows(staged).some((row) => row.record === 'claim' && row.kind === 'start'), false);
  assert.doesNotMatch(startedWith(staged, '承認。README に `--auto` の説明も足せ'), /^Settings:/m, 'a mention in backticks changes no setting');
  assert.deepEqual(rows(staged).find((row) => row.record === 'claim' && row.kind === 'start').data.flags, []);
});

test('under --decider=llm the parent does not answer a Decision request itself', () => {
  const staged = stage({ decider: 'llm' });
  const asked = askDecision(staged);
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'use B', option: 'listed', changes_plan: false }), /decider is llm/, 'before the decision turn');
  const action = dispatchOne(staged);
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'use B', option: 'listed', changes_plan: false }), /decider is llm/, 'while the decision turn runs');
  adjudicate(staged, action);
  refused(recordRaw(staged, { kind: 'decision', attempt: asked, answer: 'use B', option: 'listed', changes_plan: false }), /decider is llm|already answered/, 'after it adjudicated');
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

const taskReadCall = (entry) => (entry === undefined || entry.task_file === undefined ? null : entry.task_file);
const callOf = (staged, description) => [...(staged.calls ?? new Map()).values()].find((call) => call.args.description === description);

function piSession(staged, text, stopReason = 'stop', tools = [], usage = null, { entry = staged.latest, read = true, prompt } = {}) {
  const file = path.join(path.dirname(staged.dir), `session-${++counter}.jsonl`);
  const entries = [
    { type: 'session', id: 's0', parentId: null },
    { type: 'message', id: 'm1', parentId: 's0', message: { role: 'user', content: [{ type: 'text', text: prompt ?? (entry === undefined ? 'the task' : `Task: ${entry.args.task}`) }] } },
  ];
  let parent = 'm1';
  if (read && taskReadCall(entry) !== null) {
    entries.push({ type: 'message', id: 'rd', parentId: parent, message: { role: 'assistant', content: [{ type: 'toolCall', id: 'task-read', name: 'read', arguments: { path: path.normalize(taskReadCall(entry)) } }], stopReason: 'toolUse' } });
    entries.push({ type: 'message', id: 'rr', parentId: 'rd', message: { role: 'toolResult', toolCallId: 'task-read', toolName: 'read', isError: false, content: [{ type: 'text', text: 'the task' }] } });
    parent = 'rr';
  }
  tools.forEach((tool, index) => {
    const call = { type: 'message', id: `c${index}`, parentId: parent, message: { role: 'assistant', content: [{ type: 'toolCall', id: `t${index}`, name: tool.name ?? 'bash', arguments: tool.path === undefined ? { command: tool.command } : { path: tool.path } }], stopReason: 'toolUse', ...(tool.usage === undefined ? {} : { usage: tool.usage }) } };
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

function ccTranscript(staged, description, text, tools = [], prompt = null, { read = true } = {}) {
  const agents = path.join(ccConfig, 'projects', 'proj', staged.env.CLAUDE_CODE_SESSION_ID, 'subagents');
  fs.mkdirSync(agents, { recursive: true });
  const id = `a${++counter}`;
  fs.writeFileSync(path.join(agents, `agent-${id}.meta.json`), JSON.stringify({ description }));
  const entries = prompt === null ? [] : [{ type: 'user', message: { role: 'user', content: prompt } }];
  const taskFile = taskReadCall(callOf(staged, description));
  if (read && taskFile !== null) {
    entries.push({ type: 'assistant', message: { id: 'task-read-m', role: 'assistant', content: [{ type: 'tool_use', id: 'task-read', name: 'Read', input: { file_path: path.normalize(taskFile) } }], stop_reason: 'tool_use' } });
    entries.push({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'task-read', is_error: false, content: 'the task' }] } });
  }
  tools.forEach((tool, index) => {
    entries.push({ type: 'assistant', message: { id: `c${index}`, role: 'assistant', content: [{ type: 'tool_use', id: `t${index}`, name: tool.name ?? 'Bash', input: tool.path === undefined ? { command: tool.command } : { file_path: tool.path } }], stop_reason: 'tool_use' } });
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

test('a reply that differs from the record is flagged and the record stands as the reply, and line ends and trailing blanks are no difference', () => {
  for (const order of ['path-first', 'reply-first']) {
    const staged = stage();
    const { entry, reply } = sendOne(staged, dispatchOne(staged));
    inOrder(staged, order, entry, reply, piSession(staged, reply.replace('did the work', 'did half the work')));
    assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'mismatch', order);
    const judge = next(staged);
    assert.equal(judge.action, 'judge', `${order}: ${JSON.stringify(judge)}`);
    assert.equal(judge.attempts[0].material.reply.record, 'mismatch', order);
    assert.equal(judge.attempts[0].material.reply.gist.includes('did half the work'), true, `${order}: the gist is the record's`);
    record(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'fine' });
  }
  const staged = stage();
  const { entry, reply } = sendOne(staged, dispatchOne(staged));
  inOrder(staged, 'path-first', entry, reply, piSession(staged, `${reply.replace(/\n/g, '\r\n')}  \n\n`));
  assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'match');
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
    assert.equal(after.action, 'judge', JSON.stringify(after));
    assert.equal(after.attempts[0].material.reply.record, expected);
  }
});

test('on Claude Code the prompt the child received is compared with the one next returned, in the judgement material and in the report', () => {
  const seen = [];
  for (const [mutate, expected] of [[(prompt) => prompt, 'match'], [(prompt) => `${prompt} `, 'mismatch'], [null, 'unknown']]) {
    const staged = stage({ host: cc });
    const { entry, reply } = sendOne(staged, dispatchOne(staged, cc), { host: cc });
    ccTranscript(staged, entry.args.description, reply, [], mutate === null ? null : mutate(entry.args.prompt));
    record(staged, { kind: 'response', attempt: entry.attempt, reply });
    assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'match');
    assert.equal(recordChecks(staged, entry.attempt)[0].prompt, expected);
    record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
    const judge = next(staged, cc);
    assert.equal(judge.action, 'judge', JSON.stringify(judge));
    assert.equal(judge.attempts[0].material.prompt_sent, expected);
    const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
    seen.push(expected === 'mismatch' ? /Prompt sent differs from the one next returned: 01#1/.test(report) : !/Prompt sent differs/.test(report));
  }
  assert.deepEqual(seen, [true, true, true], 'the report names an attempt whose prompt differs, and only that');
});

test('two runs in one Claude Code session give the same turn different descriptions, so each reply is checked against its own record', () => {
  const first = stage({ host: cc, at: path.join(root, `case${++counter}`, '2026-12-15_one') });
  const second = stage({ host: cc, at: path.join(root, `case${++counter}`, '2026-12-15_two'), env: first.env });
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
  assert.equal(textOf(ccRerun.calls[0]).includes(ccLast), true);
  assert.equal(ccRerun.calls[0].args.handoff, undefined);
});

const SOLO = { turns: [turnOf('01', 'execute')], items: [{ mode: 'execute', turns: ['01'] }], doc: lf('# Plan', '1. implement the fix') };
const runFile = (staged, name) => slashed(path.join(staged.dir, name));
const contextOf = (call) => textOf(call).split('\n\n').find((paragraph) => paragraph.startsWith('Context to read: ')).slice('Context to read: '.length).split(', ');

function answerKeepingPlan(staged, attempt) {
  record(staged, { kind: 'decision', attempt, answer: 'use B', option: 'listed', changes_plan: false });
}

test('a decision-rerun of a planned turn reads that turn\'s inputs first, then its deliverable and the decision', () => {
  const staged = stage();
  answerKeepingPlan(staged, askDecision(staged, DECISION('stopped')));
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02a#1']);
  assert.deepEqual(contextOf(rerun.calls[0]), [runFile(staged, '01-survey.md'), runFile(staged, '02-execute.md'), runFile(staged, '02-decision-1.md'), runFile(staged, 'todolist.md')], 'the rerun reads the survey the asking turn read, ahead of the asking deliverable');
});

test('a decision-rerun of a diagnosis reads the deliverable that was not accepted first, with the reason file, then the diagnosis and the decision', () => {
  const staged = stage(SOLO);
  const [first] = sendAndReply(staged, dispatchOne(staged));
  accept(staged, first, false);
  const diagnosis = runInserted(staged, '01a#1', { status: 'needs-decision', body: DECISION('stopped') });
  answerKeepingPlan(staged, diagnosis.calls[0].attempt);
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['01b#1']);
  assert.deepEqual(contextOf(rerun.calls[0]), [runFile(staged, '01-execute.md'), runFile(staged, '01a-reason.md'), runFile(staged, '01a-debug.md'), runFile(staged, '01a-decision-1.md'), runFile(staged, 'todolist.md')], 'the rerun of a diagnosis reads what it diagnoses first, as the diagnosis did');
});

test('a decision-rerun of a re-execution reads the diagnosis first, and a rerun of that rerun lists each file once', () => {
  const staged = stage(SOLO);
  sendAndReply(staged, dispatchOne(staged), { status: 'failed', body: FAILURE });
  runInserted(staged, '01a#1');
  answerKeepingPlan(staged, runInserted(staged, '01b#1', { status: 'needs-decision', body: DECISION('stopped') }).calls[0].attempt);
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['01c#1']);
  assert.deepEqual(contextOf(rerun.calls[0]), [runFile(staged, '01a-debug.md'), runFile(staged, '01b-execute.md'), runFile(staged, '01b-decision-1.md'), runFile(staged, 'todolist.md')], 'the rerun of a re-execution reads the diagnosis first, as the re-execution did');
  sendAndReply(staged, rerun, { status: 'needs-decision', body: DECISION('stopped') });
  answerKeepingPlan(staged, '01c#1');
  const again = dispatchOne(staged);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['01d#1']);
  assert.deepEqual(contextOf(again.calls[0]), [runFile(staged, '01a-debug.md'), runFile(staged, '01b-execute.md'), runFile(staged, '01b-decision-1.md'), runFile(staged, '01c-execute.md'), runFile(staged, '01c-decision-1.md'), runFile(staged, 'todolist.md')], 'the second rerun keeps the diagnosis first and names the first decision once');
});

test('a steer the host accepted leaves an ok reply to judgement', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  record(staged, { kind: 'observation', attempt, what: 'steer-accepted' });
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.deepEqual(judge.attempts.map((entry) => entry.attempt), [attempt]);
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
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, '01#1');
  assert.equal(rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt').length, 1, 'the second group is never reserved');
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
  assert.equal(textOf(action.calls[0]).includes('Task: survey the layout\n'), true, textOf(action.calls[0]).slice(0, 3000));
  assert.equal(textOf(action.calls[0]).includes('(pj:'), false);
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
  const target = textOf(runTurn(staged).calls[0]);
  assert.ok(!target.includes('A person approved'), 'the target turn itself says it was approved');
  const written = /^Write your deliverable to: (.+)$/m.exec(target)[1];
  record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved the design' });
  const held = textOf(dispatchOne(staged).calls[0]);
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
  const result = inSession(staged, () => nextAction(staged.dir, {
    beforeClaim: () => {
      const won = state.claim(staged.ledger, { kind: 'attempt', keys: ['01#1'], data: { at: Date.now(), harness: 'pi', session: staged.env.PI_SESSION_ID }, withToken: true });
      assert.equal(won.won, true);
    },
  }));
  assert.notEqual(result.action, 'dispatch');
  assert.equal(result.calls, undefined);
  assert.equal(result.token, undefined);
  const claims = rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
  assert.equal(claims.length, 2, 'both claims are in the history');
  const valid = state.replay(state.readRecords(staged.ledger)).valid;
  assert.equal(claims.filter((row) => valid.has(row.id)).length, 1, 'only the earlier attempt claim is valid');
  assert.equal(valid.has(claims[0].id), true, 'the earlier claim is the valid one');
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

test('a ledger that does not read is refused and nothing is guessed', () => {
  const staged = stage();
  fs.appendFileSync(staged.ledger, 'not json\n');
  refused(cli(['next', '--run', staged.dir]), /not valid JSON/, 'broken ledger');
});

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
  assert.equal(claimsOf(staged).length, 2, 'the interruption reserves nothing beyond the reservation the judgement returned');
  refused(recordRaw(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-02' }), /cancelled/, 'the reservation the judgement returned is withdrawn, never sent');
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

test('a reservation that lands after the interruption is void and its caller gets the replan, not arguments', () => {
  const staged = stage();
  const { nextAction } = require(path.join(scriptsDir, 'exec_ops.js'));
  const result = inSession(staged, () => nextAction(staged.dir, { beforeClaim: () => { record(staged, INTERRUPT); } }));
  assert.equal(result.action, 'replan', JSON.stringify(result));
  assert.equal(result.token, undefined);
  const replayed = state.replay(state.readRecords(staged.ledger));
  const late = claimsOf(staged)[0];
  assert.equal(replayed.valid.has(late.id), false, 'the late reservation does not replay as held');
  assert.equal(replanClaims(staged).length, 1);
  assert.deepEqual(result.remaining.open.map((entry) => entry.turn), ['01', '02', '03']);
});

test('a failed execute turn is not recovered once the run is interrupted: its failure report is handed on', () => {
  const staged = stage();
  failAt(staged);
  record(staged, INTERRUPT);
  const action = replanOf(staged);
  assert.equal(openOf(action)['02'].state, 'incomplete');
  assert.equal(openOf(action)['02'].evidence.includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }))), true);
  assert.equal(claimsOf(staged).length, 3);
  refused(recordRaw(staged, { kind: 'sent', attempt: '02a#1', call_id: 'run-02a' }), /cancelled/, 'the diagnosis the response returned is withdrawn, never sent');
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
  assert.equal(textOf(again.calls[0]).includes(`Write your deliverable to: ${pathAt(staged, '01', 'survey', 2)}`), true);
  assert.equal(pathAt(staged, '01', 'survey', 2).endsWith('/01-survey-attempt2.md'), true);
});

test('every dispatched call names the deliverable its prompt names, inserted and second attempts included', () => {
  const staged = stage();
  const first = dispatchOne(staged);
  assert.equal(first.calls[0].deliverable, pathAt(staged, '01', 'survey', 1));
  assert.equal(textOf(first.calls[0]).includes(`Write your deliverable to: ${first.calls[0].deliverable}`), true);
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
  assert.equal(textOf(again.calls[0]).includes(`Write your deliverable to: ${again.calls[0].deliverable}`), true);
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
  assert.equal(textOf(action.calls[0]).includes(`Context to read: ${second}`), true);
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
  record(inHand, { kind: 'judgement', attempt: '01#1', accept: true, reason: 'meets the item' });
  const after = next(inHand, cc);
  assert.equal(after.action, 'dispatch', `the classified turn completes and its stop is never asked for: ${JSON.stringify(after)}`);
  assert.deepEqual(after.calls.map((entry) => entry.attempt), ['02#1']);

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

test('on Pi an aborted attempt cannot be stopped and observed, so a person is asked what to do', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { reply: HOST_COMPLETED + malformed(staged) });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, '01#1');
  assert.equal(question.work_state, 'stopped');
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

test('a restart of an inserted turn takes the binding of the turn it belongs to', () => {
  const deep = { ...SELECTION.cc, effort: 'ultra', model: 'opus', grounds: 'profile ultra' };
  const turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'], selection: 'deep', effort: 'ultra', deadline: 900 }, { key: '03', mode: 'review-dev', inputs: ['02'] }];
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

test("a launch the host refused for permission on pi is blocked, carries the host's words and is never sent again", () => {
  const staged = stage({ host: pi });
  dispatchOne(staged, pi);
  launchRefused(staged, '01#1', 'permission', 'denied by the permission layer');
  const stop = next(staged, pi);
  assert.equal(stop.action, 'stop');
  assert.deepEqual(stop.causes.map((entry) => ({ attempt: entry.attempt, why: entry.why, effective: entry.effective, reason: entry.reason, detail: entry.detail })), [
    { attempt: '01#1', why: 'launch-refused', effective: 'blocked', reason: 'permission', detail: 'denied by the permission layer' },
  ]);
  assert.equal(claimsOf(staged).length, 1);
});

test('a launch rejected with no permission cause on pi is run again once, as the next attempt with its own deliverable', () => {
  const staged = stage({ host: pi });
  dispatchOne(staged, pi);
  launchRefused(staged, '01#1', 'rejected', 'model value outside the allowed list');
  const again = dispatchOne(staged, pi);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['01#2']);
  assert.equal(again.calls[0].relaunch_of, '01#1');
  assert.equal(again.calls[0].deadline, 1800, 'a launch run again keeps the deadline the plan fixed');
  assert.equal(textOf(again.calls[0]).includes(`Write your deliverable to: ${pathAt(staged, '01', 'survey', 2)}`), true);
  launchRefused(staged, '01#2', 'rejected');
  const stop = next(staged, pi);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'relaunch-cap');
  assert.equal(stop.causes[0].effective, 'needs-human');
  assert.equal(claimsOf(staged).length, 2);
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

const DEEP = {
  pi: { ...SELECTION.pi, effort: 'ultra', model: 'pi-claude-agent-sdk/opus', thinking: { state: 'fixed', value: 'xhigh' }, resolutionRef: 'host-ref-deep', grounds: 'profile ultra' },
  cc: { ...SELECTION.cc, effort: 'ultra', model: 'opus', grounds: 'profile ultra' },
};
const DEEP_TURNS = (extra = {}) => [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'], selection: 'deep', effort: 'ultra', deadline: 900, ...extra },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];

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

const FRAGMENTS = JSON.parse(fs.readFileSync(path.join(scriptsDir, 'prompt_fragments.json'), 'utf8'));
const instructionsIn = (call) => ['recoveryDebug', 'recoveryReexecute'].filter((name) => textOf(call).includes(FRAGMENTS[name]));
const scanned = (staged, attempt) => {
  if (staged.host.harness === 'cc') scanClean(staged, attempt);
};

for (const host of [pi, cc]) {
  test(`a decision-rerun of a re-execution carries the re-execution instruction, and so does a rerun of that rerun, on ${host.harness}`, () => {
    const staged = stage({ ...SOLO, host });
    const [first] = sendAndReply(staged, dispatchOne(staged), { status: 'failed', body: FAILURE });
    scanned(staged, first);
    runInserted(staged, '01a#1');
    scanned(staged, '01a#1');
    runInserted(staged, '01b#1', { status: 'needs-decision', body: DECISION('stopped') });
    scanned(staged, '01b#1');
    answerKeepingPlan(staged, '01b#1');
    const rerun = dispatchOne(staged);
    assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['01c#1']);
    assert.deepEqual(instructionsIn(rerun.calls[0]), ['recoveryReexecute'], 'the rerun of a re-execution is told to apply only the diagnosed fix');
    sendAndReply(staged, rerun, { status: 'needs-decision', body: DECISION('stopped') });
    scanned(staged, '01c#1');
    answerKeepingPlan(staged, '01c#1');
    const again = dispatchOne(staged);
    assert.deepEqual(again.calls.map((entry) => entry.attempt), ['01d#1']);
    assert.deepEqual(instructionsIn(again.calls[0]), ['recoveryReexecute'], 'a rerun of a rerun keeps the instruction of the recovery turn it comes from');
  });

  test(`a decision-rerun of a diagnosis carries the diagnosis instruction on ${host.harness}`, () => {
    const staged = stage({ ...SOLO, host });
    const [first] = sendAndReply(staged, dispatchOne(staged));
    accept(staged, first, false);
    runInserted(staged, '01a#1', { status: 'needs-decision', body: DECISION('stopped') });
    scanned(staged, '01a#1');
    answerKeepingPlan(staged, '01a#1');
    const rerun = dispatchOne(staged);
    assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['01b#1']);
    assert.deepEqual(instructionsIn(rerun.calls[0]), ['recoveryDebug'], 'the rerun of a diagnosis is told it diagnoses an earlier turn that did not finish');
  });

  test(`a decision-rerun of a planned turn carries no recovery instruction on ${host.harness}`, () => {
    const staged = stage({ host });
    const asked = askDecision(staged, DECISION('stopped'));
    scanned(staged, asked);
    answerKeepingPlan(staged, asked);
    const rerun = dispatchOne(staged);
    assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02a#1']);
    assert.deepEqual(instructionsIn(rerun.calls[0]), [], 'a turn that never failed is not told to diagnose or to apply a fix');
  });
}

const REQUEST = (...fields) => lf('# Change report', '', '## Decision request', '**Question**: which store?', '**Options**: A (fast), B (safe)', '**Impact on remaining steps**: none', ...fields);
const UNREADABLE_WORK_STATES = [
  ['a heading', REQUEST('### Work state', 'stopped')],
  ['a numbered item', REQUEST('4. **Work state**: stopped')],
  ['a value outside complete and stopped', REQUEST('**Work state**: halfway')],
  ['no Work state field', REQUEST()],
];
const incompleteRows = (staged) => rows(staged).filter((row) => row.record === 'observation' && row.what === 'report-incomplete');

for (const host of [pi, cc]) {
  for (const [name, body] of UNREADABLE_WORK_STATES) {
    test(`a Decision request with ${name} for its Work state is a question carrying the reading that failed, on ${host.harness}`, () => {
      const staged = stage({ host });
      const asked = askDecision(staged, body);
      scanned(staged, asked);
      const question = next(staged);
      assert.equal(question.action, 'decision-question', JSON.stringify(question));
      assert.equal(question.attempt, '02#1');
      assert.equal(question.work_state, 'stopped');
      assert.equal(question.request.includes('the Decision request lacks: Work state'), true, question.request);
      assert.deepEqual(incompleteRows(staged).map((row) => [row.attempt, row.by]), [['02#1', 'code']], 'the code records the reading once');
    });
  }

  test(`a Decision request with a readable Work state is still a question, and under --decider=llm still reaches a decision turn, on ${host.harness}`, () => {
    const staged = stage({ host });
    const asked = askDecision(staged, DECISION('stopped'));
    scanned(staged, asked);
    const question = next(staged);
    assert.equal(question.action, 'decision-question', JSON.stringify(question));
    assert.equal(question.work_state, 'stopped');
    assert.deepEqual(incompleteRows(staged), []);
    const judged = stage({ host, decider: 'llm' });
    scanned(judged, askDecision(judged, DECISION('stopped')));
    const turn = dispatchOne(judged);
    assert.deepEqual(turn.calls.map((entry) => [entry.attempt, entry.kind]), [['02a#1', 'decision-turn']]);
  });

  test(`under --decider=llm a Decision request with no readable Work state reaches a decision turn, on ${host.harness}`, () => {
    for (const [name, body] of UNREADABLE_WORK_STATES) {
      const staged = stage({ host, decider: 'llm' });
      scanned(staged, askDecision(staged, body));
      const turn = dispatchOne(staged);
      assert.deepEqual(turn.calls.map((entry) => [entry.attempt, entry.kind]), [['02a#1', 'decision-turn']], name);
      assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['02#1'], ['02a#1']], name);
    }
  });

  test(`a diagnosis that says ok with no deliverable is a question carrying the code's reading, and a child's own blocked carries no such reading, on ${host.harness}`, () => {
    const staged = stage({ ...SOLO, host });
    const [first] = sendAndReply(staged, dispatchOne(staged), { status: 'failed', body: FAILURE });
    scanned(staged, first);
    sendAndReply(staged, dispatchOne(staged), { write: false });
    scanned(staged, '01a#1');
    const question = next(staged);
    assert.equal(question.action, 'decision-question', JSON.stringify(question));
    assert.equal(question.attempt, '01a#1');
    assert.equal(question.request.includes('the deliverable file does not exist'), true, question.request);
    const blocked = stage({ host });
    const [attempt] = sendAndReply(blocked, dispatchOne(blocked), { status: 'blocked' });
    scanned(blocked, attempt);
    const plain = next(blocked);
    assert.equal(plain.action, 'decision-question', JSON.stringify(plain));
    assert.equal(plain.attempt, attempt);
    assert.equal(plain.request.includes('the deliverable file does not exist') || plain.request.includes('lacks'), false, 'a cause the child gave itself has no reading of the code to add');
  });
}

const failedThenDiagnosed = (staged) => {
  const [first] = failAt(staged);
  scanned(staged, first);
  const diagnosis = dispatchOne(staged);
  assert.deepEqual(diagnosis.calls.map((entry) => entry.attempt), ['02a#1'], 'the failed attempt is followed by its diagnosis');
  return { first, diagnosis };
};

const stalledThenDiagnosed = (staged) => {
  stalledFirst(staged);
  observeStop(staged, '01', 1);
  scanClean(staged, '01#1');
  allowRestart(staged, '01', 1);
  const again = dispatchOne(staged);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['01#2']);
  sendAndReply(staged, again, { status: 'failed', body: FAILURE });
  scanClean(staged, '01#2');
  const diagnosis = dispatchOne(staged);
  assert.deepEqual(diagnosis.calls.map((entry) => entry.attempt), ['01a#1']);
  return diagnosis;
};

const ends = (staged, diagnosis) => {
  sendAndReply(staged, diagnosis);
  scanned(staged, diagnosis.calls[0].attempt);
};

const otherReply = replyOf('ok', 'elsewhere.md');
const lateReply = (staged) => replyOf('ok', pathAt(staged, '01', 'execute', 1));
const mismatchingSession = (staged) => piSession(staged, replyOf('failed', pathAt(staged, '02', 'execute', 1)).replace('did the work', 'did half the work'));

for (const host of [pi, cc]) {
  test(`a different second reply to an attempt the series has moved past stops the run as conflicting-results, names that attempt only, and reserves nothing after the diagnosis, on ${host.harness}`, () => {
    const staged = stage({ host });
    const { first, diagnosis } = failedThenDiagnosed(staged);
    assert.match(record(staged, { kind: 'response', attempt: first, reply: otherReply }).out, /conflict/);
    ends(staged, diagnosis);
    const stop = next(staged);
    assert.equal(stop.action, 'stop', JSON.stringify(stop));
    assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why, cause.effective]), [[first, 'conflicting-results', 'needs-human']]);
    assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['02#1'], ['02a#1']], 'a conflict on the failed attempt must not release the re-implementation');
  });

  test(`a different second reply to an attempt stops a series whose newest turn has no live attempt, instead of reserving that turn again, on ${host.harness}`, () => {
    const staged = stage({ host });
    const { first, diagnosis } = failedThenDiagnosed(staged);
    record(staged, [{ kind: 'cancel', attempt: '02a#1', token: diagnosis.token }, { kind: 'response', attempt: first, reply: otherReply }]);
    const stop = next(staged);
    assert.equal(stop.action, 'stop', JSON.stringify(stop));
    assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why]), [[first, 'conflicting-results']]);
    assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['02#1'], ['02a#1']], 'the cancelled diagnosis is not reserved again');
  });

  test(`under --decider=llm a different second reply to the asking turn after the adjudication stops the run as conflicting-results and reserves no diagnosis, on ${host.harness}`, () => {
    const staged = stage({ ...SOLO, host, decider: 'llm' });
    const [asked] = sendAndReply(staged, dispatchOne(staged), { status: 'needs-decision', body: DECISION('complete') });
    scanned(staged, asked);
    const turn = dispatchOne(staged);
    assert.deepEqual(turn.calls.map((entry) => entry.attempt), ['01a#1']);
    scanned(staged, adjudicate(staged, turn));
    const judge = next(staged);
    assert.equal(judge.action, 'judge', JSON.stringify(judge));
    assert.deepEqual(judge.attempts.map((entry) => entry.attempt), [asked]);
    assert.match(record(staged, { kind: 'response', attempt: asked, reply: otherReply }).out, /conflict/);
    const stop = next(staged);
    assert.equal(stop.action, 'stop', JSON.stringify(stop));
    assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why, cause.effective]), [[asked, 'conflicting-results', 'needs-human']]);
    assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['01a#1']], 'a conflict on the asking turn is not a rejection: no diagnosis is reserved');
    assert.equal(fs.existsSync(path.join(staged.dir, '01b-reason.md')), false, 'no reason file says the parent did not accept work it never judged');
  });
}

test('a late reply of an attempt the series has moved past stops the run as late-reply and reserves nothing after the diagnosis, on cc', () => {
  const staged = stage({ ...SOLO, host: cc });
  const diagnosis = stalledThenDiagnosed(staged);
  assert.match(record(staged, { kind: 'response', attempt: '01#1', reply: lateReply(staged) }).out, /late/);
  ends(staged, diagnosis);
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why, cause.effective]), [['01#1', 'late-reply', 'needs-human']]);
  assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['01#2'], ['01a#1']], 'a late reply of the stopped attempt must not release the re-implementation');
});

test('a late reply of an earlier attempt stops a series whose newest turn has no live attempt, instead of reserving that turn again, on cc', () => {
  const staged = stage({ ...SOLO, host: cc });
  const diagnosis = stalledThenDiagnosed(staged);
  assert.match(record(staged, [{ kind: 'cancel', attempt: '01a#1', token: diagnosis.token }, { kind: 'response', attempt: '01#1', reply: lateReply(staged) }]).out, /late/);
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why]), [['01#1', 'late-reply']]);
  assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['01#2'], ['01a#1']], 'the cancelled diagnosis is not reserved again');
});

test('a different second reply to an earlier attempt while the newest attempt is past its time bound asks for that attempt\'s stop observation before the run stops, on cc', () => {
  const staged = stage({ host: cc });
  const { first, diagnosis } = failedThenDiagnosed(staged);
  sendOnly(staged, diagnosis);
  timeBound(staged, '02a#1');
  assert.match(record(staged, { kind: 'response', attempt: first, reply: otherReply }).out, /conflict/);
  const observe = next(staged);
  assert.equal(observe.action, 'stop-observe', JSON.stringify(observe));
  assert.deepEqual(observe.attempts.map((entry) => entry.attempt), ['02a#1'], 'a child that may still run is stopped before the run ends');
  observeStop(staged, '02a', 1);
  scanClean(staged, '02a#1');
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why]), [[first, 'conflicting-results']]);
  assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['02#1'], ['02a#1']]);
});

test('a late reply of an earlier attempt while the newest attempt is past its time bound asks for that attempt\'s stop observation before the run stops, on cc', () => {
  const staged = stage({ ...SOLO, host: cc });
  const diagnosis = stalledThenDiagnosed(staged);
  sendOnly(staged, diagnosis);
  timeBound(staged, '01a#1');
  assert.match(record(staged, { kind: 'response', attempt: '01#1', reply: lateReply(staged) }).out, /late/);
  const observe = next(staged);
  assert.equal(observe.action, 'stop-observe', JSON.stringify(observe));
  assert.deepEqual(observe.attempts.map((entry) => entry.attempt), ['01a#1'], 'a child that may still run is stopped before the run ends');
  observeStop(staged, '01a', 1);
  scanClean(staged, '01a#1');
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why]), [['01#1', 'late-reply']]);
  assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['01#2'], ['01a#1']]);
});

test('a child session that differs from the reply of an attempt the series has moved past is flagged and does not stop the series, on pi', () => {
  const staged = stage();
  const { first, diagnosis } = failedThenDiagnosed(staged);
  record(staged, { kind: 'observation', attempt: first, what: 'child-session', path: mismatchingSession(staged) });
  assert.equal(recordChecks(staged, first)[0].verdict, 'mismatch');
  ends(staged, diagnosis);
  const after = next(staged);
  assert.equal(after.action, 'dispatch', JSON.stringify(after));
  assert.deepEqual(after.calls.map((entry) => [entry.attempt, entry.kind]), [['02b#1', 'recovery-reexecute']], 'the record says failed, so the series goes on as a failure does');
});

test('a child session that differs from the reply of an earlier attempt does not stop a series whose newest turn has no live attempt: that turn is reserved again, on pi', () => {
  const staged = stage();
  const { first, diagnosis } = failedThenDiagnosed(staged);
  record(staged, { kind: 'cancel', attempt: '02a#1', token: diagnosis.token });
  record(staged, { kind: 'observation', attempt: first, what: 'child-session', path: mismatchingSession(staged) });
  assert.equal(recordChecks(staged, first)[0].verdict, 'mismatch');
  const after = next(staged);
  assert.equal(after.action, 'dispatch', JSON.stringify(after));
  assert.deepEqual(after.calls.map((entry) => entry.attempt), ['02a#2']);
});

test('a denied attempt whose child record also differs stays blocked and is not relabelled record-mismatch, on cc', () => {
  const staged = stage({ host: cc });
  const { entry, reply } = sendOne(staged, dispatchOne(staged, cc), { host: cc });
  ccTranscript(staged, entry.args.description, 'another reply\nstatus: ok; file: -');
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'mismatch');
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'DENIED' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why, cause.effective]), [[entry.attempt, 'reported', 'blocked']], 'a denial is blocked whatever the child record says');
});

const REQUEST_FIELDS = ['**Question**: which store?', '**Options**: A (fast), B (safe)', '**Impact on remaining steps**: none', '**Work state**: complete'];
const requestWithout = (field) => lf('# Change report', '', '## Decision request', ...REQUEST_FIELDS.filter((line) => !line.startsWith(`**${field}**`)));
const failureWithout = (field) => FAILURE.split('\n').filter((line) => !line.startsWith(`**${field}**`)).join('\n');
const FAILURE_NAMES = ['Error', 'Reproduction', 'Error output', 'Target file(s)', 'Context'];

for (const host of [pi, cc]) {
  test(`a Decision request missing Question, Options or Impact is a question naming the field, on ${host.harness}`, () => {
    for (const field of ['Question', 'Options', 'Impact on remaining steps']) {
      const staged = stage({ host });
      scanned(staged, askDecision(staged, requestWithout(field)));
      const question = next(staged);
      assert.equal(question.action, 'decision-question', `${field}: ${JSON.stringify(question)}`);
      assert.equal(question.attempt, '02#1', field);
      assert.equal(question.request.includes(`the Decision request lacks: ${field}`), true, `${field}: ${question.request}`);
    }
  });

  test(`a failed execute turn whose Failure report lacks a field is a question naming the field and reserves no diagnosis, on ${host.harness}`, () => {
    for (const field of FAILURE_NAMES) {
      const staged = stage({ host });
      const [attempt] = failAt(staged, failureWithout(field));
      scanned(staged, attempt);
      const question = next(staged);
      assert.equal(question.action, 'decision-question', `${field}: ${JSON.stringify(question)}`);
      assert.equal(question.attempt, '02#1', field);
      assert.equal(question.request.includes(`the Failure report lacks: ${field}`), true, `${field}: ${question.request}`);
      assert.deepEqual(claimsOf(staged).map((row) => row.keys), [['01#1'], ['02#1']], `${field}: a diagnosis was reserved`);
    }
    const bare = stage({ host });
    scanned(bare, failAt(bare, lf('# Change report', '', '## Verification', 'ran npm test: 1 failed'))[0]);
    assert.equal(next(bare).request.includes(`the Failure report lacks: ${FAILURE_NAMES.join(', ')}`), true);
  });
}

test('a reservation that was abandoned cannot be cancelled afterwards, so its turn is never reserved again', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  record(staged, { kind: 'abandon', attempt: '01#1' });
  refused(recordRaw(staged, { kind: 'cancel', attempt: '01#1', token: action.token }), /abandoned/, 'cancel after abandon');
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.equal(stop.causes[0].why, 'abandoned');
  assert.equal(claimsOf(staged).length, 1);
});

const SUBAGENT_LINES = lf('[subagent] evidence=host-ref-x', '[subagent] outcome=stopped cause=timeout elapsed=1800s');

for (const order of ['path-first', 'respond-first']) {
  test(`a Pi response holding only the host's [subagent] lines is not compared with the child session, so the run stops on the host's time limit, ${order}`, () => {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
    inOrder(staged, order, entry, SUBAGENT_LINES, piSession(staged, 'I will read notes.txt first.'));
    assert.deepEqual(recordChecks(staged, entry.attempt).map((row) => row.verdict), ['none']);
    const stop = next(staged);
    assert.equal(stop.action, 'stop', JSON.stringify(stop));
    assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why]), [[entry.attempt, 'deadline']]);
  });
}

test('a response is still compared when it holds the child reply after the [subagent] lines, when it is empty, and on Claude Code', () => {
  for (const [label, response] of [['the reply after the lines', `${SUBAGENT_LINES}\nI will read notes.txt first.\nstatus: ok; file: -`], ['an empty response', '']]) {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
    inOrder(staged, 'path-first', entry, response, piSession(staged, 'I will read notes.txt first.'));
    assert.deepEqual(recordChecks(staged, entry.attempt).map((row) => row.verdict), ['mismatch'], label);
  }
  const staged = stage({ host: cc });
  const { entry } = sendOne(staged, dispatchOne(staged, cc), { host: cc });
  ccTranscript(staged, entry.args.description, 'I will read notes.txt first.');
  record(staged, { kind: 'response', attempt: entry.attempt, reply: SUBAGENT_LINES });
  assert.deepEqual(recordChecks(staged, entry.attempt).map((row) => row.verdict), ['mismatch'], 'Claude Code has no [subagent] lines of its own');
});

test('an interruption withdraws a reservation that was never sent: the run re-plans at once, the turn stays not started, and it can no longer be sent', () => {
  const staged = stage();
  runTurn(staged);
  dispatchOne(staged);
  record(staged, INTERRUPT);
  const action = replanOf(staged);
  assert.equal(openOf(action)['02'].state, 'not-started');
  refused(recordRaw(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-02#1' }), /cancelled/, 'send after the interruption');
  assert.equal(claimsOf(staged).length, 2);
});

test('an interruption is refused before the start, after the end, after a stop and after a re-plan for another cause', () => {
  const unstarted = stage({ started: false });
  refused(recordRaw(unstarted, INTERRUPT), /not been started/, 'before the start');
  const ended = stage(SOLO);
  runTurn(ended);
  assert.equal(next(ended).action, 'done');
  refused(recordRaw(ended, INTERRUPT), /ended/, 'after the end');
  assert.match(cli(['report', '--run', ended.dir]).out, /state=ended/);
  const stopped = stage();
  dispatchOne(stopped);
  record(stopped, { kind: 'abandon', attempt: '01#1' });
  refused(recordRaw(stopped, INTERRUPT), /stopped/, 'after a stop');
  const rejected = stage(GATED);
  runTurn(rejected);
  runTurn(rejected);
  record(rejected, { kind: 'answer', gate: '02', answer: 'reject', evidence: 'user message: redo the design' });
  refused(recordRaw(rejected, INTERRUPT), /re-plan/, 'after a gate re-plan');
  assert.deepEqual(replanOf(rejected).cause.gate, '02');
});

test('the reason file of a rejected execute turn carries what the code observed: the changed files and the commands with their results', () => {
  const repo = gitRepo();
  const staged = stage({ ws: repo.ws });
  runTurn(staged);
  const action = dispatchOne(staged);
  fs.writeFileSync(repo.file('a.txt'), 'changed\n');
  const { entry, reply } = sendOne(staged, action);
  const session = piSession(staged, reply.trimEnd(), 'stop', [
    { command: 'npm test', result: { error: true, text: 'boom\nCommand exited with code 1' } },
    { command: 'git diff', result: { error: false, text: 'diff' } },
  ]);
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: session });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  assert.equal(recordChecks(staged, entry.attempt)[0].verdict, 'match');
  record(staged, { kind: 'judgement', attempt: entry.attempt, accept: false, reason: 'the item asks for b.txt too' });
  dispatchOne(staged);
  const text = fs.readFileSync(path.join(staged.dir, '02a-reason.md'), 'utf8');
  assert.match(text, /Reason: the item asks for b\.txt too/);
  assert.match(text, /^- Changed files .*a\.txt \(modified\)/m);
  assert.match(text, /^- Commands the child ran: `npm test` failed \(exit 1\); `git diff` ok$/m);
  const unobserved = stage();
  runTurn(unobserved);
  const [other] = sendAndReply(unobserved, dispatchOne(unobserved));
  accept(unobserved, other, false);
  dispatchOne(unobserved);
  const plain = fs.readFileSync(path.join(unobserved.dir, '02a-reason.md'), 'utf8');
  assert.match(plain, /^- Changed files: not observed \(.+\)$/m);
  assert.match(plain, /^- Commands the child ran: not read \(.+\)$/m);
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

const COND_DOC = lf('# Plan', '1. implement the fix', '2. review the change', '3. remediate the findings', '4. check the build');
const COND_STEPS = lf('# S', '1. implement the fix (from: 1)', '2. review the change (from: 2) (split: review)', '   split-reason: judges the patch of step 1', '3. remediate the findings (when: 2) (from: 3)', '4. check the build (from: 4)');
const COND = {
  doc: COND_DOC, steps: COND_STEPS,
  items: [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'execute', turns: ['04'] }],
  turns: [
    { key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] },
    { key: '03', mode: 'execute', inputs: ['02'] }, { key: '04', mode: 'execute', inputs: ['03'] },
  ],
};

function reviewed(gist, { plan = COND, accepted = true } = {}) {
  const staged = stage(structuredClone(plan));
  runTurn(staged);
  const action = dispatchOne(staged);
  const file = slashed(deliverablePath(staged.dir, { key: '02', mode: 'review-dev' }));
  const [attempt] = sendAndReply(staged, action, { reply: lf(...gist, `status: ok; file: ${file}`) });
  accept(staged, attempt, accepted);
  return staged;
}

const turnsOf = (action) => action.calls.map((entry) => entry.turn);

test('a prerequisite that wrote one followup none lets the code skip the step, and the step after it takes its input', () => {
  const staged = reviewed(['no finding to fix', 'followup 3: none']);
  const action = dispatchOne(staged);
  assert.deepEqual(turnsOf(action), ['04']);
  const review = slashed(deliverablePath(staged.dir, { key: '02', mode: 'review-dev' }));
  const context = contextOf(action.calls[0]);
  assert.equal(context.includes(review), true, 'the skipped step\'s input reaches the next step');
  assert.equal(context.some((file) => file.includes('03-execute')), false, 'nothing of the skipped step is handed on');
  assert.equal(claimsOf(staged).some((row) => row.keys.includes('03#1')), false, 'no attempt of the skipped step');
});

const keepsRunning = [
  ['no line', ['all fine']],
  ['required', ['two findings', 'followup 3: required']],
  ['none written twice', ['followup 3: none', 'followup 3: none']],
  ['none and required', ['followup 3: none', 'followup 3: required']],
  ['a word that is not in the vocabulary', ['followup 3: maybe']],
  ['another step\'s number', ['followup 4: none']],
  ['a line that is not directly above the status line', ['followup 3: none', 'and then some prose']],
];
for (const [label, gist] of keepsRunning) {
  test(`a prerequisite that wrote ${label} does not let the step be skipped`, () => {
    const staged = reviewed(gist);
    assert.deepEqual(turnsOf(dispatchOne(staged)), ['03']);
  });
}

test('a skip waits for the prerequisite to be accepted: a rejected review with followup none is recovered, not skipped over', () => {
  const staged = reviewed(['followup 3: none'], { accepted: false });
  assert.equal(next(staged).action, 'stop', 'a review is not recovered: it stops');
  assert.equal(claimsOf(staged).some((row) => row.keys.some((key) => key.startsWith('03') || key.startsWith('04'))), false);
});

test('a step that waits on a skipped step is skipped with it, and the next step reaches back to the last turn that ran', () => {
  const doc = lf('# Plan', '1. implement', '2. review', '3. remediate', '4. retest', '5. check');
  const steps = lf('# S', '1. implement (from: 1)', '2. review (from: 2) (split: review)', '   split-reason: judges the patch of step 1', '3. remediate (when: 2) (from: 3)', '4. retest (when: 3) (from: 4)', '5. check (from: 5)');
  const plan = {
    doc, steps,
    items: [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'execute', turns: ['04'] }, { mode: 'execute', turns: ['05'] }],
    turns: [
      { key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }, { key: '03', mode: 'execute', inputs: ['02'] },
      { key: '04', mode: 'execute', inputs: ['03'] }, { key: '05', mode: 'execute', inputs: ['04'] },
    ],
  };
  const staged = reviewed(['followup 3: none'], { plan });
  const action = dispatchOne(staged);
  assert.deepEqual(turnsOf(action), ['05']);
  assert.equal(contextOf(action.calls[0]).includes(slashed(deliverablePath(staged.dir, { key: '02', mode: 'review-dev' }))), true);
});

test('a step runs when its prerequisite said required, and the chain below it runs on its own word', () => {
  const doc = lf('# Plan', '1. implement', '2. review', '3. remediate', '4. retest', '5. check');
  const steps = lf('# S', '1. implement (from: 1)', '2. review (from: 2) (split: review)', '   split-reason: judges the patch of step 1', '3. remediate (when: 2) (from: 3)', '4. retest (when: 3) (from: 4)', '5. check (from: 5)');
  const plan = {
    doc, steps,
    items: [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'execute', turns: ['04'] }, { mode: 'execute', turns: ['05'] }],
    turns: [
      { key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }, { key: '03', mode: 'execute', inputs: ['02'] },
      { key: '04', mode: 'execute', inputs: ['03'] }, { key: '05', mode: 'execute', inputs: ['04'] },
    ],
  };
  const staged = reviewed(['followup 3: required'], { plan });
  const remediate = dispatchOne(staged);
  assert.deepEqual(turnsOf(remediate), ['03']);
  const file = slashed(deliverablePath(staged.dir, { key: '03', mode: 'execute' }));
  const [attempt] = sendAndReply(staged, remediate, { reply: lf('fixed', 'followup 4: none', `status: ok; file: ${file}`) });
  accept(staged, attempt);
  const after = dispatchOne(staged);
  assert.deepEqual(turnsOf(after), ['05'], 'step 4 is skipped on step 3\'s own word');
  assert.equal(contextOf(after.calls[0]).includes(file), true);
});

const PARTS = {
  doc: lf('# Plan', '1. implement', '2. review', '3. remediate'),
  steps: lf('# S', '1. implement (from: 1)', '2. review (from: 2) (split: review)', '   split-reason: judges the patch of step 1', '3. remediate (when: 2) (from: 3)'),
  items: [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02', '03'] }, { mode: 'execute', turns: ['04'] }],
  turns: [
    { key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', part: 'the code', inputs: ['01'] },
    { key: '03', mode: 'review-dev', part: 'the tests', inputs: ['01'] }, { key: '04', mode: 'execute', inputs: ['02', '03'] },
  ],
  groups: [['01'], ['02', '03'], ['04']],
};

function reviewedInParts(first, second) {
  const staged = stage(structuredClone(PARTS));
  runTurn(staged);
  const action = dispatchOne(staged);
  const replies = new Map([['02', first], ['03', second]]);
  const attempts = action.calls.map((entry) => {
    record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
    const file = slashed(deliverable(staged, entry.turn, 'review-dev'));
    record(staged, { kind: 'response', attempt: entry.attempt, reply: lf(...replies.get(entry.turn), `status: ok; file: ${file}`) });
    return entry.attempt;
  });
  for (const attempt of attempts) accept(staged, attempt);
  return staged;
}

test('a step split into parts is skipped only when every part of its prerequisite wrote none', () => {
  assert.equal(next(reviewedInParts(['followup 3: none'], ['followup 3: none'])).action, 'done');
  assert.deepEqual(turnsOf(dispatchOne(reviewedInParts(['followup 3: none'], ['followup 3: none', 'followup 3: none']))), ['04']);
  assert.deepEqual(turnsOf(dispatchOne(reviewedInParts(['followup 3: none'], ['all fine']))), ['04']);
});

test('the call of a turn that has a conditional step after it asks for the followup line, and no other call does', () => {
  const staged = stage(structuredClone(COND));
  const first = dispatchOne(staged);
  assert.equal(textOf(first.calls[0]).includes('followup 3'), false);
  sendAndReply(staged, first);
  accept(staged, '01#1');
  const review = dispatchOne(staged);
  const task = textOf(review.calls[0]);
  assert.match(task, /followup <number>: required/);
  assert.match(task, /3: remediate the findings/, 'the step is named by its number and first line');
  const body = taskBody(review.calls[0]);
  assert.equal(body.indexOf('followup 3') < body.indexOf('Reply contract'), true, 'the request comes before the reply contract');
});

test('a re-execution after a rejected closing turn asks for the followup line too, and a diagnosis does not', () => {
  const plan = { ...structuredClone(COND), items: structuredClone(COND.items).map((item, index) => (index === 1 ? { mode: 'execute', turns: ['02'] } : item)), turns: structuredClone(COND.turns).map((turn) => (turn.key === '02' ? { ...turn, mode: 'execute' } : turn)) };
  plan.steps = COND.steps;
  const staged = stage(plan);
  runTurn(staged);
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  accept(staged, attempt, false);
  const debug = dispatchOne(staged);
  assert.deepEqual(turnsOf(debug), ['02a']);
  assert.equal(textOf(debug.calls[0]).includes('followup <number>'), false);
  const [diagnosis] = sendAndReply(staged, debug);
  void diagnosis;
  const again = dispatchOne(staged);
  assert.deepEqual(turnsOf(again), ['02b']);
  assert.match(textOf(again.calls[0]), /followup <number>: required/);
});

test('the material the parent judges a prerequisite by carries what it declared for each step waiting on it', () => {
  const declared = (gist) => next(reviewed(gist)).action;
  void declared;
  const staged = stage(structuredClone(COND));
  runTurn(staged);
  const action = dispatchOne(staged);
  const file = slashed(deliverablePath(staged.dir, { key: '02', mode: 'review-dev' }));
  const bodies = [['followup 3: none', 'none'], ['followup 3: required', 'required'], ['nothing said', 'missing'], ['followup 3: none\nfollowup 3: none', 'duplicate']];
  for (const [index, [gist, expected]] of bodies.entries()) {
    const copy = stage(structuredClone(COND));
    runTurn(copy);
    const sent = dispatchOne(copy);
    deliverable(copy, '02', 'review-dev');
    record(copy, { kind: 'sent', attempt: sent.calls[0].attempt, call_id: `run-${index}` });
    record(copy, { kind: 'response', attempt: sent.calls[0].attempt, reply: lf(gist, `status: ok; file: ${file.replace(staged.dir, copy.dir)}`) });
    const judge = next(copy);
    assert.equal(judge.action, 'judge');
    assert.deepEqual(judge.attempts[0].material.followups, [{ step: 3, declared: expected }], gist);
  }
  void action;
});

test('a skipped step is complete in the report and counted apart, and the run ends when the rest is done', () => {
  const staged = reviewed(['followup 3: none']);
  runTurn(staged);
  assert.equal(next(staged).action, 'done');
  const report = cli(['report', '--run', staged.dir]);
  assert.match(report.out, /^OK report state=ended turns=4 complete=3 skipped=1 next=done writeback=none$/m);
  assert.match(report.out, /^\| 03 \| execute \| skipped \| - \| - \| - \| - \|$/m);
  assert.match(report.out, /Not launches: .*, 1 skipped as conditional/);
  everyPrefixDecides(staged);
});

test('an audit finds a reservation of a step the plan had already skipped', () => {
  const staged = reviewed(['followup 3: none']);
  state.claim(staged.ledger, { kind: 'attempt', keys: ['03#1'], data: { at: Date.now(), harness: 'pi', session: staged.env.PI_SESSION_ID, group: 3 }, withToken: true });
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 1, audited.out + audited.err);
  assert.match(audited.out, /VIOLATION .*reserved 03#1, but the plan allowed/);
});

test('a remaining-work file lists a skipped step as done and skipped, and leaves it out of the open work', () => {
  const staged = reviewed(['followup 3: none']);
  record(staged, INTERRUPT);
  const action = replanOf(staged);
  assert.deepEqual(action.remaining.done.map((entry) => [entry.turn, entry.skipped === true]), [['01', false], ['02', false], ['03', true]]);
  assert.deepEqual(action.remaining.open.map((entry) => entry.turn), ['04']);
  assert.match(fs.readFileSync(path.join(staged.dir, 'remaining.md'), 'utf8'), /^- turn 03 \(item 3, execute\): skipped; first line: remediate the findings$/m);
  assert.match(fs.readFileSync(path.join(staged.dir, 'remaining.md'), 'utf8'), /^- turn 04 \(item 4, execute\): not-started; mark: \(carries: 4\); first line: check the build$/m);
});

const rawNext = (staged) => cli(['next', '--run', staged.dir], scriptsDir, staged.env);
const sha256 = (text) => require('node:crypto').createHash('sha256').update(text).digest('hex');
const issuedOf = (staged, attempt) => rows(staged).find((row) => row.record === 'observation' && row.what === 'issued' && row.attempt === attempt);

test('a record prints its own line, then the next action as next returns it, and a dispatch it returns is already reserved', () => {
  const staged = stage();
  const [attempt] = sendAndReply(staged, dispatchOne(staged));
  const done = submit(staged, { kind: 'judgement', attempt, accept: true, reason: 'meets the item' });
  assert.equal(done.status, 0, done.err);
  const lines = done.out.trimEnd().split('\n');
  assert.equal(lines.length, 3, done.out);
  assert.match(lines[0], /^OK record kind=judgement attempt=01#1 next=dispatch$/);
  assert.equal(lines[1], 'OK next action=dispatch');
  const action = JSON.parse(lines[2]);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['02#1']);
  assert.equal(claimsOf(staged).length, 2, 'the record reserved what it returned');
  const before = ledgerText(staged);
  const again = rawNext(staged);
  assert.equal(JSON.parse(again.out.split('\n')[1]).action, 'wait');
  assert.equal(ledgerText(staged), before, 'a next after the record reserves nothing more');
});

test('a record that ends the plan or waits for a person prints that action, and one that leaves a child running prints wait', () => {
  const staged = stage(SOLO);
  const [attempt] = sendAndReply(staged, dispatchOne(staged));
  const done = submit(staged, { kind: 'judgement', attempt, accept: true, reason: 'meets the item' });
  assert.equal(done.out.trimEnd().split('\n')[1], 'OK next action=done');
  const waiting = stage();
  const entry = dispatchOne(waiting).calls[0];
  const sent = submit(waiting, { kind: 'sent', attempt: entry.attempt, call_id: 'run-01#1' });
  assert.equal(sent.out.trimEnd().split('\n')[1], 'OK next action=wait');
});

test('a batch is applied in order, each fact has its record line, and one next action follows them', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const file = slashed(deliverable(staged, '01', 'survey'));
  const done = submit(staged, [{ kind: 'sent', attempt: entry.attempt, call_id: 'run-01#1' }, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', file) }]);
  assert.equal(done.status, 0, done.err);
  const lines = done.out.trimEnd().split('\n');
  assert.match(lines[0], /^OK record kind=sent attempt=01#1 /);
  assert.match(lines[1], /^OK record kind=response attempt=01#1 /);
  assert.equal(lines.filter((line) => line.startsWith('OK next action=')).length, 1);
  assert.equal(JSON.parse(lines[lines.length - 1]).action, 'judge');
  assert.deepEqual(rows(staged).filter((row) => row.record === 'sent' || row.record === 'response').map((row) => row.record), ['sent', 'response']);
});

test('a batch refused part-way keeps what was recorded before the refused fact, names it, and prints no next action', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const done = submit(staged, [{ kind: 'sent', attempt: entry.attempt, call_id: 'run-01#1' }, { kind: 'response', attempt: '09#1', reply: 'x' }, { kind: 'abandon', attempt: entry.attempt }]);
  assert.equal(done.status, 1, done.out + done.err);
  assert.match(done.err, /input\[1\] \(response 09#1\) was refused, input\[0\.\.0\] were appended/);
  assert.match(done.out, /^OK record kind=sent attempt=01#1 /m);
  assert.equal(done.out.includes('OK next'), false);
  assert.deepEqual(rows(staged).filter((row) => row.record === 'sent' || row.record === 'abandon').map((row) => row.record), ['sent']);
  const first = stage();
  dispatchOne(first);
  const none = submit(first, [{ kind: 'response', attempt: '09#1', reply: 'x' }]);
  assert.equal(none.status, 1);
  assert.match(none.err, /input\[0\] \(response 09#1\) was refused, nothing was appended/);
});

test('a batch with a fact of the wrong shape is refused before any fact is recorded', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const before = ledgerText(staged);
  misused(submit(staged, [{ kind: 'sent', attempt: entry.attempt, call_id: 'run-01#1' }, { kind: 'bogus' }]), /input\[1\]/, 'a fact of an unknown kind');
  misused(submit(staged, []), /empty array/, 'an empty batch');
  assert.equal(ledgerText(staged), before, 'the accepted-looking first fact was not recorded either');
});

test('a batch holding a decision records it and prints no next action, and the next call then reserves the rerun', () => {
  const staged = stage();
  const attempt = askDecision(staged, DECISION('stopped'));
  const done = submit(staged, [{ kind: 'decision', attempt, answer: 'use B', option: 'listed', changes_plan: false }]);
  assert.equal(done.status, 0, done.err);
  assert.match(done.out, /^OK record kind=decision /m);
  assert.equal(done.out.includes('OK next'), false, done.out);
  assert.equal(claimsOf(staged).length, 2, 'the decision reserved nothing');
  const after = JSON.parse(rawNext(staged).out.split('\n')[1]);
  assert.deepEqual(after.calls.map((entry) => [entry.attempt, entry.kind]), [['02a#1', 'decision-rerun']]);
});

for (const host of [pi, cc]) {
  test(`a dispatch writes the task file, and the call carries only the mode block, the pointer to the file and the status line, on ${host.harness}`, () => {
    const staged = stage({ host });
    const call = dispatchOne(staged).calls[0];
    const file = slashed(path.join(staged.dir, '01-task.md'));
    assert.equal(call.task_file, file);
    const sent = call.args.task ?? call.args.prompt;
    assert.equal(sent.includes('mode: survey'), true);
    assert.equal(sent.includes(FRAGMENTS.taskPointer.replace('<task path>', file)), true);
    assert.match(sent, /status: <ok\|blocked\|needs-human\|needs-decision>; file: <path>$/);
    for (const held of ['Context to read', 'Write your deliverable to', 'survey the layout', 'Reply within', FRAGMENTS.turnDeadline.split('<seconds>')[0]]) {
      assert.equal(sent.includes(held), false, `the call itself carries ${held}`);
    }
    const body = fs.readFileSync(file, 'utf8');
    assert.equal(body.startsWith('Task: survey the layout\n'), true, body.slice(0, 200));
    assert.equal(body.includes(`Write your deliverable to: ${call.deliverable}`), true);
    assert.equal(body.includes(FRAGMENTS.turnDeadline.replace('<seconds>', String(call.deadline))), true, 'the deadline of this call is in the file');
    assert.equal(body.includes('Reply contract'), true, 'the reply contract is in the file');
  });

  test(`the call records the digest of the task file and of the text sent, so a call that differs is found, on ${host.harness}`, () => {
    const staged = stage({ host });
    const call = dispatchOne(staged).calls[0];
    const issued = issuedOf(staged, call.attempt);
    assert.equal(issued.prompt_sha256, sha256(call.args.task ?? call.args.prompt));
    assert.equal(issued.task_file, call.task_file);
    assert.equal(issued.task_sha256, sha256(fs.readFileSync(call.task_file, 'utf8')));
  });
}

test('a turn run again gets its own task file with its own deadline, and the first one is not touched', () => {
  const staged = stage({ turns: DEEP_TURNS(), selections: { deep: DEEP.pi } });
  runTurn(staged);
  const first = dispatchOne(staged).calls[0];
  const taken = fs.readFileSync(first.task_file, 'utf8');
  assert.equal(taken.includes(FRAGMENTS.turnDeadline.replace('<seconds>', '900')), true, 'the deadline of its own turn, not of the plan');
  assert.equal(taken.includes(FRAGMENTS.turnDeadline.replace('<seconds>', '1800')), false);
  const [attempt] = sendAndReply(staged, { calls: [first] });
  accept(staged, attempt, false);
  const again = dispatchOne(staged).calls[0];
  assert.notEqual(again.task_file, first.task_file);
  assert.equal(fs.readFileSync(first.task_file, 'utf8'), taken);
});

test('on Pi the prompt the child received is compared with the one next returned: the Task prefix and a handoff are taken off, one more character is a mismatch', () => {
  const cases = [
    ['the host\'s own wrapper', (task) => `Task: ${task}`, 'match'],
    ['a handoff before the task', (task) => `# Background\n\nstate of the work\n\nTask: ${task}`, 'match'],
    ['one more character', (task) => `Task: ${task} `, 'mismatch'],
    ['another prompt', () => 'Task: something else', 'mismatch'],
    ['an empty first message', () => '', 'unknown'],
  ];
  const seen = [];
  for (const [label, wrap, expected] of cases) {
    const staged = stage();
    const { entry, reply } = sendOne(staged, dispatchOne(staged));
    const session = piSession(staged, reply, 'stop', [], null, { prompt: wrap(entry.args.task) });
    inOrder(staged, 'path-first', entry, reply, session);
    assert.equal(recordChecks(staged, entry.attempt)[0].prompt, expected, label);
    const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
    seen.push(expected === 'mismatch' ? /Prompt sent differs from the one next returned: 01#1/.test(report) : !/Prompt sent differs/.test(report));
  }
  assert.deepEqual(seen, [true, true, true, true, true], 'the report names an attempt whose prompt differs, and only that');
});

for (const host of [pi, cc]) {
  test(`when the work place cannot be snapshotted, the changed files are the paths the child's file tools wrote, marked as tool calls, on ${host.harness}`, () => {
    const plain = path.join(root, `plain${++counter}`);
    fs.mkdirSync(plain);
    const staged = stage({ ws: slashed(plain), host });
    runTurn(staged, host);
    const action = dispatchOne(staged, host);
    const { entry, reply } = sendOne(staged, action, { host });
    const tools = [
      { name: host.harness === 'pi' ? 'write' : 'Write', path: '/w/a.txt', result: { error: false, text: 'ok' } },
      { name: host.harness === 'pi' ? 'edit' : 'Edit', path: '/w/failed.txt', result: { error: true, text: 'no match' } },
      { command: 'echo y > /w/shell.txt', result: { error: false, text: '' } },
    ];
    if (host.harness === 'pi') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply.trimEnd(), 'stop', tools) });
    else ccTranscript(staged, entry.args.description, reply.trimEnd(), tools);
    record(staged, { kind: 'response', attempt: entry.attempt, reply });
    if (host.harness === 'cc') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
    const judge = next(staged);
    assert.equal(judge.action, 'judge', JSON.stringify(judge));
    const material = judge.attempts[0].material;
    assert.equal(material.changed_files.scope, 'tool-calls');
    assert.deepEqual(material.changed_files.files, [{ path: '/w/a.txt', change: 'written' }], 'a failed edit and a shell write are not listed');
    assert.equal(material.unknown.includes('changed-files'), true, 'the parent is told the list is not complete');
    record(staged, { kind: 'judgement', attempt: entry.attempt, accept: false, reason: 'the item asks for more' });
    dispatchOne(staged, host);
    const reason = fs.readFileSync(path.join(staged.dir, '02a-reason.md'), 'utf8');
    assert.match(reason, /^- Changed files \(not observed on the work tree: .*\): \/w\/a\.txt \(written\)$/m);
  });
}

NODE
