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
const fragments = require(path.join(scriptsDir, 'prompt_fragments.json'));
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

function begin(staged, { approval = 'user-plan', evidence = 'user message: run r0', until = null, released = [] } = {}) {
  state.claim(staged.ledger, { kind: 'start', keys: ['r0'], data: { approval, evidence, hash: staged.hash, session: staged.env.CLAUDE_CODE_SESSION_ID || staged.env.PI_SESSION_ID, at: Date.now(), until, released } });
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

function readerSkip(staged, action) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'reader.js'), 'skip', '--run', staged.dir, '--id', action.id, '--reason', 'the reader model is unavailable'], { encoding: 'utf8', env: childEnv(staged.env) });
  assert.equal(done.status, 0, `reader skip failed: ${done.stdout}${done.stderr}`);
}

function unread(staged, action) {
  let current = action;
  for (let skipped = 0; current !== null && current.action === 'read'; skipped += 1) {
    assert.ok(skipped < 4, `reads did not end: ${JSON.stringify(current)}`);
    readerSkip(staged, current);
    const result = cli(['next', '--run', staged.dir], scriptsDir, staged.env);
    assert.equal(result.status, 0, `next failed: ${result.err}`);
    current = parsed(result);
  }
  return current;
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

const claimsOf = (staged) => rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
const GATE = { gates: [{ target: '02', holds: ['03'] }] };
const INTERRUPT = { kind: 'interrupt', evidence: 'user message: stop, I want to add a step' };
const sessionOfEnv = (env) => env.CLAUDE_CODE_SESSION_ID || env.PI_SESSION_ID;

function ranged(until, extra = {}) {
  const staged = stage({ started: false, ...extra });
  begin(staged, { until });
  return staged;
}

function askDecision(staged, body) {
  runTurn(staged);
  const action = dispatchOne(staged);
  return sendAndReply(staged, action, { status: 'needs-decision', body })[0];
}

const PAIR = {
  turns: [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }],
  items: [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
  groups: [['01', '02'], ['03']],
  doc: lf('# Plan', '1. survey a', '2. survey b', '3. review both'),
};

const COND_STEPS = lf('# S', '1. implement the fix (from: 1)', '2. review the change (from: 2) (split: review)', '   split-reason: judges the patch of step 1', '3. remediate the findings (when: 2) (from: 3)', '4. check the build (from: 4)');
const COND = {
  doc: lf('# Plan', '1. implement the fix', '2. review the change', '3. remediate the findings', '4. check the build'), steps: COND_STEPS,
  items: [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'execute', turns: ['04'] }],
  turns: [
    { key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] },
    { key: '03', mode: 'execute', inputs: ['02'] }, { key: '04', mode: 'execute', inputs: ['03'] },
  ],
};

const PARENT_PLAN = {
  turns: [turnOf('01', 'survey'), { key: '02', mode: null, inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
  items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
  doc: lf('# Plan', '1. survey the layout', '2. commit the change', '3. review the change'),
};

test('a run approved through step 2 reserves nothing for step 3 and asks whether to go on', () => {
  const staged = ranged(2);
  runTurn(staged);
  runTurn(staged);
  const question = next(staged);
  assert.equal(question.action, 'gate-question');
  assert.equal(question.gate.id, 'until');
  assert.deepEqual(question.gate.holds, ['03']);
  assert.equal(question.deliverable, null);
  assert.match(question.ask, /approved only through step 2/);
  assert.equal(question.ask.includes('step: survey the layout (turn 01)\ndid the work'), true, question.ask);
  assert.equal(question.ask.includes('step: implement the fix (turn 02)\ndid the work'), true, question.ask);
  assert.equal(question.ask.includes('- turn 03: review the change'), true, question.ask);
  assert.equal(claimsOf(staged).length, 2);
  assert.equal(next(staged).action, 'gate-question');
  assert.equal(claimsOf(staged).length, 2, 'asking again reserves nothing');
});

test('a run whose range is not finished keeps dispatching inside it and takes no answer to the range', () => {
  const staged = ranged(2);
  runTurn(staged);
  refused(recordRaw(staged, { kind: 'answer', gate: 'until', answer: 'approve', evidence: 'user message: go on' }), /not finished/, 'answering the range early');
  assert.deepEqual(dispatchOne(staged).calls.map((entry) => entry.attempt), ['02#1']);
});

test('a group is cut at the range: only the step inside it is reserved, and the rest waits behind the question', () => {
  const staged = ranged(1, PAIR);
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['01#1']);
  for (const attempt of sendAndReply(staged, action)) accept(staged, attempt);
  const question = next(staged);
  assert.equal(question.action, 'gate-question');
  assert.deepEqual(question.gate.holds, ['02', '03']);
  assert.equal(claimsOf(staged).length, 1);
});

test('a step skipped by its prerequisite counts as finished for the range, and is not held behind the question', () => {
  const staged = stage({ ...structuredClone(COND), started: false });
  begin(staged, { until: 3 });
  runTurn(staged);
  const review = dispatchOne(staged);
  const file = slashed(deliverablePath(staged.dir, { key: '02', mode: 'review-dev' }));
  const [attempt] = sendAndReply(staged, review, { reply: lf('no finding to fix', 'followup 3: none', `status: ok; file: ${file}`) });
  accept(staged, attempt);
  const question = next(staged);
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  assert.deepEqual(question.gate.holds, ['04'], 'step 3 was skipped, so only step 4 is held');
  assert.equal(question.ask.includes('remediate the findings'), false);
  record(staged, { kind: 'answer', gate: 'until', answer: 'approve', evidence: 'user message: go on' });
  assert.deepEqual(dispatchOne(staged).calls.map((entry) => entry.turn), ['04']);
});

test('a parent step inside the range is handed to the parent, and one outside it is not', () => {
  const inside = ranged(2, PARENT_PLAN);
  runTurn(inside);
  assert.equal(next(inside).action, 'parent-step');
  const outside = ranged(1, PARENT_PLAN);
  runTurn(outside);
  const question = next(outside);
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  assert.deepEqual(question.gate.holds, ['02', '03']);
  assert.equal(claimsOf(outside).length, 1, 'no parent step is reserved outside the range');
});

test('releasing the range lets the steps after it run, and the report says so', () => {
  const staged = ranged(2);
  runTurn(staged);
  runTurn(staged);
  assert.equal(next(staged).action, 'gate-question');
  const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
  assert.match(report, /Scope: approved through step 2 only, and not released; the person is asked whether to go on\. Outside the range: 3: review the change/);
  assert.match(report, /Waiting for a person's answer:[\s\S]*approved only through step 2/);
  const result = record(staged, { kind: 'answer', gate: 'until', answer: 'approve', evidence: 'user message: go on' });
  assert.match(result.out, /next=dispatch/);
  assert.deepEqual(dispatchOne(staged).calls.map((entry) => entry.attempt), ['03#1']);
  assert.match(cli(['report', '--run', staged.dir], scriptsDir, staged.env).out, /Scope: approved through step 2; the person released the rest\./);
});

test('rejecting the range re-plans, and not even --auto starts the next plan unapproved', () => {
  const staged = stage({ started: false, auto: 2 });
  begin(staged, { until: 2 });
  runTurn(staged);
  runTurn(staged);
  record(staged, { kind: 'answer', gate: 'until', answer: 'reject', evidence: 'user message: not yet, change step 3' });
  const action = next(staged);
  assert.equal(action.action, 'replan', JSON.stringify(action));
  assert.equal(action.cause.gate, 'until');
  assert.deepEqual(action.auto, { limit: 2, used: 0, granted: false });
  assert.equal(action.remaining.until, 2);
  assert.deepEqual(action.remaining.out_of_scope, [{ item: 3, title: 'review the change' }]);
  assert.equal(action.remaining.answers.some((entry) => entry.token === 'gate:until' && entry.changes_plan), true);
  const text = fs.readFileSync(path.join(staged.dir, 'remaining.md'), 'utf8');
  assert.match(text, /## Scope\nWarning: the person approved this run only through step 2, and did not release the rest\./);
  assert.match(text, /- step 3, outside the approved range: review the change/);
});

test('a re-plan with the range released is granted as before', () => {
  const staged = stage({ started: false, auto: 2 });
  begin(staged, { until: 2 });
  runTurn(staged);
  runTurn(staged);
  record(staged, { kind: 'answer', gate: 'until', answer: 'approve', evidence: 'user message: go on' });
  record(staged, INTERRUPT);
  const action = next(staged);
  assert.deepEqual(action.auto, { limit: 2, used: 0, granted: true });
  assert.equal(action.remaining.until, null);
  assert.deepEqual(action.remaining.out_of_scope, []);
  assert.equal(fs.readFileSync(path.join(staged.dir, 'remaining.md'), 'utf8').includes('## Scope'), false);
});

test('a person stopping the run at the range question leaves a remaining.md that warns of the range and changes no ledger line', () => {
  const staged = ranged(2);
  runTurn(staged);
  runTurn(staged);
  record(staged, { kind: 'halt', evidence: 'user message: stop here' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(stop.causes[0].why, 'person-stopped');
  assert.equal(stop.remaining_file, slashed(path.join(staged.dir, 'remaining.md')));
  const text = fs.readFileSync(stop.remaining_file, 'utf8');
  assert.match(text, /^Cause: \{"stopped":\[\{/m);
  assert.match(text, /## Scope\nWarning: the person approved this run only through step 2/);
  assert.match(text, /- step 3, outside the approved range: review the change/);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const again = next(staged);
  assert.deepEqual(again, stop);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before, 'stopping again appends nothing');
  assert.equal(fs.readFileSync(stop.remaining_file, 'utf8'), text);
});

test('a run that stops writes what it finished and left open to remaining.md and appends nothing', () => {
  const staged = stage();
  const action = dispatchOne(staged);
  const [attempt] = sendAndReply(staged, action);
  accept(staged, attempt, false);
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
  const text = fs.readFileSync(stop.remaining_file, 'utf8');
  assert.match(text, /## Open\n- turn 01 \(item 1, survey\): incomplete; evidence: .*01-survey\.md\n- turn 02 \(item 2, execute\): not-started\n- turn 03 \(item 3, review-dev\): not-started/);
  assert.equal(text.includes('## Scope'), false);
});

test('the range keeps the audit honest: a reservation beyond it is a violation, one inside it is not', () => {
  const staged = ranged(2);
  runTurn(staged);
  runTurn(staged);
  const clean = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(clean.status, 0, clean.out + clean.err);
  state.claim(staged.ledger, { kind: 'attempt', keys: ['03#1'], data: { at: Date.now(), harness: 'pi', session: sessionOfEnv(staged.env), group: 3 }, withToken: true });
  const audited = cli(['audit', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(audited.status, 1);
  assert.match(audited.out, /reserved 03#1, but the plan allowed no reservation at that point \(next action: gate-question\)/);
});

test('a question about work that is the target of a gate says so, and one about other work does not', () => {
  const gated = stage(GATE);
  askDecision(gated, DECISION());
  const asked = next(gated);
  assert.equal(asked.action, 'decision-question');
  assert.match(asked.ask, /This work is also the target of a human gate\. If your answer approves the work as well, the gate is answered with the same words\./);
  const plain = stage();
  askDecision(plain, DECISION());
  assert.equal(next(plain).ask.includes('target of a human gate'), false);
  const released = stage({ ...GATE, started: false });
  begin(released, { released: ['02'] });
  askDecision(released, DECISION());
  assert.equal(next(released).ask.includes('target of a human gate'), false, 'a gate already released needs no answer');
});

test('an approval repeating the person\'s answer to the target\'s question is taken before the work is accepted, and releases the gate with it', () => {
  const staged = stage(GATE);
  const attempt = askDecision(staged, DECISION());
  const said = 'use B, the safe one. The design is approved too.';
  record(staged, { kind: 'decision', attempt, answer: said, option: 'listed', changes_plan: false });
  assert.equal(next(staged).action, 'judge');
  const result = record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: said });
  assert.match(result.out, /next=judge/);
  accept(staged, attempt);
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['03#1'], 'no second question');
  const written = slashed(deliverablePath(staged.dir, { key: '02', mode: 'execute' }));
  assert.equal(textOf(action.calls[0]).includes(`A person approved the work in ${written} before this turn was sent.`), true);
  assert.equal(textOf(action.calls[0]).includes(fragments.gateReleasedEarly), false);
});

test('an approval ahead of the target is refused unless it is the person\'s own answer, word for word, and an approval', () => {
  const staged = stage(GATE);
  const attempt = askDecision(staged, DECISION());
  refused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' }), /not accepted yet.*word for word/, 'before any answer');
  const said = 'use B, the safe one. The design is approved too.';
  record(staged, { kind: 'decision', attempt, answer: said, option: 'listed', changes_plan: false });
  refused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'use B' }), /word for word/, 'a part of the answer');
  refused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'reject', evidence: said }), /word for word/, 'a rejection');
  record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: `${said}\n` });
});

test('an answer the decider gave is no approval a person can repeat for the gate', () => {
  const staged = stage({ ...GATE, decider: 'llm' });
  askDecision(staged, DECISION());
  const action = dispatchOne(staged);
  assert.equal(action.calls[0].kind, 'decision-turn');
  const file = slashed(deliverablePath(staged.dir, { key: '02a', mode: 'review-dev' }));
  fs.writeFileSync(file, lf('# Decision', 'Option A'));
  record(staged, { kind: 'sent', attempt: '02a#1', call_id: 'run-02a#1' });
  record(staged, { kind: 'response', attempt: '02a#1', reply: lf('adjudicated', 'adjudication: work-state=complete; option=listed; plan=unchanged', `status: ok; file: ${file}`) });
  assert.equal(next(staged).action, 'judge');
  refused(recordRaw(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: `adjudicated by turn 02a: ${file}` }), /word for word/, 'the decider\'s answer');
});

test('a gate the start released ahead of its target is no question, and its held turn is told so rather than that a person approved', () => {
  const staged = stage({ ...GATE, started: false });
  begin(staged, { released: ['02'] });
  runTurn(staged);
  runTurn(staged);
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['03#1']);
  const task = textOf(action.calls[0]);
  assert.equal(task.includes(fragments.gateReleasedEarly), true);
  assert.equal(task.includes('A person approved'), false);
  assert.equal(rows(staged).some((row) => row.record === 'answer'), false, 'nothing records an answer for a release');
});

test('a gate released ahead stays released only for the run that named it: a re-plan carries it as an unresolved gate with no answer', () => {
  const staged = stage({ ...GATE, started: false });
  begin(staged, { released: ['02'] });
  runTurn(staged);
  record(staged, INTERRUPT);
  const action = next(staged);
  assert.equal(action.action, 'replan');
  assert.deepEqual(action.remaining.gates.map((entry) => [entry.id, entry.state, entry.answer]), [['02', 'waiting', undefined]]);
  assert.deepEqual(action.remaining.answers.map((entry) => entry.token), ['interrupt'], 'a release is no answer a later plan can rest on');
});

test('a gate approval given ahead and carried is read as the approval it was, and an unanswered or rejected carried gate still asks', () => {
  const { gateStates } = require(path.join(scriptsDir, 'exec_state.js'));
  const carried = (extra) => ({
    plan: { gates: [{ target: null, carries: '02', holds: ['03'] }], continues: { gates: [{ id: '02', target: '02', holds: ['03'], state: 'waiting', outputs: [], ...extra }] } },
    answers: new Map(), startData: { released: [] },
  });
  const [given] = gateStates(carried({ answer: 'approve', evidence: 'use B' }), new Set());
  assert.deepEqual([given.state, given.answer.answer, given.answer.evidence, given.early], ['released', 'approve', 'use B', false]);
  assert.equal(gateStates(carried({}), new Set())[0].state, 'question');
  assert.equal(gateStates(carried({ answer: 'reject', evidence: 'no' }), new Set())[0].state, 'question');
});

function ledgerWith(staged, change) {
  const lines = fs.readFileSync(staged.ledger, 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  change(lines);
  fs.writeFileSync(staged.ledger, lines.map((row) => JSON.stringify(row)).join('\n') + '\n');
}

test('a ledger written before the start records a session, a range and released gates is refused, not guessed at', () => {
  const staged = stage();
  ledgerWith(staged, (lines) => { delete lines.find((row) => row.record === 'claim' && row.kind === 'start').data.until; });
  refused(cli(['next', '--run', staged.dir], scriptsDir, staged.env), /earlier form of the skill and is not read/, 'a start with no range');
  refused(cli(['report', '--run', staged.dir], scriptsDir, staged.env), /records no session, range and released gates/, 'the report of it');
});

test('a ledger whose plan records no start state, limit or flags, or whose reservation records no session, is refused', () => {
  const rewrite = (staged, change) => {
    ledgerWith(staged, (lines) => {
      const row = lines.find((entry) => entry.record === 'plan');
      change(row.plan, lines);
      row.hash = require(path.join(scriptsDir, 'run_state.js')).planHash(row.plan);
    });
  };
  const noStart = stage();
  rewrite(noStart, (plan) => { delete plan.start; });
  refused(cli(['next', '--run', noStart.dir], scriptsDir, noStart.env), /no start state/, 'no start state');
  const noLimit = stage();
  rewrite(noLimit, (plan) => { plan.auto = null; });
  refused(cli(['next', '--run', noLimit.dir], scriptsDir, noLimit.env), /limit is not a number/, 'a limit that is null');
  const noFlags = stage();
  rewrite(noFlags, (plan) => { delete plan.flags; });
  refused(cli(['next', '--run', noFlags.dir], scriptsDir, noFlags.env), /records no flags/, 'no flags');
  const noSession = stage();
  dispatchOne(noSession);
  ledgerWith(noSession, (lines) => { delete lines.find((row) => row.record === 'claim' && row.kind === 'attempt').data.session; });
  refused(cli(['next', '--run', noSession.dir], scriptsDir, noSession.env), /reservation of 01#1 records no session/, 'a reservation with no session');
});

test('a reservation records the session that sends it and the host the run is bound to', () => {
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    dispatchOne(staged);
    const claimed = claimsOf(staged)[0];
    assert.equal(claimed.data.session, sessionOfEnv(staged.env));
    assert.equal(claimed.data.harness, host.harness);
  }
});

test('the report names the session that drives the run', () => {
  const staged = stage();
  const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
  assert.match(report, new RegExp(`Driven by session ${sessionOfEnv(staged.env)} since \\d{4}-`));
});

test('another session cannot reserve or record into a run it does not drive', () => {
  const staged = stage();
  const other = { ...staged.env, PI_SESSION_ID: 'pi-sess-other' };
  const result = cli(['next', '--run', staged.dir], scriptsDir, other);
  refused(result, /is driven by session pi-sess-\d+.*not by this session pi-sess-other/, 'next');
  const file = path.join(staged.dir, 'rec-other.json');
  fs.writeFileSync(file, JSON.stringify(INTERRUPT));
  refused(cli(['record', '--run', staged.dir, '--input', file], scriptsDir, other), /is driven by session/, 'record');
  assert.equal(claimsOf(staged).length, 0);
});

test('a Claude Code attempt\'s deny scan is told the session that reserved it', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged);
  sendAndReply(staged, action, { host: cc });
  const scan = next(staged);
  assert.equal(scan.action, 'deny-scan');
  assert.deepEqual(scan.attempts.map((entry) => entry.session), [sessionOfEnv(staged.env)]);
});

function rebindRows(staged, from, session) {
  const target = stage({ host: cc });
  const plan = state.readRecords(target.ledger).map((entry) => entry.record).find((row) => row.record === 'plan').plan;
  const at = Date.now();
  return [
    { record: 'drive', id: 'drive-1', session, from, at },
    { record: 'rebind', id: 'rebind-1', session, from: 'pi', driver: session, host: plan.host, selections: plan.selections, route: plan.route, agents: plan.agents, at },
  ];
}

test('after a rebind the next call is built for the new host and bound to its model, and the audit derives each call from its own history', () => {
  const staged = stage({ host: pi });
  const first = runTurn(staged);
  const second = dispatchOne(staged);
  const [answered] = sendAndReply(staged, second);
  const piCalls = [first.calls[0], second.calls[0]];
  const session = 'cc-session-after';
  for (const row of rebindRows(staged, sessionOfEnv(staged.env), session)) state.appendRecord(staged.ledger, row);
  const env = { CLAUDE_CODE_SESSION_ID: session, PI_SESSION_ID: '' };
  const moved = { ...staged, env, host: cc };
  assert.equal(next(moved).action, 'judge');
  record(moved, { kind: 'judgement', attempt: answered, accept: true, reason: 'meets the item' });
  const action = dispatchOne(moved);
  assert.deepEqual(action.calls.map((entry) => entry.attempt), ['03#1']);
  const ccCall = action.calls[0].args;
  assert.equal(ccCall.subagent_type, 'general-purpose');
  assert.equal(ccCall.model, 'sonnet');
  assert.equal(typeof ccCall.prompt, 'string');
  assert.equal(action.calls[0].steer_message, undefined, 'a steer message is for a Pi call');
  const reserved = claimsOf(moved).find((row) => row.keys.includes('03#1'));
  assert.deepEqual([reserved.data.harness, reserved.data.session], ['cc', session]);
  assert.deepEqual(['01#1', '02#1'].map((key) => claimsOf(moved).find((row) => row.keys.includes(key)).data.harness), ['pi', 'pi']);
  const callsFile = path.join(staged.dir, 'calls.json');
  fs.writeFileSync(callsFile, JSON.stringify([...piCalls.map((call) => ({ attempt: call.attempt, args: call.args })), { attempt: '03#1', args: ccCall }]));
  record(moved, { kind: 'sent', attempt: '03#1', call_id: ccCall.description });
  const audited = cli(['audit', '--run', staged.dir, '--calls', callsFile], scriptsDir, env);
  assert.equal(audited.status, 0, audited.out + audited.err);
  const report = cli(['report', '--run', staged.dir], scriptsDir, env).out;
  assert.match(report, /Rebinds \(the host the run moved to, and the model each selection moved to\):\n- \d{4}-.*, session cc-session-after: pi -> cc; selection pro: pi-claude-agent-sdk\/sonnet -> sonnet/);
  assert.match(report, new RegExp(`Driven by session ${session} since`));
});

test('the run refuses a session of the host it was left, once it is rebound', () => {
  const staged = stage({ host: pi });
  runTurn(staged);
  sendAndReply(staged, dispatchOne(staged));
  const session = 'cc-session-after';
  for (const row of rebindRows(staged, sessionOfEnv(staged.env), session)) state.appendRecord(staged.ledger, row);
  refused(cli(['next', '--run', staged.dir], scriptsDir, { PI_SESSION_ID: sessionOfEnv(staged.env), CLAUDE_CODE_SESSION_ID: '' }), /is bound to Claude Code and this session runs on Pi/, 'the old host');
});

test('a report and a remaining.md list the attempts not known to have ended, with when a reservation expires', () => {
  const staged = stage();
  dispatchOne(staged);
  const report = cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;
  assert.match(report, /Attempts not known to have ended \(a continuation of this run needs the person's approval\):\n- 01#1, call not sent: reserved, not sent; its reservation expires \d{4}-/);
  record(staged, { kind: 'abandon', attempt: '01#1' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop');
  const text = fs.readFileSync(stop.remaining_file, 'utf8');
  assert.match(text, /## Attempts not known to have ended\n- 01#1, call not sent: abandoned/);
});

const returnedOf = (result) => {
  const lines = result.out.trimEnd().split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at < 0 ? null : { head: lines[at], action: JSON.parse(lines[at + 1]) };
};

test('the record that accepts a step inside the range returns the next step reserved, and the one that accepts the last step inside it returns the range question with nothing reserved', () => {
  const staged = ranged(2);
  const [first] = sendAndReply(staged, dispatchOne(staged));
  const inside = returnedOf(submit(staged, { kind: 'judgement', attempt: first, accept: true, reason: 'meets the item' }));
  assert.equal(inside.head, 'OK next action=dispatch');
  assert.deepEqual(inside.action.calls.map((entry) => entry.attempt), ['02#1']);
  assert.equal(claimsOf(staged).length, 2, 'the step inside the range is reserved by the record');
  const [second] = sendAndReply(staged, inside.action);
  const last = returnedOf(submit(staged, { kind: 'judgement', attempt: second, accept: true, reason: 'meets the item' }));
  assert.equal(last.head, 'OK next action=gate-question');
  assert.equal(last.action.gate.id, 'until');
  assert.equal(claimsOf(staged).length, 2, 'nothing beyond the range is reserved');
});

test('the record that answers the range question approve returns the step beyond the range reserved, and one that answers reject returns the replan', () => {
  const approved = ranged(2);
  runTurn(approved);
  runTurn(approved);
  assert.equal(next(approved).action, 'gate-question');
  const released = returnedOf(submit(approved, { kind: 'answer', gate: 'until', answer: 'approve', evidence: 'user message: go on' }));
  assert.equal(released.head, 'OK next action=dispatch');
  assert.deepEqual(released.action.calls.map((entry) => entry.attempt), ['03#1']);
  assert.equal(claimsOf(approved).length, 3);
  const rejected = ranged(2);
  runTurn(rejected);
  runTurn(rejected);
  assert.equal(next(rejected).action, 'gate-question');
  const replanned = returnedOf(submit(rejected, { kind: 'answer', gate: 'until', answer: 'reject', evidence: 'user message: not yet, change step 3' }));
  assert.equal(replanned.head, 'OK next action=replan');
  assert.equal(claimsOf(rejected).length, 2);
});

test('a batch that answers the range question and records the person\'s next fact prints one next action, computed after both', () => {
  const staged = ranged(2);
  runTurn(staged);
  runTurn(staged);
  assert.equal(next(staged).action, 'gate-question');
  const done = submit(staged, [{ kind: 'answer', gate: 'until', answer: 'approve', evidence: 'user message: go on' }, { kind: 'interrupt', evidence: 'user message: stop, I want to add a step' }]);
  assert.equal(done.status, 0, done.err);
  assert.equal(done.out.split('\n').filter((line) => line.startsWith('OK record')).length, 2);
  const only = returnedOf(done);
  assert.equal(only.head, 'OK next action=replan', 'next is computed once, after both facts, so the approval alone reserved nothing');
  assert.equal(claimsOf(staged).length, 2);
});

NODE
