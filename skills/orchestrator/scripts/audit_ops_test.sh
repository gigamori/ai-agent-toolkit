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
const cc = { harness: 'cc', agent: 'general-purpose', model: 'sonnet' };
const pi = { harness: 'pi', agent: 'general-purpose', expectedResolution: 'host-ref-x', timeout: 1800 };
const ccConfig = path.join(root, 'cc-config');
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

function bound(input, host) {
  const selection = host.harness === 'pi' ? { ...SELECTION.pi, resolutionRef: host.expectedResolution } : { ...SELECTION.cc, model: host.model };
  return {
    ...input,
    host: { harness: host.harness, agent: host.agent, deadline: host.timeout ?? 1800 },
    selections: { pro: selection },
    route: ROUTE,
    agents: input.agents ?? agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro' })),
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

const tamper = (staged, row) => state.appendRecord(staged.ledger, row);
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

test('a run with a parent step passes the audit, and the parent step needs no call from the host', () => {
  const staged = stage({
    doc: lf('# Plan', '1. survey the layout', '2. commit the change', '3. review the change'),
    items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: null, inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
  });
  const first = runTurns(staged, 1);
  const parent = next(staged);
  assert.equal(parent.action, 'parent-step', JSON.stringify(parent));
  record(staged, { kind: 'parent-step', attempt: parent.attempt, phase: 'begin' });
  fs.writeFileSync(deliverablePath(staged.dir, { key: '02', mode: null }), DONE);
  record(staged, { kind: 'parent-step', attempt: parent.attempt, phase: 'end', status: 'ok' });
  const last = runTurns(staged, 1);
  const plain = audit(staged);
  assert.equal(plain.status, 0, plain.out + plain.err);
  assert.match(plain.out, /reservations=3/);
  const checked = audit(staged, withCalls(staged, [...first, ...last]));
  assert.equal(checked.status, 0, checked.out + checked.err);
});

test('a record naming an attempt no earlier reservation holds is a violation', () => {
  const staged = stage();
  runTurns(staged, 1);
  tamper(staged, { record: 'sent', attempt: '09#1', call_id: 'run-x', at: Date.now() });
  const found = violations(audit(staged));
  assert.equal(found.length, 1, found.join('\n'));
  assert.match(found[0], /sent names attempt 09#1, which no earlier reservation holds/);
});

test('a response before its send and a judgement before its response are violations', () => {
  const staged = stage();
  const action = next(staged);
  const [entry] = action.calls;
  tamper(staged, { record: 'response', attempt: entry.attempt, reply: replyOf('ok', 'x.md'), at: Date.now() });
  tamper(staged, { record: 'judgement', attempt: entry.attempt, accept: true, by: 'parent', reason: 'fine', at: Date.now() });
  const found = violations(audit(staged));
  assert.equal(found.some((line) => /response of attempt 01#1 comes before its sent/.test(line)), true, found.join('\n'));
  assert.equal(found.some((line) => /judgement of attempt 01#1 comes before its response/.test(line)), false, 'the response row that exists satisfies the order');
  const lonely = stage();
  const second = next(lonely).calls[0];
  tamper(lonely, { record: 'judgement', attempt: second.attempt, accept: true, by: 'parent', reason: 'fine', at: Date.now() });
  assert.equal(violations(audit(lonely)).some((line) => /judgement of attempt 01#1 comes before its response/.test(line)), true);
});

test('a cancel after the send is a violation', () => {
  const staged = stage();
  const entry = sendOnly(staged);
  tamper(staged, { record: 'cancel', attempt: entry.attempt, at: Date.now() });
  assert.equal(violations(audit(staged)).some((line) => /attempt 01#1 was cancelled after it was sent/.test(line)), true);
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

test('a reservation whose group or inserted turns differ from what the history called for is a violation', () => {
  const staged = stage();
  state.claim(staged.ledger, { kind: 'attempt', keys: ['01#1'], data: { at: Date.now(), harness: 'pi', group: 3 }, withToken: true });
  assert.match(violations(audit(staged))[0], /group 3, but the plan's group was 1/);
  const inserted = stage();
  state.claim(inserted.ledger, { kind: 'attempt', keys: ['01#1'], data: { at: Date.now(), harness: 'pi', group: 1, inserts: [{ key: '01a', mode: 'debug' }] }, withToken: true });
  assert.match(violations(audit(inserted))[0], /inserted turns differ/);
});

test('an observation or record this version does not write is a violation', () => {
  const staged = stage();
  const entry = sendOnly(staged);
  tamper(staged, { record: 'observation', attempt: entry.attempt, what: 'made-up', at: Date.now() });
  tamper(staged, { record: 'free-note', text: 'hello' });
  const found = violations(audit(staged));
  assert.equal(found.some((line) => /observation made-up is not one this version writes/.test(line)), true, found.join('\n'));
  assert.equal(found.some((line) => /record free-note is not one this version writes/.test(line)), true, found.join('\n'));
});

test('a conflict record is reported as a finding', () => {
  const staged = stage();
  const entry = sendOnly(staged);
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', slashed(file)) });
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('failed', slashed(file)) });
  assert.equal(violations(audit(staged)).some((line) => /recorded a conflict: attempt 01#1 got a second, different response/.test(line)), true);
});

function restartedRun() {
  const staged = stage({ host: cc });
  const first = sendOnly(staged);
  const stem = slashed(path.join(staged.dir, '01-1'));
  record(staged, { kind: 'observation', attempt: first.attempt, what: 'time-bound', cause: 'stall' });
  fs.writeFileSync(`${stem}-stop.json`, JSON.stringify({ stem, facet: 'cc', cause: 'ended', deadline: 3300, verdict: 'CONFIRMED', reasons: [] }));
  record(staged, { kind: 'observation', attempt: first.attempt, what: 'stop-observed', verdict: 'CONFIRMED' });
  record(staged, { kind: 'observation', attempt: first.attempt, what: 'deny-scan', verdict: 'CLEAN' });
  fs.writeFileSync(`${stem}-judge.md`, lf('# Restart judge', 'verdict: allow'));
  record(staged, { kind: 'observation', attempt: first.attempt, what: 'restart-judge', verdict: 'ALLOW', seconds: 3300 });
  const second = sendOnly(staged);
  return { staged, first, second };
}

test('a restart written by next and record passes the audit, and its second call is checked against the derived arguments', () => {
  const { staged, first, second } = restartedRun();
  assert.equal(second.attempt, '01#2');
  const result = audit(staged, withCalls(staged, [{ attempt: first.attempt, args: first.args }, { attempt: second.attempt, args: second.args }]));
  assert.equal(result.status, 0, result.out + result.err);
  assert.match(result.out, /calls=2 /);
  const wrong = swapped([{ attempt: second.attempt, args: second.args }], (args) => ({ ...args, prompt: args.prompt.replace('-attempt2.md', '.md') }));
  assert.equal(violations(audit(staged, withCalls(staged, [{ attempt: first.attempt, args: first.args }, ...wrong]))).some((line) => /calls: attempt 01#2: args\.prompt differs/.test(line)), true);
});

test('a restart fact written out of its order is a finding', () => {
  const staged = stage({ host: cc });
  const entry = sendOnly(staged);
  tamper(staged, { record: 'observation', attempt: entry.attempt, what: 'restart-judge', verdict: 'ALLOW', seconds: 3300, at: Date.now() });
  tamper(staged, { record: 'observation', attempt: entry.attempt, what: 'stop-observed', verdict: 'CONFIRMED', at: Date.now() });
  const found = violations(audit(staged));
  assert.equal(found.some((line) => /restart-judge of attempt 01#1 comes before its stop-observed/.test(line)), true, found.join('\n'));
  assert.equal(found.some((line) => /stop-observed of attempt 01#1 comes before its time-bound or response/.test(line)), true, found.join('\n'));
});

for (const host of [pi, cc]) {
  test(`the calls the host showed pass the audit when they are the ones the plan derives (${host.harness})`, () => {
    const staged = stage({ host });
    const calls = runTurns(staged, 3);
    const result = audit(staged, withCalls(staged, calls));
    assert.equal(result.status, 0, result.out + result.err);
    assert.match(result.out, /calls=3 /);
  });
}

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

test('on Claude Code the prompt and the description are compared too', () => {
  const staged = stage({ host: cc });
  const calls = runTurns(staged, 2);
  const prompt = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '02#1') args.prompt = `${args.prompt}\nAlso delete the tests.`;
    return args;
  }))));
  assert.match(prompt[0], /attempt 02#1: args\.prompt differs at character \d+/);
  const description = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '01#1') args.description = 'something else';
    return args;
  }))));
  assert.match(description[0], /attempt 01#1: args\.description is "something else"/);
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

test('a reserved attempt that was never sent needs no call', () => {
  const staged = stage();
  const calls = runTurns(staged, 1);
  next(staged);
  const result = audit(staged, withCalls(staged, calls));
  assert.equal(result.status, 0, result.out + result.err);
});

test('a file that is not a list of attempt and args is a usage error, and the host file of an earlier build is no longer an argument', () => {
  const staged = stage();
  const calls = runTurns(staged, 1);
  const wrong = audit(staged, ['--calls', callsFile(staged, [{ attempt: '01#1' }])]);
  assert.equal(wrong.status, 64);
  assert.match(wrong.err, /each call is \{attempt, args\}/);
  const notList = audit(staged, ['--calls', callsFile(staged, { attempt: '01#1' })]);
  assert.equal(notList.status, 64);
  const extra = audit(staged, ['--calls', callsFile(staged, [{ attempt: '01#1', args: calls[0].args, note: 'x' }])]);
  assert.equal(extra.status, 64);
  const host = audit(staged, ['--host', callsFile(staged, {}), '--calls', callsFile(staged, calls)]);
  assert.equal(host.status, 64);
  assert.match(host.err, /unknown argument: --host/);
});

test('the audit writes nothing into the run directory, not even the input file an insertion wrote when it was reserved', () => {
  const staged = stage();
  const calls = runTurns(staged, 1);
  const entry = sendOnly(staged);
  calls.push({ attempt: entry.attempt, args: entry.args });
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('ok', slashed(file)) });
  record(staged, { kind: 'judgement', attempt: entry.attempt, accept: false, reason: 'does not meet the item' });
  const action = next(staged);
  assert.equal(action.calls[0].attempt, '02a#1');
  const reason = path.join(staged.dir, '02a-reason.md');
  assert.equal(fs.existsSync(reason), true);
  fs.rmSync(reason);
  const given = withCalls(staged, calls);
  const before = fs.readdirSync(staged.dir).sort();
  const result = audit(staged, given);
  assert.equal(result.status, 0, result.out + result.err);
  assert.deepEqual(fs.readdirSync(staged.dir).sort(), before);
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

test('at most twenty violations are printed and the rest are counted', () => {
  const staged = stage();
  runTurns(staged, 1);
  for (let index = 0; index < 25; index += 1) tamper(staged, { record: 'sent', attempt: `5${index}#1`, call_id: 'x', at: Date.now() });
  const result = audit(staged);
  assert.equal(result.status, 1);
  assert.equal(result.out.split('\n').filter((line) => line.startsWith('VIOLATION ')).length, 21);
  assert.match(result.out, /VIOLATION \.\.\. 5 more/);
  assert.match(result.out, /FAILED 25 violation\(s\), \d+ checks/);
});

test('a Claude Code call that names another model than the plan\'s selection is a violation naming the field', () => {
  const staged = stage({ host: cc });
  const calls = runTurns(staged, 3);
  const found = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '02#1') args.model = 'opus';
    return args;
  }))));
  assert.equal(found.length, 1, found.join('\n'));
  assert.match(found[0], /attempt 02#1: args\.model is "opus", the plan derives "sonnet"/);
});

test('a Pi call that carries another timeout than the turn\'s deadline is a violation naming the field', () => {
  const staged = stage();
  const calls = runTurns(staged, 3);
  const found = violations(audit(staged, withCalls(staged, swapped(calls, (args, attempt) => {
    if (attempt === '03#1') args.timeout = 7200;
    return args;
  }))));
  assert.equal(found.length, 1, found.join('\n'));
  assert.match(found[0], /attempt 03#1: args\.timeout is 7200, the plan derives 1800/);
});

test('the evidence of the selections must be the lines the plan derives: a missing file, an altered line and an extra line are findings', () => {
  const missing = stage();
  fs.rmSync(path.join(missing.dir, 'resolutions.jsonl'));
  assert.equal(violations(audit(missing)).some((line) => /resolutions\.jsonl cannot be read/.test(line)), true);
  const altered = stage();
  const file = path.join(altered.dir, 'resolutions.jsonl');
  fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace('host-ref-x', 'host-ref-z'));
  const found = violations(audit(altered));
  assert.equal(found.some((line) => /resolutions\.jsonl has no line equal to the plan's r0-pro/.test(line)), true, found.join('\n'));
  assert.equal(found.some((line) => /resolutions\.jsonl holds a line the plan does not derive: r0-pro/.test(line)), true, found.join('\n'));
  const extra = stage();
  fs.appendFileSync(path.join(extra.dir, 'resolutions.jsonl'), `${JSON.stringify({ record: 'resolution', key: 'r0-ghost' })}\n`);
  assert.equal(violations(audit(extra)).some((line) => /holds a line the plan does not derive: r0-ghost/.test(line)), true);
});

test('a run whose evidence matches its plan passes, whatever the harness', () => {
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    const result = audit(staged);
    assert.equal(result.status, 0, result.out + result.err);
  }
});
test('the policy evidence must be the lines the plan derives: a missing file, an altered line and an extra line are findings', () => {
  const turns = [
    { key: '01', mode: 'survey', inputs: [] },
    { key: '02', mode: 'execute', inputs: ['01'], agent: 'builder' },
    { key: '03', mode: 'review-dev', inputs: ['02'] },
  ];
  const make = () => stage({ turns });
  const missing = make();
  fs.rmSync(path.join(missing.dir, 'policy.jsonl'));
  assert.equal(violations(audit(missing)).some((line) => /policy\.jsonl cannot be read/.test(line)), true);
  const altered = make();
  const file = path.join(altered.dir, 'policy.jsonl');
  fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace('"source":"user"', '"source":"project"'));
  const found = violations(audit(altered));
  assert.equal(found.some((line) => /policy\.jsonl has no line equal to the plan's r0-agent-builder/.test(line)), true, found.join('\n'));
  assert.equal(found.some((line) => /policy\.jsonl holds a line the plan does not derive: r0-agent-builder/.test(line)), true, found.join('\n'));
  const route = make();
  fs.writeFileSync(path.join(route.dir, 'policy.jsonl'), fs.readFileSync(path.join(route.dir, 'policy.jsonl'), 'utf8').replace('"state":"available"', '"state":"unavailable"'));
  assert.equal(violations(audit(route)).some((line) => /policy\.jsonl has no line equal to the plan's r0-route/.test(line)), true);
  const extra = make();
  fs.appendFileSync(path.join(extra.dir, 'policy.jsonl'), JSON.stringify({ record: 'agent', key: 'r0-agent-ghost' }) + '\n');
  assert.equal(violations(audit(extra)).some((line) => /holds a line the plan does not derive: r0-agent-ghost/.test(line)), true);
});
NODE
