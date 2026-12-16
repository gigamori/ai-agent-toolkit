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
    encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', CLAUDE_CONFIG_DIR: ccConfig, ...env },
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

function stage({ started = true, host = pi, doc = DOC, items = ITEMS, turns = TURNS } = {}) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const input = bound({ plan: 'r0', approvalRef: 'ap1', source: { kind: 'document', file: slashed(file), heading_line: 1 }, items, turns }, host);
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  if (started) {
    const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan', '--evidence', 'user message: run r0']);
    assert.equal(approved.status, 0, approved.err);
  }
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), host, env: { CLAUDE_CODE_SESSION_ID: `sess-${counter}` } };
}

function next(staged) {
  const result = cli(['next', '--run', staged.dir], staged.env);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return JSON.parse(result.out.trim().split('\n')[1]);
}

function record(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  const result = cli(['record', '--run', staged.dir, '--input', file], staged.env);
  assert.equal(result.status, 0, `record ${body.kind} failed: ${result.err}`);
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

function finishTurn(staged, entry) {
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', slashed(file)) });
  if (staged.host.harness === 'cc') record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' });
  record(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' });
}

function runTurns(staged, count) {
  const calls = [];
  for (let index = 0; index < count; index += 1) {
    const entry = sendOnly(staged);
    calls.push({ attempt: entry.attempt, args: entry.args });
    finishTurn(staged, entry);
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
  kind: 'attempt', keys, data: { at: Date.now(), harness: 'pi', group: 1, ...extra }, withToken: true,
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
  runTurns(again, 1);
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
    if (attempt === '01#1') args.task = args.task.replace('survey the layout', 'implement the fix elsewhere');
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

NODE
