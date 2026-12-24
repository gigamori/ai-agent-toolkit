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
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-ops-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));
fs.cpSync(path.join(scriptsDir, '..', 'modes'), path.join(root, 'modes'), { recursive: true });

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const pi = { harness: 'pi', agent: 'general-purpose', expectedResolution: 'host-ref-x', timeout: 1800 };
const ccConfig = path.join(root, 'cc-config');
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

function bound(input, host) {
  const selection = host.harness === 'pi' ? { ...SELECTION.pi, resolutionRef: host.expectedResolution } : { ...SELECTION.cc, model: host.model };
  return {
    ...input,
    host: { harness: host.harness, agent: host.agent, deadline: host.timeout ?? 1800, ...(host.harness === 'pi' ? { environment: ENV_ABSENT } : {}) },
    selections: { pro: selection },
    route: ROUTE,
    agents: input.agents ?? agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro', effort: 'effort' in turn ? turn.effort : 'pro' })),
  };
}

function cli(args, env = {}) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], {
    encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '', CLAUDE_CONFIG_DIR: ccConfig, ...env },
  });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const DOC = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change');
const TURNS = [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'] },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];
const ITEMS = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];

const sessionEnv = (host, n) => (host.harness === 'cc' ? { CLAUDE_CODE_SESSION_ID: `sess-${n}`, PI_SESSION_ID: '' } : { CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: `pi-sess-${n}` });
const sessionOf = (env) => env.CLAUDE_CODE_SESSION_ID || env.PI_SESSION_ID;

function stage({ started = true, host = pi, doc = DOC, items = ITEMS, turns = TURNS, decider } = {}) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const flags = decider === undefined ? [] : [`--decider=${decider}`];
  fs.writeFileSync(path.join(dir, 'request.md'), lf('# Request', ...(flags.length === 0 ? [] : [flags.join(' ')]), 'run the plan'));
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const input = { ...bound({ plan: 'r0', approvalRef: 'ap1', source: { kind: 'document', file: slashed(file), heading_line: 1 }, items, turns }, host), flags };
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const env = sessionEnv(host, counter);
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  if (started) {
    const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
    fs.writeFileSync(path.join(dir, 'approval.md'), 'user message: run r0');
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan'], env);
    assert.equal(approved.status, 0, approved.err);
  }
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), host, env };
}

function handedAction(out) {
  const lines = out.trimEnd().split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at === -1 ? undefined : JSON.parse(lines[at + 1]);
}

function unread(staged, action) {
  let current = action;
  for (let skipped = 0; current !== undefined && current.action === 'read'; skipped += 1) {
    assert.ok(skipped < 4, `reads did not end: ${JSON.stringify(current)}`);
    const done = spawnSync(process.execPath, [path.join(scriptsDir, 'reader.js'), 'skip', '--run', staged.dir, '--id', current.id, '--reason', 'the reader model is unavailable'], { encoding: 'utf8' });
    assert.equal(done.status, 0, `reader skip failed: ${done.stdout}${done.stderr}`);
    const result = cli(['next', '--run', staged.dir], staged.env);
    assert.equal(result.status, 0, `next failed: ${result.err}`);
    current = JSON.parse(result.out.trim().split('\n')[1]);
  }
  return current;
}

function next(staged) {
  if (staged.handed !== undefined) {
    const action = staged.handed;
    staged.handed = undefined;
    return unread(staged, action);
  }
  const result = cli(['next', '--run', staged.dir], staged.env);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return unread(staged, JSON.parse(result.out.trim().split('\n')[1]));
}

function record(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  const result = cli(['record', '--run', staged.dir, '--input', file], staged.env);
  const label = Array.isArray(body) ? body.map((row) => row.kind).join('+') : body.kind;
  assert.equal(result.status, 0, `record ${label} failed: ${result.err}`);
  staged.handed = handedAction(result.out);
  return result;
}

const replyOf = (status, file) => lf('did the work', `status: ${status}; file: ${file}`);
const DONE = lf('# Report', 'done', '', '## Verification', 'ran the suite');

function sendOnly(staged) {
  const action = next(staged);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  const [entry] = action.calls;
  record(staged, { kind: 'sent', attempt: entry.attempt, call_id: staged.host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}` });
  return entry;
}

function finishTurn(staged, entry, { quiet = false } = {}) {
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', slashed(file)) });
  if (staged.host.harness === 'cc') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
  if (quiet) {
    staged.handed = undefined;
    appendRows(staged, [{ record: 'judgement', attempt: entry.attempt, accept: true, by: 'parent', reason: 'meets the item', at: Date.now() }]);
  } else {
    record(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' });
  }
}

function runTurns(staged, count, options) {
  const calls = [];
  for (let index = 0; index < count; index += 1) {
    const entry = sendOnly(staged);
    calls.push({ attempt: entry.attempt, args: entry.args });
    finishTurn(staged, entry, options);
  }
  return calls;
}

function audit(staged, extra = []) {
  return cli(['audit', '--run', staged.dir, ...extra], staged.env);
}

function callsFile(staged, calls) {
  const file = path.join(staged.dir, `calls-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(calls));
  return file;
}

const withCalls = (staged, calls) => ['--calls', callsFile(staged, calls)];

function violations(result) {
  assert.equal(result.status, 1, `expected violations, got ${result.status}: ${result.out}${result.err}`);
  return result.out.split('\n').filter((line) => line.startsWith('VIOLATION '));
}

const tamperClaim = (staged, keys, extra = {}) => state.claim(staged.ledger, {
  kind: 'attempt', keys, data: { at: Date.now(), harness: staged.host.harness, session: sessionOf(staged.env), group: 1, ...extra }, withToken: true,
});

test('a run written by next and record alone passes the audit', () => {
  const staged = stage();
  runTurns(staged, 3);
  const result = audit(staged);
  assert.equal(result.status, 0, result.out + result.err);
  assert.match(result.out, /^OK audit rows=\d+ reservations=3 calls=not given checks=\d+/);
});

test('a reservation the plan did not allow at that point is a violation: a later group first, a turn again, a turn the plan has none of', () => {
  const jumped = stage();
  next(jumped);
  tamperClaim(jumped, ['02#1']);
  const first = violations(audit(jumped));
  assert.equal(first.length, 1, first.join('\n'));
  assert.match(first[0], /reserved 02#1, but the plan allowed no reservation at that point \(next action: wait\)/);

  const again = stage();
  runTurns(again, 1, { quiet: true });
  tamperClaim(again, ['01#2']);
  assert.match(violations(audit(again))[0], /reserved 01#2, but the plan allowed 02#1 at that point/);

  const unplanned = stage();
  tamperClaim(unplanned, ['09#1']);
  assert.match(violations(audit(unplanned))[0], /reserved 09#1, but the plan allowed 01#1 at that point/);
});

test('a reservation in a run that was never started is a violation', () => {
  const staged = stage({ started: false });
  tamperClaim(staged, ['01#1']);
  assert.match(violations(audit(staged))[0], /reserved 01#1 before the plan was started/);
});

function swapped(calls, change) {
  return calls.map((entry) => ({ attempt: entry.attempt, args: change(structuredClone(entry.args), entry.attempt) }));
}

test('a call that differs from the one the plan derives is a violation naming the field, for another step as for a single reference', () => {
  const staged = stage();
  const calls = runTurns(staged, 3);
  const otherStep = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '01#1') args.task = args.task.replace('mode: survey', 'mode: execute');
    return args;
  }))));
  assert.equal(otherStep.length, 1, otherStep.join('\n'));
  assert.match(otherStep[0], /attempt 01#1: args\.task differs at character \d+/);

  const reference = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '02#1') args.expectedResolution = 'host-ref-y';
    return args;
  }))));
  assert.equal(reference.length, 1, reference.join('\n'));
  assert.match(reference[0], /attempt 02#1: args\.expectedResolution is "host-ref-y", the plan derives "host-ref-x"/);

  const extra = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '03#1') args.tools = ['bash'];
    return args;
  }))));
  assert.match(extra[0], /attempt 03#1: args\.tools is not in the call the plan derives/);

  const dropped = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '03#1') delete args.timeout;
    return args;
  }))));
  assert.match(dropped[0], /attempt 03#1: args\.timeout is missing/);
});

for (const [name, hostOf] of [['Pi', () => pi], ['Claude Code', () => CC_HOST]]) {
  test(`a task file changed or removed after its call was issued is a violation naming the file, on ${name}`, () => {
    const host = hostOf();
    const staged = stage({ host });
    runTurns(staged, 2);
    const file = path.join(staged.dir, '01-task.md');
    assert.equal(audit(staged).status, 0);
    const original = fs.readFileSync(file);
    fs.appendFileSync(file, 'changed\n');
    const changed = violations(audit(staged));
    assert.equal(changed.length, 1, changed.join('\n'));
    assert.match(changed[0], /task file 01-task\.md was changed after it was issued: its sha256 is [0-9a-f]{64}, the issued one is [0-9a-f]{64}/);
    fs.writeFileSync(file, original);
    assert.equal(audit(staged).status, 0, 'the issued text restores the audit');
    fs.rmSync(file);
    const removed = violations(audit(staged));
    assert.equal(removed.length, 1, removed.join('\n'));
    assert.match(removed[0], /task file 01-task\.md is missing; it was issued with sha256 [0-9a-f]{64}/);
  });

  test(`a call whose task argument points to another task file than the plan names is a violation, on ${name}`, () => {
    const host = hostOf();
    const staged = stage({ host });
    const calls = runTurns(staged, 1);
    const field = host.harness === 'cc' ? 'prompt' : 'task';
    assert.ok(calls[0].args[field].includes('01-task.md'), 'the task argument points to the task file');
    const pointed = violations(audit(staged, withCalls(staged, swapped(calls, (args) => {
      args[field] = args[field].replace('01-task.md', '02-task.md');
      return args;
    }))));
    assert.equal(pointed.length, 1, pointed.join('\n'));
    assert.match(pointed[0], new RegExp(`attempt 01#1: args\\.${field} differs at character \\d+`));
  });
}

test('a sent attempt the host showed no call for, and a call for an attempt nothing reserved, are violations', () => {
  const staged = stage();
  const calls = runTurns(staged, 2);
  const missing = violations(audit(staged, withCalls(staged, calls.slice(0, 1))));
  assert.equal(missing.length, 1, missing.join('\n'));
  assert.match(missing[0], /attempt 02#1 was sent, but the calls hold none for it/);
  const unknown = violations(audit(staged, withCalls(staged, [...calls, { attempt: '07#1', args: calls[0].args }])));
  assert.equal(unknown.length, 1, unknown.join('\n'));
  assert.match(unknown[0], /a call is listed for attempt 07#1, which no reservation holds/);
});

test('two calls for one attempt, and a call for an attempt recorded as cancelled, are violations', () => {
  const staged = stage();
  const calls = runTurns(staged, 2);
  const twice = violations(audit(staged, withCalls(staged, [...calls, calls[1]])));
  assert.equal(twice.length, 1, twice.join('\n'));
  assert.match(twice[0], /attempt 02#1 has more than one call/);
  const cancelled = stage();
  const action = next(cancelled);
  record(cancelled, { kind: 'cancel', attempt: '01#1', token: action.token });
  const again = sendOnly(cancelled);
  assert.equal(again.attempt, '01#2');
  const found = violations(audit(cancelled, withCalls(cancelled, [{ attempt: '01#1', args: action.calls[0].args }, { attempt: again.attempt, args: again.args }])));
  assert.equal(found.length, 1, found.join('\n'));
  assert.match(found[0], /attempt 01#1 was recorded as never sent, but a call is listed for it/);
});

test('a ledger that does not read, or whose plan was altered, is refused and not reported as a finding', () => {
  const broken = stage();
  fs.appendFileSync(broken.ledger, 'not json\n');
  const result = audit(broken);
  assert.equal(result.status, 1);
  assert.match(result.err, /not valid JSON/);
  assert.equal(result.out.includes('VIOLATION'), false);
  const altered = stage();
  const text = fs.readFileSync(altered.ledger, 'utf8').replace('"survey"', '"plan"');
  fs.writeFileSync(altered.ledger, text);
  const second = audit(altered);
  assert.equal(second.status, 1);
  assert.match(second.err, /no longer matches its own hash/);
});


const HUMAN_GIST = lf('Reason: the order needs a sign-off', 'Human request: approve running 02 before 03', 'Work state: stopped');

function askHuman(staged) {
  const first = runTurns(staged, 1);
  const entry = sendOnly(staged);
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  record(staged, { kind: 'response', attempt: entry.attempt, reply: lf(HUMAN_GIST.trimEnd(), `status: needs-human; file: ${slashed(file)}`) });
  return { first, entry };
}

test('a run that asked a person, was answered and ran the turn again passes the audit, calls included', () => {
  const staged = stage();
  const { first, entry } = askHuman(staged);
  assert.equal(next(staged).action, 'decision-question');
  record(staged, { kind: 'decision', attempt: entry.attempt, answer: 'approved', option: 'listed', changes_plan: false });
  const rerun = sendOnly(staged);
  assert.equal(rerun.attempt, '02a#1');
  const calls = [...first, { attempt: entry.attempt, args: entry.args }, { attempt: rerun.attempt, args: rerun.args }];
  const result = audit(staged, withCalls(staged, calls));
  assert.equal(result.status, 0, result.out + result.err);
  assert.match(result.out, /^OK audit rows=\d+ reservations=3 calls=3 checks=\d+/);
});

test('a run a person halted passes the audit, and a reservation after the halt is a violation', () => {
  const staged = stage();
  askHuman(staged);
  record(staged, { kind: 'halt', evidence: 'user message: stop here' });
  assert.equal(next(staged).action, 'stop');
  const result = audit(staged);
  assert.equal(result.status, 0, result.out + result.err);
  tamperClaim(staged, ['03#1']);
  assert.match(violations(audit(staged))[0], /reserved 03#1, but the plan allowed no reservation at that point \(next action: stop\)/);
});

test('a run whose decision turn asked a person, answered by that person and run again, passes the audit', () => {
  const staged = stage({ decider: 'llm' });
  const { entry } = askHuman(staged);
  const turn = sendOnly(staged);
  assert.equal(turn.attempt, '02a#1');
  const file = deliverablePath(staged.dir, { key: turn.turn, mode: turn.mode });
  fs.writeFileSync(file, DONE);
  record(staged, { kind: 'response', attempt: turn.attempt, reply: lf('Reason: the policy forbids waiving', 'Human request: say whether it may be waived', `status: needs-human; file: ${slashed(file)}`) });
  assert.equal(next(staged).action, 'decision-question');
  record(staged, { kind: 'decision', attempt: entry.attempt, answer: 'waive it', option: 'unlisted', changes_plan: false });
  const rerun = sendOnly(staged);
  assert.equal(rerun.attempt, '02b#1');
  const result = audit(staged);
  assert.equal(result.status, 0, result.out + result.err);
  assert.match(result.out, /^OK audit rows=\d+ reservations=4 /);
});


const CC_HOST = { harness: 'cc', agent: 'orchestrator-turn', model: 'sonnet', timeout: 1800 };

function appendRows(staged, rows) {
  fs.appendFileSync(staged.ledger, rows.map((row) => JSON.stringify(row) + '\n').join(''));
}

function moveToCc(staged, ccEnv) {
  const moved = bound({ turns: TURNS }, CC_HOST);
  const file = path.join(staged.dir, 'rebind-input.json');
  fs.writeFileSync(file, JSON.stringify({ host: moved.host, selections: moved.selections, route: moved.route, agents: moved.agents }));
  const result = cli(['rebind', '--run', staged.dir, '--input', file], ccEnv);
  assert.equal(result.status, 0, result.out + result.err);
  appendRows(staged, [{ record: 'drive', id: 'drive-cc', session: sessionOf(ccEnv), harness: 'cc', from: sessionOf(staged.env), at: Date.now() }]);
  return { ...staged, host: CC_HOST, env: ccEnv };
}

test('a run that moved from Pi to Claude Code passes the audit: each call is derived from the binding of its own time', () => {
  const staged = stage();
  const first = runTurns(staged, 1, { quiet: true });
  const moved = moveToCc(staged, sessionEnv(CC_HOST, 'moved'));
  const second = sendOnly(moved);
  assert.equal(second.args.subagent_type, CC_HOST.agent);
  assert.equal(second.args.model, CC_HOST.model);
  assert.equal(first[0].args.agent, pi.agent);
  assert.ok(first[0].args.expectedResolution);
  finishTurn(moved, second, { quiet: true });
  const calls = [...first, { attempt: second.attempt, args: second.args }];
  const result = audit(moved, withCalls(moved, calls));
  assert.equal(result.status, 0, result.out + result.err);
  assert.match(result.out, /^OK audit rows=\d+ reservations=2 calls=2 checks=\d+/);
  const swappedHost = violations(audit(moved, withCalls(moved, [{ attempt: first[0].attempt, args: second.args }, calls[1]])));
  assert.match(swappedHost[0], /attempt 01#1: /, 'a call of the old host must be derived from the old binding, not from the one the run has now');
});

test('a reservation by the session that lost the run is no violation of the plan, and a call listed for it is', () => {
  const staged = stage();
  const first = runTurns(staged, 1, { quiet: true });
  const other = sessionEnv(pi, 'other');
  appendRows(staged, [{ record: 'drive', id: 'drive-b', session: sessionOf(other), harness: 'pi', from: sessionOf(staged.env), at: Date.now() }]);
  tamperClaim(staged, ['02#1']);
  const quiet = audit(staged);
  assert.equal(quiet.status, 0, quiet.out + quiet.err);
  assert.match(quiet.out, /^OK audit rows=\d+ reservations=1 /);
  const listed = violations(audit(staged, withCalls(staged, [...first, { attempt: '02#1', args: first[0].args }])));
  assert.match(listed[0], /a call is listed for attempt 02#1, which no reservation holds/);
});

NODE
