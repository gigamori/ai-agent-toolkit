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

function stage({ turns = SERIAL, items, groups, gates, started = true, doc = DOC, steps, kind = 'user-plan', auto, decider, flags: given, ws, at, host = pi, selections, source } = {}) {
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
  if (source !== undefined) input.source = source;
  if (groups !== undefined) input.groups = groups;
  if (gates !== undefined) input.gates = gates.map((gate) => ({ basis: gateBasis(steps ?? doc, input.items, gate), ...gate }));
  input.flags = flags;
  if (ws !== undefined) input.ws = ws;
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  const env = sessionEnv(host, counter);
  if (started) {
    const evidence = kind === 'auto-invocation' ? /^(?:Continues|Start): .*$/m.exec(init.out)[0] : 'user message: run r0';
    if (kind === 'user-plan') fs.writeFileSync(path.join(dir, 'approval.md'), evidence);
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', kind], scriptsDir, env);
    assert.equal(approved.status, 0, approved.err);
  }
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), host, env, hash };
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

const GATED = { gates: [{ target: '02', holds: ['03'] }] };
const claimsOf = (staged) => rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
const pathAt = (staged, key, mode, n = 1) => slashed(deliverablePath(staged.dir, { key, mode }, n));
const contextOf = (call) => textOf(call).split('\n\n').find((paragraph) => paragraph.startsWith('Context to read: ')).slice('Context to read: '.length).split(', ');
const openOf = (action) => Object.fromEntries(action.remaining.open.map((entry) => [entry.turn, entry]));
const clean = (staged, attempt) => {
  if (staged.host.harness === 'cc') record(staged, { kind: 'observation', attempt, what: 'deny-scan', verdict: 'CLEAN' });
};
const reportOf = (staged) => cli(['report', '--run', staged.dir], scriptsDir, staged.env).out;

const taskReadCall = (entry) => (entry === undefined || entry.task_file === undefined ? null : entry.task_file);
const callOf = (staged, description) => [...(staged.calls ?? new Map()).values()].find((call) => call.args.description === description);

function piSession(staged, text, { entry = staged.latest, read = true, shell, prompt } = {}) {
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
  if (shell !== undefined) {
    entries.push({ type: 'message', id: 'sh', parentId: parent, message: { role: 'assistant', content: [{ type: 'toolCall', id: 'task-shell', name: 'bash', arguments: { command: shell } }], stopReason: 'toolUse' } });
    entries.push({ type: 'message', id: 'sr', parentId: 'sh', message: { role: 'toolResult', toolCallId: 'task-shell', toolName: 'bash', isError: false, content: [{ type: 'text', text: 'the task' }] } });
    parent = 'sr';
  }
  entries.push({ type: 'message', id: 'm2', parentId: parent, message: { role: 'assistant', content: [{ type: 'text', text }], stopReason: 'stop' } });
  fs.writeFileSync(file, entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
  return slashed(file);
}

function ccTranscript(staged, description, text, { read = true, shell } = {}) {
  const agents = path.join(ccConfig, 'projects', 'proj', staged.env.CLAUDE_CODE_SESSION_ID, 'subagents');
  fs.mkdirSync(agents, { recursive: true });
  const id = `a${++counter}`;
  fs.writeFileSync(path.join(agents, `agent-${id}.meta.json`), JSON.stringify({ description }));
  const entries = [];
  const taskFile = taskReadCall(callOf(staged, description));
  if (read && taskFile !== null) {
    entries.push({ type: 'assistant', message: { id: 'task-read-m', role: 'assistant', content: [{ type: 'tool_use', id: 'task-read', name: 'Read', input: { file_path: path.normalize(taskFile) } }], stop_reason: 'tool_use' } });
    entries.push({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'task-read', is_error: false, content: 'the task' }] } });
  }
  if (shell !== undefined) {
    entries.push({ type: 'assistant', message: { id: 'task-shell-m', role: 'assistant', content: [{ type: 'tool_use', id: 'task-shell', name: 'Bash', input: { command: shell } }], stop_reason: 'tool_use' } });
    entries.push({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: 'task-shell', is_error: false, content: 'the task' }] } });
  }
  entries.push({ type: 'assistant', message: { id: 'm1', role: 'assistant', content: [{ type: 'text', text }], stop_reason: 'end_turn' } });
  fs.writeFileSync(path.join(agents, `agent-${id}.jsonl`), entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
}

const REQUEST_NO_WORK_STATE = lf('# Change report', '', '## Decision request', '**Question**: which store?', '**Options**: A (fast), B (safe)', '**Impact on remaining steps**: none');
const ADJUDICATION = (work = 'complete', option = 'listed', plan = 'unchanged') => `adjudication: work-state=${work}; option=${option}; plan=${plan}`;
const decisionTurnFile = (staged, key) => pathAt(staged, key, 'review-dev');

const SIGN_OFF = 'Reason: the migration order needs a sign-off';
const SIGN_OFF_ASK = 'Human request: approve running 02 before 03';
const HUMAN = (workState) => [SIGN_OFF, SIGN_OFF_ASK, ...(workState === undefined ? [] : [`Work state: ${workState}`])].join('\n');
const BLOCKED = (workState) => [`Reason: the lockfile is stale and blocks step 02`, ...(workState === undefined ? [] : [`Work state: ${workState}`])].join('\n');

function child02(staged, { status, gist, body, file, session, host = staged.host }) {
  runTurn(staged, host);
  const [entry] = dispatchOne(staged).calls;
  const planned = pathAt(staged, '02', 'execute');
  const shown = file ?? planned;
  const reply = lf(gist, `status: ${status}; file: ${shown}`);
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
  if (shown !== '-') deliverable(staged, '02', 'execute', body);
  if (session !== undefined) record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: session(reply) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  clean(staged, entry.attempt);
  return { entry, attempt: entry.attempt, reply, file: planned };
}

function child01(staged, { reply, session }) {
  const [entry] = dispatchOne(staged).calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  if (session !== undefined) record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: session() });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  return entry.attempt;
}

function adjudicate(staged, action, { line = ADJUDICATION(), status = 'ok', reply, host = staged.host, body = lf('# Decision', 'Decision: B', 'Reason: the safer store') } = {}) {
  const [entry] = action.calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
  const file = slashed(deliverable(staged, entry.turn, 'review-dev', body));
  record(staged, { kind: 'response', attempt: entry.attempt, reply: reply ?? lf('picked B', line, `status: ${status}; file: ${file}`) });
  clean(staged, entry.attempt);
  return entry.attempt;
}

const decide = (staged, attempt, answer = 'go ahead', option = 'listed', changesPlan = false) => record(staged, { kind: 'decision', attempt, answer, option, changes_plan: changesPlan });

const WAITING_STATES = [
  ['complete', HUMAN('complete'), 'complete'],
  ['stopped', HUMAN('stopped'), 'stopped'],
  ['absent', HUMAN(), 'stopped'],
  ['an unreadable value', HUMAN('halfway'), 'stopped'],
  ['a bold label', `${SIGN_OFF}\n${SIGN_OFF_ASK}\n**Work state**: complete`, 'complete'],
];

for (const [status, gist] of [['needs-human', HUMAN('stopped')], ['blocked', BLOCKED('stopped')]]) {
  test(`a child's ${status} reply is a question for a person, not the end of the run`, () => {
    const staged = stage();
    const { attempt } = child02(staged, { status, gist });
    const question = next(staged);
    assert.equal(question.action, 'decision-question', JSON.stringify(question));
    assert.equal(question.attempt, attempt);
    assert.equal(question.turn, '02');
    assert.equal(question.request.includes(gist), true, `the request lacks the child's gist: ${question.request}`);
    assert.equal(typeof question.ask, 'string', 'the question carries the text to show');
    assert.equal(question.ask.includes(gist), true, 'the shown text lacks the child\'s gist');
    assert.equal(question.ask.includes('implement the fix'), true, 'the shown text names the step');
    assert.equal(question.ask.includes(question.deliverable), true, 'the shown text names the deliverable');
    assert.deepEqual(next(staged), question);
    assert.equal(claimsOf(staged).length, 2, 'asking reserves nothing');
  });
}

test('the shown text of a question offers the three things a person can do with the run', () => {
  const staged = stage();
  child02(staged, { status: 'needs-human', gist: HUMAN('stopped') });
  const { ask } = next(staged);
  assert.match(ask, /(continue|proceed|go ahead|as it stands|as is)/i, 'no answer that lets the run go on');
  assert.match(ask, /(re-?plan|change the plan|change the remaining)/i, 'no answer that changes the plan');
  assert.match(ask, /(stop the run|halt)/i, 'no answer that stops the run');
});

for (const [label, gist, expected] of WAITING_STATES) {
  test(`the Work state of a needs-human reply is read from its gist (${label}): ${expected}`, () => {
    const staged = stage();
    child02(staged, { status: 'needs-human', gist });
    const question = next(staged);
    assert.equal(question.action, 'decision-question', JSON.stringify(question));
    assert.equal(question.work_state, expected);
  });
}

test('a blocked reply reads its Work state the same way', () => {
  for (const [workState, expected] of [['complete', 'complete'], ['stopped', 'stopped'], [undefined, 'stopped']]) {
    const staged = stage();
    child02(staged, { status: 'blocked', gist: BLOCKED(workState) });
    assert.equal(next(staged).work_state, expected, String(workState));
  }
});

for (const status of ['needs-human', 'blocked']) {
  test(`a listed answer that keeps the plan, to ${status} work that is complete, goes to judgement and is not run again`, () => {
    const staged = stage();
    const { attempt } = child02(staged, { status, gist: status === 'blocked' ? BLOCKED('complete') : HUMAN('complete') });
    const result = decide(staged, attempt, 'approved: run 02 before 03');
    assert.match(result.out, /next=judge/);
    assert.equal(fs.readFileSync(path.join(staged.dir, '02-decision-1.md'), 'utf8').includes('approved: run 02 before 03'), true);
    const judge = next(staged);
    assert.equal(judge.action, 'judge', JSON.stringify(judge));
    assert.deepEqual(judge.attempts.map((entry) => entry.attempt), [attempt]);
    accept(staged, attempt);
    const after = dispatchOne(staged);
    assert.deepEqual(after.calls.map((entry) => entry.attempt), ['03#1']);
    assert.equal(textOf(after.calls[0]).includes(slashed(path.join(staged.dir, '02-decision-1.md'))), true, 'the next turn receives the decision as evidence');
  });
}

for (const [label, gist] of [['stopped', HUMAN('stopped')], ['absent', HUMAN()]]) {
  test(`a listed answer to a needs-human reply whose Work state is ${label} runs the turn again, reading the reply`, () => {
    const staged = stage();
    const { attempt } = child02(staged, { status: 'needs-human', gist });
    const result = decide(staged, attempt, 'approved: run 02 before 03');
    assert.doesNotMatch(result.out, /next=judge/);
    const rerun = dispatchOne(staged);
    assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02a#1']);
    assert.equal(rerun.calls[0].kind, 'decision-rerun');
    assert.equal(rerun.calls[0].mode, 'execute');
    assert.equal(typeof rerun.calls[0].last_reply, 'string', 'the rerun is handed the last reply');
    assert.equal(fs.readFileSync(rerun.calls[0].last_reply, 'utf8').includes(SIGN_OFF_ASK), true, 'the last reply file holds the child\'s own words');
    assert.equal(rerun.calls[0].args.contextMode, 'handoff');
    assert.equal(rerun.calls[0].args.handoff.includes(rerun.calls[0].last_reply), true);
    assert.equal(claimsOf(staged).some((row) => row.keys.some((key) => key.startsWith('02') && key.endsWith('#1') && key !== '02#1' && key !== '02a#1')), false, 'no recovery turn is used');
  });
}

test('an answer the reply did not list runs finished work again, and an answer that changes the plan of stopped work re-plans', () => {
  const unlisted = stage();
  const first = child02(unlisted, { status: 'needs-human', gist: HUMAN('complete') });
  decide(unlisted, first.attempt, 'skip the sign-off', 'unlisted');
  assert.deepEqual(dispatchOne(unlisted).calls.map((entry) => entry.attempt), ['02a#1']);
  const changed = stage();
  const second = child02(changed, { status: 'needs-human', gist: HUMAN('stopped') });
  const result = decide(changed, second.attempt, 'drop the review', 'listed', true);
  assert.match(result.out, /next=replan/);
  const action = next(changed);
  assert.equal(action.action, 'replan', JSON.stringify(action));
  assert.equal(action.cause.attempt, '02#1');
  assert.equal(openOf(action)['02'].state, 'asked');
  assert.equal(openOf(action)['02'].work_state, 'stopped');
  assert.equal(openOf(action)['03'].state, 'not-started');
});

test('an answer to a needs-human reply is recorded once and the same answer again is a duplicate', () => {
  const staged = stage();
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('complete') });
  decide(staged, attempt, 'approved');
  const again = recordRaw(staged, { kind: 'decision', attempt, answer: 'approved', option: 'listed', changes_plan: false });
  assert.equal(again.status, 0, again.err);
  assert.match(again.out, /duplicate/);
  refused(recordRaw(staged, { kind: 'decision', attempt, answer: 'something else', option: 'listed', changes_plan: false }), /already answered/, 'a different answer');
});

test('a reply that carries no deliverable can be answered and run again without the code failing', () => {
  const staged = stage();
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('stopped'), file: '-', session: (reply) => piSession(staged, reply) });
  assert.equal(next(staged).action, 'decision-question');
  decide(staged, attempt, 'approved', 'listed');
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => entry.attempt), ['02a#1']);
  assert.equal(fs.readFileSync(rerun.calls[0].last_reply, 'utf8').includes(SIGN_OFF_ASK), true);
});

test('a reply with no deliverable and no child record is answered and run again from the reply the parent gave', () => {
  const staged = stage();
  const { attempt, reply } = child02(staged, { status: 'needs-human', gist: HUMAN('stopped'), file: '-' });
  decide(staged, attempt, 'approved', 'listed');
  const rerun = dispatchOne(staged);
  assert.equal(rerun.calls[0].kind, 'decision-rerun');
  assert.equal(fs.readFileSync(rerun.calls[0].last_reply, 'utf8').includes(reply.trimEnd()), true);
});

test('a failed reply of a turn that does not edit the target is a question, with no diagnosis reserved', () => {
  const staged = stage();
  const attempt = child01(staged, { reply: replyOf('failed', pathAt(staged, '01', 'survey'), 'the survey tool crashed on the second directory') });
  deliverable(staged, '01', 'survey', lf('# Survey', 'it failed'));
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt);
  assert.equal(question.work_state, 'stopped');
  assert.equal(question.request.includes('the survey tool crashed on the second directory'), true);
  assert.equal(claimsOf(staged).length, 1);
  decide(staged, attempt, 'retry the survey');
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => [entry.attempt, entry.kind, entry.mode]), [['01a#1', 'decision-rerun', 'survey']]);
});

test('a failed execute reply with a complete failure report is still diagnosed, not asked', () => {
  const staged = stage();
  runTurn(staged);
  sendAndReply(staged, dispatchOne(staged), { status: 'failed', body: FAILURE });
  const action = dispatchOne(staged);
  assert.deepEqual(action.calls.map((entry) => [entry.attempt, entry.mode]), [['02a#1', 'debug']]);
});

for (const host of [pi, cc]) {
  test(`a report the code reads as incomplete is a question carrying the code's reading, on ${host.harness}`, () => {
    const decisionRequest = stage({ host });
    runTurn(decisionRequest, host);
    const [asked] = sendAndReply(decisionRequest, dispatchOne(decisionRequest), { status: 'needs-decision', body: REQUEST_NO_WORK_STATE, host });
    clean(decisionRequest, asked);
    const first = next(decisionRequest);
    assert.equal(first.action, 'decision-question', JSON.stringify(first));
    assert.equal(first.attempt, asked);
    assert.equal(first.work_state, 'stopped');
    assert.equal(first.request.includes('the Decision request lacks: Work state'), true, first.request);
    assert.equal(first.ask.includes('the Decision request lacks: Work state'), true);

    const failure = stage({ host });
    runTurn(failure, host);
    const [failed] = sendAndReply(failure, dispatchOne(failure), { status: 'failed', body: FAILURE.replace('**Reproduction**: npm test\n', ''), host });
    clean(failure, failed);
    const second = next(failure);
    assert.equal(second.action, 'decision-question', JSON.stringify(second));
    assert.equal(second.request.includes('the Failure report lacks: Reproduction'), true, second.request);
    assert.equal(claimsOf(failure).length, 2, 'no diagnosis is reserved');
  });
}

test('a diagnosis that says ok with no deliverable is a question carrying the code\'s reading', () => {
  const staged = stage({ turns: [turnOf('01', 'execute')], items: [{ mode: 'execute', turns: ['01'] }], doc: lf('# Plan', '1. implement the fix') });
  sendAndReply(staged, dispatchOne(staged), { status: 'failed', body: FAILURE });
  sendAndReply(staged, dispatchOne(staged), { write: false });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, '01a#1');
  assert.equal(question.request.includes('the deliverable file does not exist'), true, question.request);
});

const NOTES = 'I will read notes.txt first.';
const HOST_END = {
  completed: lf('[subagent] evidence=host-ref-x', '[subagent] outcome=completed'),
  error: lf('[subagent] evidence=host-ref-x', '[subagent] outcome=error cause=provider elapsed=12s'),
  stopped: lf('[subagent] evidence=host-ref-x', '[subagent] outcome=stopped cause=delegation elapsed=95s'),
};
const HOST_UNKNOWN = {
  'an unconfirmed stop': lf('[subagent] evidence=host-ref-x', '[subagent] outcome=stop_unconfirmed cause=timeout elapsed=1800s'),
  'a completed end with unconfirmed descendants': lf('[subagent] evidence=host-ref-x', '[subagent] outcome=completed unconfirmed_descendants=2'),
  'lines with no control line': lf('[subagent] evidence=host-ref-x'),
  'a child reply with no status line and no host line': NOTES,
};

test('a Pi child that ended without a report line, and host lines that say error or stopped, are questions showing what the host said', () => {
  const ended = [['a completed end without a report line', HOST_END.completed, 'outcome=completed'], ['an error end', HOST_END.error, 'outcome=error cause=provider'], ['a stopped end', HOST_END.stopped, 'outcome=stopped cause=delegation']];
  for (const [label, reply, shown] of ended) {
    const staged = stage();
    const attempt = child01(staged, { reply });
    const question = next(staged);
    assert.equal(question.action, 'decision-question', `${label}: ${JSON.stringify(question)}`);
    assert.equal(question.attempt, attempt, label);
    assert.equal(question.work_state, 'stopped', label);
    assert.equal(question.request.includes(shown), true, `${label}: the request lacks what the host said: ${question.request}`);
    assert.equal(question.ask.includes(shown), true, `${label}: the shown text lacks what the host said`);
    assert.equal(claimsOf(staged).length, 1, label);
  }
});

test('host lines that leave the child possibly running, or that no reading can place, still stop the run', () => {
  for (const [label, reply] of Object.entries(HOST_UNKNOWN)) {
    const staged = stage();
    const attempt = child01(staged, { reply });
    const stop = next(staged);
    assert.equal(stop.action, 'stop', `${label}: ${JSON.stringify(stop)}`);
    assert.equal(stop.causes[0].attempt, attempt, label);
    assert.match(stop.causes[0].why, /stop-unconfirm/, label);
    assert.equal(claimsOf(staged).length, 1, label);
  }
});

test('an answer to a host-ended turn runs it again from the host lines, and a second such end of the same turn stops', () => {
  const staged = stage();
  const attempt = child01(staged, { reply: HOST_END.stopped });
  decide(staged, attempt, 'run it again');
  const rerun = dispatchOne(staged);
  assert.deepEqual(rerun.calls.map((entry) => [entry.attempt, entry.kind]), [['01a#1', 'decision-rerun']]);
  assert.equal(fs.readFileSync(rerun.calls[0].last_reply, 'utf8').includes('outcome=stopped cause=delegation'), true);
  record(staged, { kind: 'sent', attempt: '01a#1', call_id: 'run-01a#1' });
  record(staged, { kind: 'response', attempt: '01a#1', reply: HOST_END.stopped });
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.equal(claimsOf(staged).length, 2);
});

const INTERIM = 'I will read notes.txt first.';

test('a host end with no report is shown and handed on as the host\'s own lines, never as an interim message of the child record', () => {
  const human = stage();
  const attempt = child01(human, { reply: HOST_END.stopped, session: () => piSession(human, INTERIM) });
  const question = next(human);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.ask.includes('outcome=stopped cause=delegation'), true);
  assert.equal(question.ask.includes(INTERIM) || question.request.includes(INTERIM), false, 'the question shows the child\'s interim message');
  decide(human, attempt, 'run it again');
  const rerun = dispatchOne(human).calls[0];
  const handed = fs.readFileSync(rerun.last_reply, 'utf8');
  assert.equal(handed.includes('outcome=stopped cause=delegation'), true, handed);
  assert.equal(handed.includes(INTERIM), false, 'the rerun is handed the child\'s interim message');

  const llm = stage({ decider: 'llm' });
  child01(llm, { reply: HOST_END.error, session: () => piSession(llm, INTERIM) });
  const call = dispatchOne(llm).calls[0];
  assert.equal(call.kind, 'decision-turn');
  const last = fs.readFileSync(path.join(llm.dir, '01-survey-last-reply.md'), 'utf8');
  assert.equal(last.includes('outcome=error cause=provider'), true, last);
  assert.equal(last.includes(INTERIM), false, 'the decision turn is handed the child\'s interim message');
});

test('under --decider=llm a non-ok report reaches a decision turn that is handed the last reply by path', () => {
  const cases = [
    ['a needs-human reply', (staged) => child02(staged, { status: 'needs-human', gist: HUMAN('stopped') }).attempt, '02', SIGN_OFF_ASK],
    ['a blocked reply', (staged) => child02(staged, { status: 'blocked', gist: BLOCKED('stopped') }).attempt, '02', 'the lockfile is stale'],
    ['an incomplete Decision request', (staged) => child02(staged, { status: 'needs-decision', gist: 'which store?', body: REQUEST_NO_WORK_STATE }).attempt, '02', 'which store?'],
    ['a failed reply of a survey', (staged) => child01(staged, { reply: replyOf('failed', pathAt(staged, '01', 'survey'), 'the survey tool crashed') }), '01', 'the survey tool crashed'],
    ['a host end without a report', (staged) => child01(staged, { reply: HOST_END.stopped }), '01', 'outcome=stopped cause=delegation'],
  ];
  for (const [label, make, origin, said] of cases) {
    const staged = stage({ decider: 'llm' });
    make(staged);
    if (origin === '01') deliverable(staged, '01', 'survey', lf('# Survey', 'it failed'));
    const action = dispatchOne(staged);
    const call = action.calls[0];
    assert.deepEqual([call.attempt, call.kind], [`${origin}a#1`, 'decision-turn'], label);
    const last = slashed(path.join(staged.dir, `${origin}-${origin === '01' ? 'survey' : 'execute'}-last-reply.md`));
    assert.equal(contextOf(call).includes(last), true, `${label}: the decision turn is not handed the last reply: ${contextOf(call)}`);
    assert.equal(fs.readFileSync(last, 'utf8').includes(said), true, `${label}: the last reply file lacks what the child said`);
    assert.equal(call.args.contextMode, undefined, `${label}: only a rerun is handed the reply by handoff`);
    assert.equal(fs.existsSync(path.join(staged.dir, `${origin}a-remaining.md`)), true, label);
  }
});

test('under --decider=llm the decision turn of a non-ok report is told which reply to read and the Work state the code read', () => {
  for (const [workState, gist] of [['complete', HUMAN('complete')], ['stopped', HUMAN('stopped')], ['stopped', HUMAN()]]) {
    const staged = stage({ decider: 'llm' });
    child02(staged, { status: 'needs-human', gist });
    const call = dispatchOne(staged).calls[0];
    const last = slashed(path.join(staged.dir, '02-execute-last-reply.md'));
    const text = textOf(call);
    assert.equal(text.split(last).length - 1 >= 2, true, `the turn is not told in words which reply to read: ${text}`);
    assert.equal(text.includes(`work-state=${workState}`), true, `the turn is not told the Work state the code read (${workState})`);
  }
});

test('under --decider=llm the Work state of a non-ok report is the one the code read, not the one the decision turn wrote', () => {
  const unread = stage({ decider: 'llm' });
  const first = child02(unread, { status: 'needs-human', gist: HUMAN() });
  adjudicate(unread, dispatchOne(unread), { line: ADJUDICATION('complete', 'listed', 'unchanged') });
  const rerun = dispatchOne(unread);
  assert.deepEqual(rerun.calls.map((entry) => [entry.attempt, entry.kind]), [['02b#1', 'decision-rerun']], `a reply with no Work state is stopped work: ${first.attempt}`);

  const read = stage({ decider: 'llm' });
  child02(read, { status: 'needs-human', gist: HUMAN('complete') });
  adjudicate(read, dispatchOne(read), { line: ADJUDICATION('stopped', 'listed', 'unchanged') });
  const judge = next(read);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.deepEqual(judge.attempts.map((entry) => entry.attempt), ['02#1']);
});

test('a decision turn that returns needs-human is a question for a person about the turn it was asked about', () => {
  const staged = stage({ decider: 'llm' });
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('complete') });
  const action = dispatchOne(staged);
  const gist = lf('Reason: the policy forbids waiving the sign-off', 'Human request: say whether the sign-off may be waived');
  adjudicate(staged, action, { reply: lf(gist.trimEnd(), `status: needs-human; file: ${decisionTurnFile(staged, '02a')}`) });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt, 'the question is about the asking attempt');
  for (const piece of ['Reason: the policy forbids waiving the sign-off', 'Human request: say whether the sign-off may be waived', SIGN_OFF_ASK]) {
    assert.equal(question.ask.includes(piece), true, `the shown text lacks: ${piece}`);
  }
  assert.equal(claimsOf(staged).length, 3, 'nothing is reserved while the person is asked');
});

test('a person answers the asking turn after its decision turn returned needs-human, and no further decision turn is reserved', () => {
  const make = () => {
    const staged = stage({ decider: 'llm' });
    const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('complete') });
    const action = dispatchOne(staged);
    adjudicate(staged, action, { reply: lf('Reason: the policy forbids waiving', 'Human request: say whether it may be waived', `status: needs-human; file: ${decisionTurnFile(staged, '02a')}`) });
    return { staged, attempt };
  };
  const kept = make();
  const result = decide(kept.staged, kept.attempt, 'it may not be waived: go ahead as planned');
  assert.match(result.out, /next=judge/);
  assert.equal(next(kept.staged).action, 'judge');
  accept(kept.staged, kept.attempt);
  assert.deepEqual(dispatchOne(kept.staged).calls.map((entry) => entry.attempt), ['03#1']);

  const rerun = make();
  decide(rerun.staged, rerun.attempt, 'waive it', 'unlisted');
  const action = dispatchOne(rerun.staged);
  assert.deepEqual(action.calls.map((entry) => [entry.attempt, entry.kind]), [['02b#1', 'decision-rerun']]);

  const replanned = make();
  const answered = decide(replanned.staged, replanned.attempt, 'drop the review', 'listed', true);
  assert.match(answered.out, /next=replan/, 'a needs-human answer that changes the plan re-plans, whatever its Work state');
  assert.equal(claimsOf(replanned.staged).length, 3, 'a person\'s answer reserves no further decision turn');
});

test('under --decider=llm a person cannot answer a non-ok report before its decision turn has asked, or after it adjudicated', () => {
  const staged = stage({ decider: 'llm' });
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('complete') });
  refused(recordRaw(staged, { kind: 'decision', attempt, answer: 'approved', option: 'listed', changes_plan: false }), /decider=llm/, 'before the decision turn');
  const action = dispatchOne(staged);
  refused(recordRaw(staged, { kind: 'decision', attempt, answer: 'approved', option: 'listed', changes_plan: false }), /decider=llm/, 'while the decision turn runs');
  adjudicate(staged, action);
  refused(recordRaw(staged, { kind: 'decision', attempt, answer: 'approved', option: 'listed', changes_plan: false }), /decider=llm|already answered/, 'after it adjudicated');
});

test('a decision turn that returns blocked stops the run as reported, and the third decision turn of a turn stops it at the cap', () => {
  const blocked = stage({ decider: 'llm' });
  child02(blocked, { status: 'needs-human', gist: HUMAN('stopped') });
  adjudicate(blocked, dispatchOne(blocked), { status: 'blocked', reply: lf('Reason: cannot read the remaining file', `status: blocked; file: ${decisionTurnFile(blocked, '02a')}`) });
  const stop = next(blocked);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why, cause.effective]), [['02a#1', 'reported', 'blocked']]);

  const capped = stage({ decider: 'llm' });
  child02(capped, { status: 'needs-human', gist: HUMAN('stopped') });
  adjudicate(capped, dispatchOne(capped), { line: ADJUDICATION('stopped') });
  const second = dispatchOne(capped);
  assert.deepEqual(second.calls.map((entry) => entry.attempt), ['02b#1']);
  sendAndReply(capped, second, { status: 'needs-human', reply: lf(HUMAN('stopped'), `status: needs-human; file: ${pathAt(capped, '02b', 'execute')}`) });
  const turn = dispatchOne(capped);
  assert.deepEqual(turn.calls.map((entry) => [entry.attempt, entry.kind]), [['02c#1', 'decision-turn']]);
  adjudicate(capped, turn, { line: ADJUDICATION('stopped') });
  const again = dispatchOne(capped);
  assert.deepEqual(again.calls.map((entry) => entry.attempt), ['02d#1']);
  sendAndReply(capped, again, { status: 'needs-human', reply: lf(HUMAN('stopped'), `status: needs-human; file: ${pathAt(capped, '02d', 'execute')}`) });
  const end = next(capped);
  assert.equal(end.action, 'stop', JSON.stringify(end));
  assert.equal(end.causes[0].why, 'decision-cap');
  assert.equal(end.causes[0].attempt, '02d#1');
});

test('on Claude Code a needs-human reply is a question only after a clean deny scan, and a denial stays blocked', () => {
  const clear = stage({ host: cc });
  const first = child02(clear, { status: 'needs-human', gist: HUMAN('stopped'), host: cc });
  assert.equal(next(clear).action, 'decision-question', 'a scanned clean reply asks');
  assert.equal(first.attempt, '02#1');

  const unscanned = stage({ host: cc });
  runTurn(unscanned, cc);
  const [entry] = dispatchOne(unscanned).calls;
  record(unscanned, { kind: 'sent', attempt: entry.attempt, call_id: entry.args.description });
  deliverable(unscanned, '02', 'execute');
  record(unscanned, { kind: 'response', attempt: entry.attempt, reply: replyOf('needs-human', pathAt(unscanned, '02', 'execute'), HUMAN('stopped')) });
  assert.equal(next(unscanned).action, 'deny-scan', 'nothing is asked before the scan');

  const denied = stage({ host: cc });
  runTurn(denied, cc);
  const [again] = dispatchOne(denied).calls;
  record(denied, { kind: 'sent', attempt: again.attempt, call_id: again.args.description });
  deliverable(denied, '02', 'execute');
  record(denied, { kind: 'response', attempt: again.attempt, reply: replyOf('needs-human', pathAt(denied, '02', 'execute'), HUMAN('stopped')) });
  record(denied, { kind: 'observation', attempt: again.attempt, what: 'deny-scan', verdict: 'DENIED' });
  const stop = next(denied);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why, cause.effective]), [[again.attempt, 'reported', 'blocked']]);
});

test('a second, different reply to a turn that asked is a conflict that stops the run, not a question', () => {
  const staged = stage();
  const { attempt, file } = child02(staged, { status: 'needs-human', gist: HUMAN('stopped') });
  assert.match(record(staged, { kind: 'response', attempt, reply: replyOf('ok', file) }).out, /conflict/);
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.deepEqual(stop.causes.map((cause) => [cause.attempt, cause.why]), [[attempt, 'conflicting-results']]);
});

test('the child record decides the status of a reply: a copy that says ok does not hide a blocked record', () => {
  const staged = stage();
  runTurn(staged);
  const [entry] = dispatchOne(staged).calls;
  const file = pathAt(staged, '02', 'execute');
  deliverable(staged, '02', 'execute');
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, lf(BLOCKED('stopped'), `status: blocked; file: ${file}`)) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', file, 'finished everything') });
  assert.equal(rows(staged).find((row) => row.record === 'observation' && row.what === 'record-reply').verdict, 'mismatch');
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, entry.attempt);
  assert.equal(question.request.includes('the lockfile is stale'), true, question.request);
  assert.equal(question.request.includes('finished everything'), false, 'the copy\'s words are not the child\'s');
});

test('the child record decides the status of a reply: a copy that says blocked does not hide an ok record', () => {
  const staged = stage();
  runTurn(staged);
  const [entry] = dispatchOne(staged).calls;
  const file = pathAt(staged, '02', 'execute');
  deliverable(staged, '02', 'execute');
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, replyOf('ok', file, 'finished everything')) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('blocked', file, 'Reason: the lockfile is stale') });
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  const { reply } = judge.attempts[0].material;
  assert.equal(reply.status, 'ok');
  assert.equal(reply.record, 'mismatch', 'the disagreement stays visible to the judge');
  assert.equal(reply.gist.includes('finished everything'), true, 'the gist is the record\'s');
});

test('a record whose gist differs from the copy does not stop the run, and the record\'s gist is what the judge reads', () => {
  const staged = stage();
  runTurn(staged);
  const [entry] = dispatchOne(staged).calls;
  const file = pathAt(staged, '02', 'execute');
  deliverable(staged, '02', 'execute');
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, replyOf('ok', file, 'did half the work')) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', file, 'did the work') });
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.equal(judge.attempts[0].material.reply.record, 'mismatch');
  assert.equal(judge.attempts[0].material.reply.gist.includes('did half the work'), true);
});

test('a child record that cannot be read leaves the parent\'s copy as the reply', () => {
  const staged = stage();
  runTurn(staged);
  const [entry] = dispatchOne(staged).calls;
  const file = pathAt(staged, '02', 'execute');
  deliverable(staged, '02', 'execute');
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: 'none' });
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', file, 'did the work') });
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.equal(judge.attempts[0].material.reply.record, 'none');
  assert.equal(judge.attempts[0].material.reply.status, 'ok');
});

test('on Claude Code the transcript decides the status of a reply the same way', () => {
  const staged = stage({ host: cc });
  runTurn(staged, cc);
  const [entry] = dispatchOne(staged, cc).calls;
  const file = pathAt(staged, '02', 'execute');
  deliverable(staged, '02', 'execute');
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: entry.args.description });
  ccTranscript(staged, entry.args.description, lf(BLOCKED('stopped'), `status: blocked; file: ${file}`));
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', file, 'finished everything') });
  clean(staged, entry.attempt);
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.request.includes('the lockfile is stale'), true, question.request);
});

test('a response with no reply text takes the reply from the child record, on both hosts', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const file = slashed(deliverable(staged, '01', 'survey'));
  const reply = replyOf('ok', file, 'read from the record');
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply) });
  const done = recordRaw(staged, { kind: 'response', attempt: entry.attempt });
  assert.equal(done.status, 0, done.err);
  assert.equal(rows(staged).find((row) => row.record === 'response').reply, reply, 'the ledger holds the reply the record shows');
  assert.equal(next(staged).action, 'judge');

  const claude = stage({ host: cc });
  const [call] = dispatchOne(claude).calls;
  const written = slashed(deliverable(claude, '01', 'survey'));
  record(claude, { kind: 'sent', attempt: call.attempt, call_id: call.args.description });
  ccTranscript(claude, call.args.description, replyOf('ok', written, 'read from the transcript'));
  const ended = recordRaw(claude, { kind: 'response', attempt: call.attempt });
  assert.equal(ended.status, 0, ended.err);
  assert.equal(rows(claude).find((row) => row.record === 'response').reply, replyOf('ok', written, 'read from the transcript'));
});

test('a response with no reply text is refused when the child record gives no finished reply, and nothing is recorded', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  refused(recordRaw(staged, { kind: 'response', attempt: entry.attempt }), /child-session observation/, 'no record named');
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: 'none' });
  refused(recordRaw(staged, { kind: 'response', attempt: entry.attempt }), /record/, 'a record that is not there');
  assert.equal(rows(staged).some((row) => row.record === 'response'), false);

  const noStatus = stage();
  const [bare] = dispatchOne(noStatus).calls;
  record(noStatus, { kind: 'sent', attempt: bare.attempt, call_id: `run-${bare.attempt}` });
  record(noStatus, { kind: 'observation', attempt: bare.attempt, what: 'child-session', path: piSession(noStatus, NOTES) });
  refused(recordRaw(noStatus, { kind: 'response', attempt: bare.attempt }), /no status line/, 'a Pi record whose last message has no status line');
  assert.equal(rows(noStatus).some((row) => row.record === 'response'), false);

  const claude = stage({ host: cc });
  const [call] = dispatchOne(claude).calls;
  record(claude, { kind: 'sent', attempt: call.attempt, call_id: call.args.description });
  refused(recordRaw(claude, { kind: 'response', attempt: call.attempt }), /record/, 'no transcript');
  assert.equal(rows(claude).some((row) => row.record === 'response'), false);
});

const HALT = { kind: 'halt', evidence: 'user message: stop the run here' };

test('a person halting the run ends it as person-stopped and reserves nothing more', () => {
  const staged = stage();
  child02(staged, { status: 'needs-human', gist: HUMAN('stopped') });
  assert.equal(next(staged).action, 'decision-question');
  const result = record(staged, HALT);
  assert.match(result.out, /next=stop/);
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.equal(stop.causes[0].why, 'person-stopped');
  assert.match(reportOf(staged), /state=stopped/);
  const again = recordRaw(staged, HALT);
  assert.equal(again.status, 0, again.err);
  assert.match(again.out, /duplicate/);
  assert.equal(claimsOf(staged).length, 2);
});

test('a halt works at a human gate too, and takes evidence, a started plan and no other field', () => {
  const gated = stage(GATED);
  runTurn(gated);
  runTurn(gated);
  assert.equal(next(gated).action, 'gate-question');
  record(gated, HALT);
  assert.equal(next(gated).causes[0].why, 'person-stopped');
  const unstarted = stage({ started: false });
  refused(recordRaw(unstarted, HALT), /not been started/, 'before the start');
  const staged = stage();
  child02(staged, { status: 'needs-human', gist: HUMAN('stopped') });
  misused(recordRaw(staged, { kind: 'halt' }), /evidence/, 'no evidence');
  misused(recordRaw(staged, { kind: 'halt', evidence: '  ' }), /evidence/, 'blank evidence');
});


test('a question about a Decision request carries its text, its options and the step it asks about', () => {
  const staged = stage();
  runTurn(staged);
  sendAndReply(staged, dispatchOne(staged), { status: 'needs-decision', body: DECISION('complete', 'the review may be dropped') });
  const question = next(staged);
  assert.equal(question.action, 'decision-question');
  assert.equal(typeof question.ask, 'string');
  for (const piece of ['implement the fix', '**Question**: which store?', '**Options**: A (fast), B (safe)', '**Impact on remaining steps**: the review may be dropped', '**Work state**: complete', question.deliverable]) {
    assert.equal(question.ask.includes(piece), true, `the shown text lacks: ${piece}\n${question.ask}`);
  }
  assert.equal(question.ask.includes(question.request), true, 'the section is shown as the child wrote it');
});

const PARALLEL = {
  turns: [turnOf('01', 'survey'), turnOf('02', 'survey'), { key: '03', mode: 'review-dev', inputs: ['01', '02'] }],
  items: [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
  groups: [['01', '02'], ['03']],
  doc: lf('# Plan', '1. survey the storage', '2. survey the queue', '3. review both'),
};

function parallelAsks(staged) {
  dispatchOne(staged);
  record(staged, { kind: 'sent', attempt: '01#1', call_id: 'run-a' });
  record(staged, { kind: 'sent', attempt: '02#1', call_id: 'run-b' });
  const first = deliverable(staged, '01', 'survey', lf('# Storage survey', 'partial'));
  record(staged, { kind: 'response', attempt: '01#1', reply: replyOf('needs-human', slashed(first), HUMAN('stopped')) });
  const second = deliverable(staged, '02', 'survey', DECISION('stopped'));
  record(staged, { kind: 'response', attempt: '02#1', reply: replyOf('needs-decision', slashed(second), 'two queues fit') });
}

test('questions of one group come in turn, each with its own options, as the earlier ones are answered', () => {
  const staged = stage(PARALLEL);
  parallelAsks(staged);
  const first = next(staged);
  assert.equal(first.action, 'decision-question', JSON.stringify(first));
  assert.equal(first.attempt, '01#1');
  assert.equal(first.ask.includes(SIGN_OFF_ASK), true);
  decide(staged, '01#1', 'skip it', 'unlisted');
  const second = next(staged);
  assert.equal(second.action, 'decision-question', JSON.stringify(second));
  assert.equal(second.attempt, '02#1');
  assert.equal(second.ask.includes('**Options**: A (fast), B (safe)'), true);
});

test('the report lists every question still waiting for a person with the text of its options', () => {
  const staged = stage(PARALLEL);
  parallelAsks(staged);
  const text = reportOf(staged);
  for (const piece of [SIGN_OFF_ASK, '**Options**: A (fast), B (safe)', '**Question**: which store?']) {
    assert.equal(text.includes(piece), true, `the report lacks: ${piece}\n${text}`);
  }
  const gated = stage(GATED);
  runTurn(gated);
  runTurn(gated);
  const waiting = reportOf(gated);
  assert.equal(waiting.includes('review the change'), true, `the report does not name the step a gate holds back\n${waiting}`);
});

function gateTarget(staged, { recorded, copied }) {
  runTurn(staged);
  const [entry] = dispatchOne(staged).calls;
  const file = pathAt(staged, '02', 'execute');
  deliverable(staged, '02', 'execute', DECISION('complete'));
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, replyOf('ok', file, recorded)) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', file, copied) });
  accept(staged, entry.attempt);
  return next(staged);
}

test('a gate question shows what the target produced, what it holds back and the two things a person can answer', () => {
  const question = gateTarget(stage(GATED), { recorded: 'the gist of the target', copied: 'the gist of the target' });
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  assert.equal(typeof question.ask, 'string');
  for (const piece of ['implement the fix', 'review the change', 'the gist of the target', '**Options**: A (fast), B (safe)']) {
    assert.equal(question.ask.includes(piece), true, `the shown text lacks: ${piece}\n${question.ask}`);
  }
  assert.match(question.ask, /approve/i);
  assert.match(question.ask, /reject/i);
});

test('a gate question takes the gist of the target from the child record when the parent\'s copy differs', () => {
  const question = gateTarget(stage(GATED), { recorded: 'recorded gist text', copied: 'copied gist text' });
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  assert.equal(question.ask.includes('recorded gist text'), true, question.ask);
  assert.equal(question.ask.includes('copied gist text'), false);
});

test('a gate question over a deliverable with no Decision request says nothing of one', () => {
  const staged = stage(GATED);
  runTurn(staged);
  runTurn(staged);
  const question = next(staged);
  assert.equal(question.action, 'gate-question');
  assert.equal(question.ask.includes('did the work'), true);
  assert.equal(question.ask.includes('**Options**'), false);
});

const slow = { ...pi, timeout: 1234 };

test('every call of a Pi dispatch carries the steer message of its turn, naming its deadline and how to stop', () => {
  const staged = stage({ ...PARALLEL, host: slow });
  const action = dispatchOne(staged);
  assert.equal(action.calls.length, 2);
  for (const call of action.calls) {
    assert.equal(typeof call.steer_message, 'string', `${call.attempt} has no steer message`);
    assert.equal(call.steer_message.includes('1234'), true, call.steer_message);
    assert.equal(call.steer_message.includes('needs-decision'), true);
    assert.equal(call.steer_message.includes('## Decision request'), true);
    assert.equal(call.deadline, 1234);
  }
});

test('the steer message follows the call of an inserted turn and of a launch run again, and a decision turn is told to return needs-human', () => {
  const recovery = stage({ host: slow });
  runTurn(recovery, slow);
  sendAndReply(recovery, dispatchOne(recovery), { status: 'failed', body: FAILURE });
  const debug = dispatchOne(recovery).calls[0];
  assert.equal(debug.mode, 'debug');
  assert.equal(debug.steer_message.includes('1234'), true);

  const relaunch = stage({ host: slow });
  dispatchOne(relaunch);
  record(relaunch, { kind: 'observation', attempt: '01#1', what: 'launch-refused', reason: 'rejected', detail: 'model value outside the allowed list' });
  const again = dispatchOne(relaunch).calls[0];
  assert.equal(again.attempt, '01#2');
  assert.equal(again.steer_message.includes('1234'), true);

  const llm = stage({ decider: 'llm', host: slow });
  child02(llm, { status: 'needs-human', gist: HUMAN('stopped') });
  const turn = dispatchOne(llm).calls[0];
  assert.equal(turn.kind, 'decision-turn');
  assert.equal(turn.steer_message.includes('1234'), true);
  assert.equal(turn.steer_message.includes('needs-human'), true, turn.steer_message);
  assert.equal(turn.steer_message.includes('needs-decision'), false, 'a decision turn has no needs-decision to return');
});

test('a Claude Code call carries no steer message', () => {
  const staged = stage({ host: cc });
  const action = dispatchOne(staged);
  assert.equal('steer_message' in action.calls[0], false);
});

test('a steer the host accepted leaves the reply to be read as it is: ok goes to judgement and the judge sees the steer', () => {
  const staged = stage();
  const [attempt] = sendAndReply(staged, dispatchOne(staged));
  record(staged, { kind: 'observation', attempt, what: 'steer-accepted' });
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.equal(JSON.stringify(judge.attempts[0].material).toLowerCase().includes('steer'), true, 'the material does not show the steer');
  assert.match(reportOf(staged), /steer/i);
});

test('a steered turn that returns needs-decision is a question, and one that returns failed is diagnosed', () => {
  const asked = stage();
  runTurn(asked);
  const [attempt] = sendAndReply(asked, dispatchOne(asked), { status: 'needs-decision', body: DECISION('stopped') });
  record(asked, { kind: 'observation', attempt, what: 'steer-accepted' });
  const question = next(asked);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt);
  assert.equal(question.ask.includes('**Options**: A (fast), B (safe)'), true);
  decide(asked, attempt, 'continue the remaining work', 'listed');
  assert.deepEqual(dispatchOne(asked).calls.map((entry) => [entry.attempt, entry.kind]), [['02a#1', 'decision-rerun']]);

  const failed = stage();
  runTurn(failed);
  const [second] = sendAndReply(failed, dispatchOne(failed), { status: 'failed', body: FAILURE });
  record(failed, { kind: 'observation', attempt: second, what: 'steer-accepted' });
  assert.deepEqual(dispatchOne(failed).calls.map((entry) => [entry.attempt, entry.mode]), [['02a#1', 'debug']]);
});

test('a decision turn that was steered and returned needs-human is the question of the turn it was asked about', () => {
  const staged = stage({ decider: 'llm' });
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('stopped') });
  const action = dispatchOne(staged);
  const [entry] = action.calls;
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'steer-accepted' });
  adjudicate(staged, action, { reply: lf('Reason: ran out of time before a ruling', 'Human request: settle the open question', `status: needs-human; file: ${decisionTurnFile(staged, '02a')}`) });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt);
});

const { sectionBody } = require(path.join(scriptsDir, 'taskflow_pj.js'));

function taskRun(extra = {}) {
  const task = path.join(root, `task${++counter}.md`);
  fs.writeFileSync(task, lf('# Task', '', '## Next Steps', '', '1. survey the layout', '2. implement the fix', '3. review the change', '', '<!-- @log:begin -->', '<!-- @log:end -->'));
  return { task, staged: stage({ ...extra, source: { kind: 'taskflow-next-steps', file: slashed(task) } }) };
}

const writebackOf = (staged) => /^OK report [^\n]* writeback=(\w+)$/m.exec(reportOf(staged))[1];

function applyBody(task, printed) {
  const text = fs.readFileSync(task, 'utf8');
  const heading = '## Next Steps\n';
  const section = heading + sectionBody(text);
  assert.equal(text.includes(section), true, 'the task file holds the section next-steps read');
  fs.writeFileSync(task, text.replace(section, () => heading + printed.slice(printed.indexOf('\n') + 1)));
}

test('the first line of a report of a run that is not of a task says writeback=none in every state', () => {
  const unstarted = stage({ started: false });
  assert.match(reportOf(unstarted), /^OK report state=not-started [^\n]* writeback=none$/m);
  const waiting = stage();
  dispatchOne(waiting);
  assert.match(reportOf(waiting), /^OK report state=waiting [^\n]* writeback=none$/m);
  const stopped = stage();
  child02(stopped, { status: 'needs-human', gist: HUMAN('stopped') });
  record(stopped, HALT);
  assert.match(reportOf(stopped), /^OK report state=stopped [^\n]* writeback=none$/m);
  const ended = stage();
  runTurn(ended);
  runTurn(ended);
  runTurn(ended);
  assert.match(reportOf(ended), /^OK report state=ended [^\n]* writeback=none$/m);
});

test('the report of a finished run of a task says writeback=applies, then settle once its Next Steps were replaced, then none once settled', () => {
  const { task, staged } = taskRun();
  runTurn(staged);
  runTurn(staged);
  assert.equal(writebackOf(staged), 'none', 'a run that is still going writes nothing back');
  runTurn(staged);
  assert.equal(writebackOf(staged), 'applies');
  const printed = cli(['next-steps', '--run', staged.dir]);
  assert.equal(printed.status, 0, printed.err);
  assert.match(printed.out, /kept=0 removed=3 settles=yes/);
  assert.equal(writebackOf(staged), 'applies', 'printing writes nothing');
  applyBody(task, printed.out);
  assert.equal(writebackOf(staged), 'settle');
  const settled = cli(['settle', '--run', staged.dir]);
  assert.equal(settled.status, 0, settled.err);
  assert.equal(writebackOf(staged), 'none');
});

test('a task run a person halted at a gate nobody answered is written back, keeping the gated step and the one it holds', () => {
  const { staged } = taskRun(GATED);
  runTurn(staged);
  runTurn(staged);
  assert.equal(next(staged).action, 'gate-question');
  record(staged, HALT);
  assert.equal(writebackOf(staged), 'applies');
  const printed = cli(['next-steps', '--run', staged.dir]);
  assert.equal(printed.status, 0, printed.err);
  assert.match(printed.out, /kept=2 removed=1 settles=no/);
});

test('the report of a run that stopped on a child\'s own report shows the gist of that report', () => {
  const staged = stage({ host: cc });
  runTurn(staged, cc);
  const [entry] = dispatchOne(staged, cc).calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: entry.args.description });
  deliverable(staged, '02', 'execute');
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('needs-human', pathAt(staged, '02', 'execute'), HUMAN('stopped')) });
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'DENIED' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  const text = reportOf(staged);
  assert.equal(text.includes(SIGN_OFF_ASK), true, `the report does not show what the child said\n${text}`);
});

function surveyAnswered(staged, child) {
  const host = staged.host;
  const [entry] = dispatchOne(staged).calls;
  const reply = replyOf('ok', slashed(deliverable(staged, '01', 'survey')));
  const options = child === null ? null : typeof child === 'function' ? child(entry) : child;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
  if (options !== null && host.harness === 'pi') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession(staged, reply, options) });
  if (options !== null && host.harness === 'cc') ccTranscript(staged, entry.args.description, reply, options);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  clean(staged, entry.attempt);
  return entry;
}

for (const host of [pi, cc]) {
  test(`a child record that shows no read of its task file is a question carrying the code's reading, on ${host.harness}`, () => {
    const staged = stage({ host });
    const entry = surveyAnswered(staged, { read: false });
    const question = next(staged);
    assert.equal(question.action, 'decision-question', JSON.stringify(question));
    assert.equal(question.attempt, entry.attempt);
    assert.equal(question.work_state, 'stopped');
    assert.equal(question.request.includes(`no read of its task file ${entry.task_file}`), true, question.request);
    assert.equal(rows(staged).some((row) => row.record === 'judgement'), false, 'nothing judged the reply that came without the read');
    assert.equal(claimsOf(staged).length, 1);
  });

  test(`a child record that shows the read of its task file, by a file tool or in a shell command, is judged, on ${host.harness}`, () => {
    for (const [label, child] of [['a file tool', () => ({})], ['a shell command', (call) => ({ read: false, shell: `cat ${call.task_file}` })]]) {
      const staged = stage({ host });
      surveyAnswered(staged, child);
      const judge = next(staged);
      assert.equal(judge.action, 'judge', `${label}: ${JSON.stringify(judge)}`);
      assert.equal(judge.attempts[0].material.observed.includes('task-file-read'), true, label);
      assert.equal(judge.attempts[0].material.unknown.includes('task-file-read'), false, label);
    }
  });
  test(`a child record that cannot be read leaves the read of the task file unknown, never a question, on ${host.harness}`, () => {
    const absent = stage({ host });
    surveyAnswered(absent, null);
    const judge = next(absent);
    assert.equal(judge.action, 'judge', JSON.stringify(judge));
    assert.equal(judge.attempts[0].material.unknown.includes('task-file-read'), true);
    assert.equal(judge.attempts[0].material.observed.includes('task-file-read'), false);
    assert.equal(rows(absent).some((row) => row.record === 'observation' && row.what === 'report-incomplete'), false);
    if (host.harness === 'pi') {
      const named = stage({ host });
      const [entry] = dispatchOne(named).calls;
      record(named, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
      record(named, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: 'none' });
      record(named, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', slashed(deliverable(named, '01', 'survey'))) });
      const again = next(named);
      assert.equal(again.action, 'judge', JSON.stringify(again));
      assert.equal(again.attempts[0].material.unknown.includes('task-file-read'), true);
    }
  });
}

test('a Pi child whose first message is not the prompt sent is not told it skipped its task file: the read is unknown', () => {
  const staged = stage();
  surveyAnswered(staged, { read: false, prompt: 'Task: something else entirely' });
  const judge = next(staged);
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.equal(judge.attempts[0].material.prompt_sent, 'mismatch');
  assert.equal(judge.attempts[0].material.unknown.includes('task-file-read'), true);
});

test('a denied turn whose record shows no read of its task file stops as denied, and is not asked about as a skipped read', () => {
  const staged = stage({ host: cc });
  const [call] = dispatchOne(staged).calls;
  const reply = replyOf('ok', slashed(deliverable(staged, '01', 'survey')));
  record(staged, { kind: 'sent', attempt: call.attempt, call_id: call.args.description });
  ccTranscript(staged, call.args.description, reply, { read: false });
  record(staged, { kind: 'response', attempt: call.attempt, reply });
  record(staged, { kind: 'observation', attempt: call.attempt, what: 'deny-scan', verdict: 'DENIED' });
  const stop = next(staged);
  assert.equal(stop.action, 'stop', JSON.stringify(stop));
  assert.equal(stop.causes[0].attempt, call.attempt);
  assert.notEqual(stop.causes[0].why, 'report-incomplete');
  assert.equal(claimsOf(staged).length, 1);
});

NODE
