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

function next(staged) {
  const held = staged.returned ?? null;
  staged.returned = null;
  if (held !== null && held.ledger === ledgerText(staged)) return remember(staged, held.action);
  const result = cli(['next', '--run', staged.dir], scriptsDir, staged.env);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return remember(staged, parsed(result));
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

const HOST_END = {
  completed: lf('[subagent] evidence=host-ref-x', '[subagent] outcome=completed'),
  error: lf('[subagent] evidence=host-ref-x', '[subagent] outcome=error cause=provider elapsed=12s'),
  stopped: lf('[subagent] evidence=host-ref-x', '[subagent] outcome=stopped cause=delegation elapsed=95s'),
};

const fragments = JSON.parse(fs.readFileSync(path.join(scriptsDir, 'prompt_fragments.json'), 'utf8'));
const READER_NOTE = /The reader was skipped: |A read-only reader child extracted from the deliverable/;
const APPROVER = lf('# Report', 'done', '', '## Verification', 'ran the suite: 12 passed', '', '## For the approver', '1. Which store? A (assumed): keep the file store. B: move to SQLite.', '', '## Notes', 'NOTES-AFTER');

function begin(staged, { until = null } = {}) {
  state.claim(staged.ledger, { kind: 'start', keys: ['r0'], data: { approval: 'user-plan', evidence: 'user message: run r0', hash: staged.hash, session: staged.env.CLAUDE_CODE_SESSION_ID || staged.env.PI_SESSION_ID, at: Date.now(), until, released: [], flags: [] } });
}

function gated(body) {
  const staged = stage(GATED);
  runTurn(staged);
  const action = dispatchOne(staged);
  for (const attempt of sendAndReply(staged, action, body === undefined ? {} : { body })) accept(staged, attempt);
  return staged;
}

const readFiles = (staged) => fs.readdirSync(staged.dir).filter((name) => name.startsWith('read-'));

test('accepting the target of a gate returns the gate question at once, and next and report agree', () => {
  const staged = stage(GATED);
  runTurn(staged);
  const [attempt] = sendAndReply(staged, dispatchOne(staged));
  const done = recordRaw(staged, { kind: 'judgement', attempt, accept: true, reason: 'meets the item' });
  assert.equal(done.status, 0, done.err);
  assert.match(done.out, /OK record kind=judgement attempt=02#1 next=gate-question/);
  const question = next(staged);
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  assert.equal(question.gate.id, '02');
  assert.doesNotMatch(question.ask, READER_NOTE);
  assert.match(reportOf(staged), /next=gate-question/);
  assert.deepEqual(readFiles(staged), []);
});

test('only the prompt of a gate\'s target asks for what the person who approves it should decide', () => {
  const staged = stage(GATED);
  const survey = runTurn(staged);
  const target = runTurn(staged);
  assert.equal(next(staged).action, 'gate-question');
  record(staged, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: approved' });
  const held = dispatchOne(staged);
  assert.equal(textOf(target.calls[0]).includes(fragments.approverSection), true, 'the target is not asked');
  assert.equal(textOf(survey.calls[0]).includes(fragments.approverSection), false, 'a turn before the gate is asked');
  assert.equal(textOf(held.calls[0]).includes(fragments.approverSection), false, 'the held turn is asked');
  const plain = stage();
  assert.equal(textOf(dispatchOne(plain).calls[0]).includes(fragments.approverSection), false, 'a plan with no gate is asked');
});

test('a rerun of a gate\'s target is asked too, and a decision turn about it is not', () => {
  const staged = stage({ ...GATED, decider: 'llm' });
  child02(staged, { status: 'needs-decision', gist: 'which store?', body: DECISION('stopped') });
  const turn = dispatchOne(staged);
  assert.equal(turn.calls[0].kind, 'decision-turn');
  assert.equal(textOf(turn.calls[0]).includes(fragments.approverSection), false, 'the decision turn is asked');
  adjudicate(staged, turn, { line: ADJUDICATION('stopped') });
  const rerun = dispatchOne(staged);
  assert.equal(rerun.calls[0].kind, 'decision-rerun', JSON.stringify(rerun.calls[0].kind));
  assert.equal(textOf(rerun.calls[0]).includes(fragments.approverSection), true, 'the rerun is not asked');
});

test('the gate question carries what the target\'s child wrote for the approver, verbatim and no further than its section', () => {
  const staged = gated(APPROVER);
  const question = next(staged);
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  const shown = 'For the approver, as its child wrote it:\n1. Which store? A (assumed): keep the file store. B: move to SQLite.';
  assert.equal(question.ask.includes(shown), true, question.ask);
  assert.equal(question.ask.includes('NOTES-AFTER'), false, 'the next section came along');
  assert.equal(reportOf(staged).includes(shown), true, 'the report leaves the section out');
});

test('a section that says none, is empty or is absent adds nothing to the gate question', () => {
  for (const body of [lf('# Report', 'done', '', '## For the approver', 'none'), lf('# Report', 'done', '', '## For the approver', 'None.'), lf('# Report', 'done', '', '## For the approver'), lf('# Report', 'done')]) {
    const question = next(gated(body));
    assert.equal(question.action, 'gate-question', JSON.stringify(question));
    assert.doesNotMatch(question.ask, /For the approver/, JSON.stringify(body));
  }
});

test('a gate whose deliverable is missing or empty is asked at once', () => {
  for (const [label, damage] of [['missing', (file) => fs.rmSync(file)], ['empty', (file) => fs.writeFileSync(file, '')]]) {
    const staged = gated();
    damage(pathAt(staged, '02', 'execute'));
    staged.returned = null;
    const question = next(staged);
    assert.equal(question.action, 'gate-question', `${label}: ${JSON.stringify(question)}`);
    assert.doesNotMatch(question.ask, /For the approver/, label);
  }
});

test('the range gate of --until is asked at once', () => {
  const staged = stage({ started: false });
  begin(staged, { until: 2 });
  runTurn(staged);
  runTurn(staged);
  const question = next(staged);
  assert.equal(question.action, 'gate-question', JSON.stringify(question));
  assert.equal(question.gate.id, 'until');
  assert.doesNotMatch(question.ask, READER_NOTE);
});

for (const [status, gist] of [['needs-human', HUMAN('stopped')], ['blocked', BLOCKED('complete')]]) {
  test(`a ${status} stop with no readable Decision request is asked at once with the child's gist and the deliverable`, () => {
    const staged = stage();
    const { attempt, file } = child02(staged, { status, gist });
    const question = next(staged);
    assert.equal(question.action, 'decision-question', JSON.stringify(question));
    assert.equal(question.attempt, attempt);
    assert.equal(question.request.includes(gist), true, 'the request lost the child\'s gist');
    assert.equal(question.ask.includes(gist), true);
    assert.equal(question.ask.includes(file), true, question.ask);
    assert.doesNotMatch(question.ask, READER_NOTE);
    assert.equal(question.ask.includes('The run can take one of these answers:'), true, 'the run answers are gone');
    assert.match(reportOf(staged), /next=decision-question/);
    decide(staged, attempt, 'approved: run 02 before 03');
    assert.deepEqual(readFiles(staged), []);
  });
}

test('a stop whose deliverable carries a readable Decision request is asked with that section verbatim', () => {
  const staged = stage();
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('complete'), body: DECISION('complete') });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt);
  for (const line of ['**Question**: which store?', '**Options**: A (fast), B (safe)', '**Impact on remaining steps**: none']) {
    assert.equal(question.ask.includes(line), true, `the ask leaves out ${line}: ${question.ask}`);
  }
  assert.equal(question.request.includes('**Options**'), false, 'the request is the child\'s own gist');
  assert.match(reportOf(staged), /\*\*Options\*\*: A \(fast\), B \(safe\)/);
});

test('an incomplete Decision request is asked at once, and the question still shows it verbatim', () => {
  const staged = stage();
  const { attempt } = child02(staged, { status: 'needs-decision', gist: 'which store?', body: REQUEST_NO_WORK_STATE });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt);
  assert.equal(question.ask.includes('**Options**: A (fast), B (safe)'), true, question.ask);
  assert.doesNotMatch(question.ask, READER_NOTE);
});

test('a failed survey, asked as a stop, is asked at once', () => {
  const staged = stage();
  child01(staged, { reply: replyOf('failed', pathAt(staged, '01', 'survey'), 'the survey tool crashed') });
  deliverable(staged, '01', 'survey', lf('# Survey', 'it failed'));
  staged.returned = null;
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, '01#1');
  assert.equal(question.ask.includes('the survey tool crashed'), true, question.ask);
});

test('a host end with no report is asked at once, whether or not its deliverable exists', () => {
  const kept = stage();
  child01(kept, { reply: HOST_END.stopped });
  deliverable(kept, '01', 'survey', lf('# Survey', 'half done'));
  kept.returned = null;
  const question = next(kept);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.ask.includes('outcome=stopped cause=delegation'), true);

  const bare = stage();
  child01(bare, { reply: HOST_END.stopped });
  const asked = next(bare);
  assert.equal(asked.action, 'decision-question', JSON.stringify(asked));
  assert.doesNotMatch(asked.ask, READER_NOTE);
});

test('a decider that returns needs-human leaves a question about the asker at once', () => {
  const staged = stage({ decider: 'llm' });
  const { attempt } = child02(staged, { status: 'needs-human', gist: HUMAN('stopped') });
  const turn = dispatchOne(staged);
  assert.equal(turn.calls[0].kind, 'decision-turn');
  const file = pathAt(staged, '02a', 'review-dev');
  adjudicate(staged, turn, { status: 'needs-human', reply: lf('Reason: only a person can sign this off', 'Human request: pick the store', `status: needs-human; file: ${file}`) });
  const question = next(staged);
  assert.equal(question.action, 'decision-question', JSON.stringify(question));
  assert.equal(question.attempt, attempt);
  assert.equal(question.ask.includes('could not adjudicate this and asks a person'), true, question.ask);
  assert.deepEqual(readFiles(staged), []);
});

NODE
