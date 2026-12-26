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
const binding = require(path.join(scriptsDir, 'binding.js'));
const { loadRun, decide } = require(path.join(scriptsDir, 'exec_state.js'));
const rebindOps = require(path.join(scriptsDir, 'rebind_ops.js'));
const auditOps = require(path.join(scriptsDir, 'audit_ops.js'));

const root = fs.mkdtempSync(path.join(os.tmpdir(), 'rebind-ops-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const ROUTE = { state: 'available', constraints: null, grounds: 'the native route is listed' };
const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const ENV_PRO = { ...ENV_ABSENT, pro: { state: 'configured', candidates: [{ provider: 'p', model: 'm', thinking: 'high' }] } };
const PI_PRO = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'ref-1', grounds: 'profile pro' };
const CC_PRO = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'sonnet', thinking: { state: 'undisclosed' }, grounds: 'profile pro' };
const ccAgent = (name) => ({ name, scope: null, state: 'found', tools: null, disallowedTools: ['Agent'], grounds: `the listing shows ${name}` });
const piAgent = (name, scope = null) => ({ name, scope, state: 'found', effective_scope: scope, project_trusted: scope === null ? null : true, source: 'user', file: `agents/${name}.md`, tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: `resolve returned ${name}` });

const piHost = (environment = ENV_ABSENT) => ({ harness: 'pi', agent: 'general-purpose', deadline: 1800, environment });
const ccHost = { harness: 'cc', agent: 'orchestrator-turn', deadline: 1800 };

const turn = (key, extra = {}) => ({ key, mode: 'survey', role: null, part: null, inputs: [], effort: 'pro', agent: null, agentScope: null, project: null, selection: 'pro', deadline: 1800, ...extra });
const TURNS = [turn('01'), turn('02', { mode: 'execute', inputs: ['01'] }), turn('03', { mode: 'review-dev', inputs: ['02'] })];

function planOf({ harness = 'pi', turns = TURNS, selections, environment = ENV_ABSENT, agents } = {}) {
  const input = harness === 'pi'
    ? { host: piHost(environment), selections: selections ?? { pro: PI_PRO }, route: ROUTE, agents: agents ?? [] }
    : { host: ccHost, selections: selections ?? { pro: CC_PRO }, route: ROUTE, agents: agents ?? [ccAgent('orchestrator-turn')] };
  const bound = binding.normalizeBinding(input, turns);
  return {
    ws: null, host: bound.host, selections: bound.selections, route: bound.route, agents: bound.agents, auto: 0, decider: 'human', continues: null, start: 'presented', flags: [],
    groups: turns.map((entry) => [entry.key]), projects: [], source: { kind: 'document', file: 'todolist.md', sha256: 'a'.repeat(64), heading_line: 1 }, common: null,
    items: turns.map((entry, index) => ({ item: index + 1, text: `step ${index + 1}`, mode: entry.mode, turns: [entry.key], split: null, origins: null, bases: null, carries: null, when: null })),
    turns, gates: [],
  };
}

const jsonl = (rows) => rows.map((row) => `${JSON.stringify(row)}\n`).join('');
const claimRow = (kind, keys, data, id = `c${++counter}`) => ({ record: 'claim', kind, keys, id, data });
const reserve = (key, { harness = 'pi', session = 'P1', at = Date.now() } = {}) => claimRow('attempt', [key], { at, harness, group: 1, session });
const finishRows = (key, harness = 'pi') => [
  { record: 'sent', attempt: key, call_id: `call-${key}` },
  { record: 'response', attempt: key, reply: `did the work\nstatus: ok; file: ${key}.md` },
  ...(harness === 'cc' ? [{ record: 'observation', attempt: key, what: 'deny-scan', verdict: 'CLEAN' }] : []),
  { record: 'judgement', attempt: key, accept: true, by: 'parent', reason: 'meets the step' },
];

function makeRun({ plan = planOf(), session = 'P1', rows = [], started = true, dir = path.join(root, `run${++counter}`) } = {}) {
  fs.mkdirSync(dir, { recursive: true });
  const planRow = { record: 'plan', id: 'r0', hash: state.planHash(plan), plan, shown: { same: [] } };
  const start = started ? [claimRow('start', ['r0'], { approval: 'user-plan', evidence: 'run it', hash: planRow.hash, at: 1000, session, until: null, released: [], flags: [] }, 'start-r0')] : [];
  fs.writeFileSync(path.join(dir, 'ledger.jsonl'), jsonl([planRow, ...start, ...rows]));
  return dir;
}

const append = (dir, rows) => fs.appendFileSync(path.join(dir, 'ledger.jsonl'), jsonl(rows));

function withEnv(env, body) {
  const names = ['CLAUDE_CODE_SESSION_ID', 'PI_SESSION_ID'];
  const saved = names.map((name) => process.env[name]);
  process.env.CLAUDE_CODE_SESSION_ID = env.cc ?? '';
  process.env.PI_SESSION_ID = env.pi ?? '';
  try { return body(); } finally {
    names.forEach((name, index) => { if (saved[index] === undefined) delete process.env[name]; else process.env[name] = saved[index]; });
  }
}

function inputFile(dir, input) {
  const file = path.join(dir, 'rebind-input.json');
  fs.writeFileSync(file, JSON.stringify(input));
  return file;
}

const toCc = (extra = {}) => ({ host: ccHost, selections: { pro: CC_PRO }, route: ROUTE, agents: [ccAgent('orchestrator-turn')], ...extra });
const toPi = (extra = {}) => ({ host: piHost(), selections: { pro: PI_PRO }, route: ROUTE, agents: [], ...extra });

function rebind(dir, input, hooks) {
  let out = '';
  const write = process.stdout.write;
  process.stdout.write = (chunk) => { out += chunk; return true; };
  try {
    rebindOps.opRebind(['--run', dir, '--input', inputFile(dir, input)], hooks);
  } finally {
    process.stdout.write = write;
  }
  return out;
}

const refusal = (pattern) => (error) => error instanceof state.Refusal && pattern.test(error.message);
const usage = (pattern) => (error) => error.constructor.name === 'UsageError' && pattern.test(error.message);

test('a Pi run moves to Claude Code: the binding row is recorded and the old to new model is printed per turn', () => {
  const dir = makeRun({ rows: [reserve('01#1'), ...finishRows('01#1')] });
  const out = withEnv({ cc: 'C1' }, () => rebind(dir, toCc()));
  const st = loadRun(dir);
  assert.equal(st.replayed.binding.host.harness, 'cc');
  assert.equal(st.replayed.binding.session, 'C1');
  assert.equal(st.replayed.binding.from, 'pi');
  assert.equal(st.replayed.driver, 'P1', 'a rebind does not take the run over: resume does');
  assert.match(out, /^OK rebind from=pi to=cc/m);
  assert.match(out, /turn 02: .*pi-claude-agent-sdk\/sonnet.*sonnet/);
  assert.match(out, /turn 03: /);
  assert.doesNotMatch(out, /turn 01: /, 'a turn that is complete is not rebound');
  assert.equal(binding.callFields({ ...st.plan, ...state.bindingOf(st) }, TURNS[1], 'd').harness, 'cc');
});

test('the rebound selections keep the names of the plan and replace what the new host answered', () => {
  const dir = makeRun({ plan: planOf({ selections: { pro: PI_PRO, spare: { ...PI_PRO, effort: 'basic' } }, turns: TURNS.map((entry) => ({ ...entry })) }) });
  withEnv({ cc: 'C1' }, () => rebind(dir, toCc()));
  const chosen = loadRun(dir).replayed.binding.selections;
  assert.equal(chosen.pro.model, 'sonnet');
  assert.equal(chosen.spare.model, 'pi-claude-agent-sdk/sonnet', 'a selection no remaining turn uses is carried as it was');
});

test('a plan that was never started can be rebound before its approval', () => {
  const dir = makeRun({ started: false });
  withEnv({ cc: 'C1' }, () => rebind(dir, toCc()));
  assert.equal(loadRun(dir).replayed.binding.host.harness, 'cc');
});

test('a run with a sent attempt that has no reply is not rebound', () => {
  const dir = makeRun({ rows: [reserve('01#1'), { record: 'sent', attempt: '01#1', call_id: 'run-1' }] });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc()), refusal(/01#1.*run-1|run-1.*01#1/)));
  assert.equal(loadRun(dir).replayed.binding, null);
});

test('an active reservation, an expired one and an abandoned attempt each stop the rebind', () => {
  for (const rows of [
    [reserve('01#1')],
    [reserve('01#1', { at: 1 })],
    [reserve('01#1'), { record: 'abandon', attempt: '01#1' }],
  ]) {
    const dir = makeRun({ rows });
    withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc()), refusal(/01#1/)));
  }
});

test('a request the new host did not match exactly names the turn, the request and the answer', () => {
  const dir = makeRun();
  const input = toCc({ selections: { pro: { ...CC_PRO, match: 'family', grounds: 'only a nearby model' } } });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, input), refusal(/turn 01.*pro.*family.*only a nearby model/s)));
});

test('a request that is not the one the plan made is refused: a model named outright against an effort, and another sentence', () => {
  const named = { ...PI_PRO, source: 'runtime', effort: undefined, request: 'the opus model', model: 'pi-claude-agent-sdk/opus' };
  const dir = makeRun({ plan: planOf({ selections: { pro: named } }) });
  const effort = toCc();
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, effort), refusal(/turn 01.*the opus model.*effort pro/s)));
  const other = toCc({ selections: { pro: { ...CC_PRO, source: 'runtime', effort: undefined, request: 'the sonnet model', model: 'sonnet' } } });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, other), refusal(/the opus model.*the sonnet model/s)));
  const same = toCc({ selections: { pro: { ...CC_PRO, source: 'runtime', effort: undefined, request: 'the opus model', model: 'opus' } } });
  withEnv({ cc: 'C1' }, () => rebind(dir, same));
  assert.equal(loadRun(dir).replayed.binding.selections.pro.model, 'opus', 'the model that resolves may differ from the old host');
});

test('a selection bound to the Pi environment setting is rebound to the profile of the same effort, never to another effort', () => {
  const bound = { ...PI_PRO, source: 'environment', request: '{effort}', grounds: 'the environment configures pro' };
  const plan = planOf({ environment: ENV_PRO, selections: { pro: bound } });
  const dir = makeRun({ plan });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc({ selections: { pro: { ...CC_PRO, effort: 'ultra' } } })), usage(/effort ultra|effort/)));
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc({ selections: { pro: { ...CC_PRO, source: 'environment' } } })), refusal(/environment/)));
  withEnv({ cc: 'C1' }, () => rebind(dir, toCc()));
  assert.equal(loadRun(dir).replayed.binding.selections.pro.source, 'skill');
});

test('an agent the plan names must be found on the new host and must withhold Agent there', () => {
  const plan = planOf({ turns: [turn('01', { agent: 'reviewer' }), turn('02', { mode: 'execute', inputs: ['01'] })], agents: [piAgent('reviewer')] });
  const dir = makeRun({ plan });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc()), usage(/reviewer/)));
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc({ agents: [ccAgent('orchestrator-turn'), { ...ccAgent('reviewer'), disallowedTools: null }] })), refusal(/reviewer.*Agent/)));
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc({ agents: [ccAgent('orchestrator-turn'), { ...ccAgent('reviewer'), state: 'not-found' }] })), refusal(/reviewer.*not found/)));
  withEnv({ cc: 'C1' }, () => rebind(dir, toCc({ agents: [ccAgent('orchestrator-turn'), ccAgent('reviewer')] })));
  assert.deepEqual(loadRun(dir).replayed.binding.agents.map((entry) => entry.name), ['orchestrator-turn', 'reviewer']);
});

test('an agent that resolved in another scope than the plan asked, or declares another model than the turn runs, is refused: a rebind has no approval to show it to', () => {
  const asked = { ...ccAgent('reviewer'), scope: 'project' };
  const plan = planOf({ harness: 'cc', turns: [turn('01', { agent: 'reviewer', agentScope: 'project' }), turn('02', { mode: 'execute', inputs: ['01'] })], agents: [ccAgent('orchestrator-turn'), asked] });
  const dir = makeRun({ plan });
  const input = (record) => toPi({ agents: [record] });
  const wrongScope = { ...piAgent('reviewer', 'project'), effective_scope: 'user' };
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebind(dir, input(wrongScope)), refusal(/reviewer.*scope user.*scope project/s)));
  const wrongModel = { ...piAgent('reviewer', 'project'), model: ['opus'] };
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebind(dir, input(wrongModel)), refusal(/reviewer.*declares model opus.*turn 01/s)));
  withEnv({ pi: 'P2' }, () => rebind(dir, input(piAgent('reviewer', 'project'))));
  assert.equal(loadRun(dir).replayed.binding.host.harness, 'pi');
});

test('the host of the input must be the host this session runs on, and not the host the run is on', () => {
  const dir = makeRun();
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebind(dir, toCc()), refusal(/Claude Code.*Pi|Pi.*Claude Code/s)));
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebind(dir, toPi()), refusal(/already|same host|bound to Pi/)));
});

test('a rebind is refused for a run that has ended, stopped or re-plans', () => {
  const dir = makeRun({ rows: [{ record: 'halt', evidence: 'the user stopped it' }] });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc()), refusal(/stopped|ended|continue/)));
});

test('a launch the host refused and that waits to be sent again is never moved to another host', () => {
  const rows = [reserve('01#1'), { record: 'sent', attempt: '01#1', call_id: 'run-1' }, { record: 'observation', attempt: '01#1', what: 'launch-refused', reason: 'rejected', detail: 'the host rejected the call' }];
  const dir = makeRun({ rows });
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc()), refusal(/refused.*01#1|01#1.*refused/s)));
});

test('a rebind to Pi waits while a Claude Code attempt still needs its deny scan, stop observation or restart judge', () => {
  const plan = planOf({ harness: 'cc' });
  const scan = [reserve('01#1', { harness: 'cc' }), { record: 'sent', attempt: '01#1', call_id: 'd' }, { record: 'response', attempt: '01#1', reply: 'did\nstatus: ok; file: 01.md' }];
  const dir = makeRun({ plan, rows: scan });
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebind(dir, toPi()), refusal(/01#1.*deny-scan|deny-scan.*01#1/s)));
  const stopped = [reserve('01#1', { harness: 'cc' }), { record: 'sent', attempt: '01#1', call_id: 'd' }, { record: 'observation', attempt: '01#1', what: 'time-bound', cause: 'stall' }, { record: 'observation', attempt: '01#1', what: 'stop-observed', verdict: 'CONFIRMED' }, { record: 'observation', attempt: '01#1', what: 'deny-scan', verdict: 'CLEAN' }];
  const second = makeRun({ plan, rows: stopped });
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebind(second, toPi()), refusal(/01#1.*restart-judge|restart-judge.*01#1/s)));
  const clean = makeRun({ plan, rows: [reserve('01#1', { harness: 'cc' }), ...finishRows('01#1', 'cc')] });
  withEnv({ pi: 'P2' }, () => rebind(clean, toPi()));
  assert.equal(loadRun(clean).replayed.binding.host.harness, 'pi');
});

test('a reservation that lands between the check and the row makes the rebind lost, and the run is not rebound', () => {
  const dir = makeRun();
  const hooks = { beforeAppend: () => append(dir, [reserve('01#1')]) };
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebind(dir, toCc(), hooks), refusal(/01#1|unfinished|reserv/)));
  assert.equal(loadRun(dir).replayed.binding, null);
  assert.equal(loadRun(dir).replayed.valid.size > 1, true, 'the reservation stays valid: the rebind lost');
});

test('after a rebind the old host cannot reserve and the new host can', () => {
  const dir = makeRun();
  withEnv({ cc: 'C1' }, () => rebind(dir, toCc()));
  const st = loadRun(dir);
  const lateOld = state.claim(st.ledgerFile, { kind: 'attempt', keys: ['01#1'], data: { at: Date.now(), harness: 'pi', group: 1, session: 'P1' } });
  assert.equal(lateOld.won, false);
  assert.equal(lateOld.reason, 'harness');
});

test('rebindAction is null on the host the run is bound to, or when the session is unknown', () => {
  const dir = makeRun();
  const st = loadRun(dir);
  withEnv({ pi: 'P2' }, () => assert.equal(rebindOps.rebindAction(st, decide(st)), null));
  withEnv({}, () => assert.equal(rebindOps.rebindAction(st, decide(st)), null));
});

test('rebindAction lists, per selection the unfinished turns use, the request, the thinking and the agents', () => {
  const plan = planOf({ turns: [turn('01'), turn('02', { mode: 'execute', inputs: ['01'], agent: 'reviewer' }), turn('03', { mode: 'review-dev', inputs: ['02'] })], agents: [piAgent('reviewer')] });
  const dir = makeRun({ plan, rows: [reserve('01#1'), ...finishRows('01#1')] });
  const st = loadRun(dir);
  const action = withEnv({ cc: 'C1' }, () => rebindOps.rebindAction(st, decide(st)));
  assert.equal(action.action, 'rebind');
  assert.equal(action.from, 'pi');
  assert.equal(action.to, 'cc');
  assert.equal(action.input.endsWith('/rebind-input.json'), true);
  assert.deepEqual(action.selections.map((entry) => [entry.selection, entry.effort, entry.turns]), [['pro', 'pro', ['02', '03']]]);
  assert.equal(action.selections[0].thinking, 'high');
  const names = action.agents.map((entry) => entry.name).sort();
  assert.deepEqual(names, ['orchestrator-turn', 'reviewer'], 'the default agent of the new host, which the inserted turns use, is listed beside the turn agents');
  assert.deepEqual(action.agents.find((entry) => entry.name === 'reviewer').turns, ['02']);
});

test('rebindAction throws for a refused launch waiting to be sent again and for Claude Code work still to process on the way to Pi', () => {
  const rows = [reserve('01#1'), { record: 'sent', attempt: '01#1', call_id: 'run-1' }, { record: 'observation', attempt: '01#1', what: 'launch-refused', reason: 'rejected', detail: 'x' }];
  const st = loadRun(makeRun({ rows }));
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebindOps.rebindAction(st, decide(st)), refusal(/refused/)));
  const cc = loadRun(makeRun({ plan: planOf({ harness: 'cc' }), rows: [reserve('01#1', { harness: 'cc' }), { record: 'sent', attempt: '01#1', call_id: 'd' }, { record: 'response', attempt: '01#1', reply: 'did\nstatus: ok; file: 01.md' }] }));
  withEnv({ pi: 'P2' }, () => assert.throws(() => rebindOps.rebindAction(cc, decide(cc)), refusal(/deny-scan/)));
});

test('drive takes a run over for this session when nothing is unfinished, and the old driver cannot reserve afterwards', () => {
  const dir = makeRun({ rows: [reserve('01#1'), ...finishRows('01#1')] });
  const taken = withEnv({ pi: 'P2' }, () => rebindOps.drive(dir));
  assert.equal(taken.taken, true);
  assert.equal(taken.from, 'P1');
  assert.equal(taken.driver, 'P2');
  const st = loadRun(dir);
  assert.equal(st.replayed.driver, 'P2');
  const old = state.claim(st.ledgerFile, { kind: 'attempt', keys: ['02#1'], data: { at: Date.now(), harness: 'pi', group: 2, session: 'P1' } });
  assert.equal(old.won, false, 'the session that lost the run must not dispatch');
  assert.equal(old.reason, 'session');
  const again = withEnv({ pi: 'P2' }, () => rebindOps.drive(dir));
  assert.equal(again.taken, false, 'the driver that drives again records nothing');
  assert.equal(loadRun(dir).replayed.drives.length, 1);
});

test('drive does not take over a run with an attempt that is not known to have ended: it names it and records nothing', () => {
  const dir = makeRun({ rows: [reserve('01#1'), { record: 'sent', attempt: '01#1', call_id: 'run-7' }] });
  const result = withEnv({ pi: 'P2' }, () => rebindOps.drive(dir));
  assert.equal(result.taken, false);
  assert.equal(result.lost, 'unfinished');
  assert.deepEqual(result.open.map((entry) => [entry.attempt, entry.call_id]), [['01#1', 'run-7']]);
  assert.equal(loadRun(dir).replayed.drives.length, 0);
  assert.equal(loadRun(dir).replayed.driver, 'P1');
});

test('drive loses to a reservation that was written first, and to another session that took the run over first', () => {
  const dir = makeRun();
  const first = withEnv({ pi: 'P2' }, () => rebindOps.drive(dir, { beforeAppend: () => append(dir, [reserve('01#1')]) }));
  assert.equal(first.taken, false);
  assert.equal(first.lost, 'unfinished');
  assert.deepEqual(first.open.map((entry) => entry.attempt), ['01#1']);
  assert.equal(loadRun(dir).replayed.driver, 'P1');
  const second = makeRun();
  const rival = { record: 'drive', id: 'rival', session: 'P3', from: 'P1', at: Date.now() };
  const lost = withEnv({ pi: 'P2' }, () => rebindOps.drive(second, { beforeAppend: () => append(second, [rival]) }));
  assert.equal(lost.taken, false);
  assert.equal(lost.lost, 'driver');
  assert.equal(lost.driver, 'P3');
  assert.equal(loadRun(second).replayed.driver, 'P3');
});

test('drive refuses a session on another host than the run is bound to, and says to rebind first', () => {
  const dir = makeRun();
  withEnv({ cc: 'C1' }, () => assert.throws(() => rebindOps.drive(dir), refusal(/rebind/)));
});

test('drive of a session that cannot be read changes nothing', () => {
  const dir = makeRun();
  const result = withEnv({}, () => rebindOps.drive(dir));
  assert.equal(result.taken, false);
  assert.equal(result.unidentified, true);
  assert.equal(loadRun(dir).replayed.drives.length, 0);
});

test('after a rebind and a drive, the new session drives on the new host and checkDriver passes it', () => {
  const dir = makeRun({ rows: [reserve('01#1'), ...finishRows('01#1')] });
  withEnv({ cc: 'C1' }, () => {
    rebind(dir, toCc());
    rebindOps.drive(dir);
    state.checkDriver(loadRun(dir));
  });
  const st = loadRun(dir);
  assert.equal(st.replayed.driver, 'C1');
  assert.equal(state.effectiveHarness(st), 'cc');
  withEnv({ pi: 'P1' }, () => assert.throws(() => state.checkDriver(st), state.Refusal));
});

test('requestMismatch is null for the same request and names both sides otherwise', () => {
  assert.equal(binding.requestMismatch(PI_PRO, CC_PRO), null);
  assert.match(binding.requestMismatch(PI_PRO, { ...CC_PRO, effort: 'ultra' }), /effort pro.*effort ultra/);
});

function auditOf(dir) {
  let out = '';
  const write = process.stdout.write;
  process.stdout.write = (chunk) => { out += chunk; return true; };
  let status;
  try { status = auditOps.opAudit(['--run', dir]); } finally { process.stdout.write = write; }
  return { status, out };
}

test('the audit allows drive and rebind rows and counts only the reservations of the session and host that held the run', () => {
  const dir = makeRun({ rows: [reserve('01#1'), ...finishRows('01#1')] });
  withEnv({ cc: 'C1' }, () => { rebind(dir, toCc()); rebindOps.drive(dir); });
  append(dir, [reserve('02#1', { harness: 'cc', session: 'C1' }), reserve('02#1', { harness: 'pi', session: 'P1' }), reserve('03#1', { harness: 'cc', session: 'P1' })]);
  const found = auditOf(dir);
  assert.equal(found.status, 0, found.out);
  assert.match(found.out, /reservations=2 /);
});

test('the audit judges a reservation of the run against the plan as it stood before that reservation', () => {
  const dir = makeRun({ rows: [reserve('01#1'), ...finishRows('01#1')] });
  withEnv({ cc: 'C1' }, () => { rebind(dir, toCc()); rebindOps.drive(dir); });
  append(dir, [reserve('03#1', { harness: 'cc', session: 'C1' })]);
  const found = auditOf(dir);
  assert.equal(found.status, 1);
  assert.match(found.out, /reserved 03#1, but the plan allowed 02#1 at that point/);
});

function cli(args, given = {}) {
  const env = { ...process.env };
  delete env.CLAUDE_CODE_SESSION_ID;
  delete env.PI_SESSION_ID;
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...env, ...given } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const rebindCli = (dir, input, given) => cli(['rebind', '--run', dir, '--input', inputFile(dir, input)], given);
const ledgerOf = (dir) => fs.readFileSync(path.join(dir, 'ledger.jsonl'), 'utf8');
const CC_ENV = { CLAUDE_CODE_SESSION_ID: 'C1' };
const PI_ENV = { PI_SESSION_ID: 'P2' };

const PI_HAIKU = { source: 'runtime', request: 'pi-claude-agent-sdk/haiku', match: 'exact', granularity: 'provider-model', model: 'pi-claude-agent-sdk/haiku', thinking: { state: 'host-inherited' }, resolutionRef: 'ref-h', grounds: 'resolve returned exact' };
const CC_UNRESOLVED = { source: 'runtime', request: 'pi-claude-agent-sdk/haiku', match: 'unresolved', granularity: 'harness-ref', model: null, thinking: { state: 'undisclosed' }, grounds: 'Claude Code takes only sonnet, opus, haiku, fable; a Pi provider model is not translated' };
const haikuPlan = () => planOf({ turns: TURNS.map((entry) => ({ ...entry, selection: 'run-haiku' })), selections: { 'run-haiku': PI_HAIKU } });

test('a request the new host cannot resolve, written as unresolved, is refused through the CLI with its turns, its request and the host answer, and nothing is recorded', () => {
  const dir = makeRun({ plan: haikuPlan(), rows: [reserve('01#1'), ...finishRows('01#1')] });
  const before = ledgerOf(dir);
  const result = rebindCli(dir, toCc({ selections: { 'run-haiku': CC_UNRESOLVED } }), CC_ENV);
  assert.equal(result.status, 1, result.out + result.err);
  assert.equal(result.out, '');
  assert.match(result.err, /^delegation_plan: turns 02, 03: selection run-haiku asks for the model request "pi-claude-agent-sdk\/haiku", which Claude Code cannot resolve: Claude Code takes only sonnet, opus, haiku, fable; a Pi provider model is not translated; the run stays on Pi: resume it in a Pi session, or make a new plan\n$/);
  assert.equal(ledgerOf(dir), before);
});

test('every unresolved selection is named in one refusal, on the way to Pi too, and thinking may be left out', () => {
  const big = { ...CC_PRO, source: 'runtime', effort: undefined, request: 'opus', model: 'opus' };
  const plan = planOf({ harness: 'cc', turns: [turn('01'), turn('02', { mode: 'execute', inputs: ['01'], selection: 'big' }), turn('03', { mode: 'review-dev', inputs: ['02'], selection: 'big' })], selections: { pro: CC_PRO, big } });
  const dir = makeRun({ plan });
  const before = ledgerOf(dir);
  const unresolved = (request, grounds) => ({ source: 'runtime', request, match: 'unresolved', model: null, grounds });
  const profile = { source: 'skill', effort: 'pro', match: 'unresolved', model: null, grounds: 'no candidate for pro' };
  const result = rebindCli(dir, toPi({ selections: { pro: profile, big: unresolved('opus', 'resolve answered unavailable') } }), PI_ENV);
  assert.equal(result.status, 1, result.out + result.err);
  assert.match(result.err, /^delegation_plan: turn 01: selection pro asks for effort pro, which Pi cannot resolve: no candidate for pro; turns 02, 03: selection big asks for the model request "opus"/);
  const only = rebindCli(dir, toPi({ selections: { pro: PI_PRO, big: unresolved('opus', 'resolve answered unavailable') } }), PI_ENV);
  assert.equal(only.status, 1, only.out + only.err);
  assert.match(only.err, /^delegation_plan: turns 02, 03: selection big asks for the model request "opus", which Pi cannot resolve: resolve answered unavailable; the run stays on Claude Code: resume it in a Claude Code session, or make a new plan\n$/);
  assert.equal(ledgerOf(dir), before);
});

test('an unresolved selection that no remaining turn uses keeps the binding it had', () => {
  const dir = makeRun({ plan: planOf({ selections: { pro: PI_PRO, spare: PI_HAIKU } }) });
  const result = rebindCli(dir, toCc({ selections: { pro: CC_PRO, spare: CC_UNRESOLVED } }), CC_ENV);
  assert.equal(result.status, 0, result.out + result.err);
  const chosen = loadRun(dir).replayed.binding.selections;
  assert.equal(chosen.pro.model, 'sonnet');
  assert.equal(chosen.spare.model, 'pi-claude-agent-sdk/haiku');
});

test('an unresolved selection without the host answer or with a model is malformed, and a model Claude Code does not take points to the unresolved form', () => {
  const dir = makeRun({ plan: haikuPlan() });
  const before = ledgerOf(dir);
  const noAnswer = rebindCli(dir, toCc({ selections: { 'run-haiku': { ...CC_UNRESOLVED, grounds: ' ' } } }), CC_ENV);
  assert.equal(noAnswer.status, 64, noAnswer.err);
  assert.match(noAnswer.err, /selection run-haiku is unresolved and needs grounds/);
  const withModel = rebindCli(dir, toCc({ selections: { 'run-haiku': { ...CC_UNRESOLVED, model: 'pi-claude-agent-sdk/haiku' } } }), CC_ENV);
  assert.equal(withModel.status, 64, withModel.err);
  assert.match(withModel.err, /selection run-haiku is unresolved, so its model is null/);
  const foreign = rebindCli(dir, toCc({ selections: { 'run-haiku': { ...CC_UNRESOLVED, match: 'exact', model: 'pi-claude-agent-sdk/haiku' } } }), CC_ENV);
  assert.equal(foreign.status, 64, foreign.err);
  assert.match(foreign.err, /model must be sonnet, opus, haiku, fable on Claude Code; a request this host cannot resolve is written with match unresolved, model null and the host's answer as grounds/);
  assert.equal(ledgerOf(dir), before);
});

function makeWsRun(options) {
  const ws = path.join(root, `ws${++counter}`);
  return { ws, dir: makeRun({ ...options, dir: path.join(ws, 'tmp', 'runs', '2026-12-24_todo') }) };
}

function rebindActionCli(ws, dir, given) {
  const result = cli(['resume', '--ws', ws, '--run', dir], given);
  assert.equal(result.status, 0, result.out + result.err);
  const [head, body] = result.out.split('\n');
  assert.match(head, /^OK resume action=rebind /);
  return JSON.parse(body);
}

test('resume lists the default agent of the host the run moves to for the turns that name none, and keeps a named turn agent', () => {
  const turns = [turn('01'), turn('02', { mode: 'execute', inputs: ['01'], agent: 'reviewer' }), turn('03', { mode: 'review-dev', inputs: ['02'] })];
  const toCcRun = makeWsRun({ plan: { ...planOf({ turns, agents: [piAgent('reviewer')] }), at: 1000 }, rows: [reserve('01#1'), ...finishRows('01#1')] });
  const onCc = rebindActionCli(toCcRun.ws, toCcRun.dir, CC_ENV);
  assert.deepEqual(onCc.agents.find((entry) => entry.default), { name: 'orchestrator-turn', scope: null, default: true, turns: ['03'] });
  assert.deepEqual(onCc.agents.find((entry) => entry.name === 'reviewer').turns, ['02']);
  assert.equal(onCc.agents.some((entry) => entry.name === 'general-purpose'), false);
  const toPiRun = makeWsRun({ plan: { ...planOf({ harness: 'cc', turns, agents: [ccAgent('orchestrator-turn'), ccAgent('reviewer')] }), at: 1000 }, rows: [reserve('01#1', { harness: 'cc' }), ...finishRows('01#1', 'cc')] });
  const onPi = rebindActionCli(toPiRun.ws, toPiRun.dir, PI_ENV);
  assert.deepEqual(onPi.agents.find((entry) => entry.default), { name: 'general-purpose', scope: null, default: true, turns: ['03'] });
  assert.equal(onPi.agents.some((entry) => entry.name === 'orchestrator-turn'), false);
});

test('rebind refuses a host agent that is not the new host default while turns run as the default, and names both and the turns', () => {
  const dir = makeRun({ plan: planOf({ harness: 'cc' }) });
  const before = ledgerOf(dir);
  const kept = { ...piHost(), agent: 'orchestrator-turn' };
  for (const agents of [[piAgent('orchestrator-turn')], []]) {
    const result = rebindCli(dir, toPi({ host: kept, agents }), PI_ENV);
    assert.equal(result.status, 1, result.out + result.err);
    assert.match(result.err, /^delegation_plan: host\.agent is orchestrator-turn, but the default agent on Pi is general-purpose: turns 01, 02, 03 and inserted turns run as the default; write host\.agent general-purpose\n$/);
  }
  const named = makeRun({ plan: planOf({ harness: 'cc', turns: [turn('01', { agent: 'reviewer' })], agents: [ccAgent('orchestrator-turn'), ccAgent('reviewer')] }) });
  const inserted = rebindCli(named, toPi({ host: kept, agents: [piAgent('orchestrator-turn'), piAgent('reviewer')] }), PI_ENV);
  assert.equal(inserted.status, 1, inserted.out + inserted.err);
  assert.match(inserted.err, /host\.agent is orchestrator-turn, but the default agent on Pi is general-purpose: inserted turns run as the default/);
  assert.equal(ledgerOf(dir), before);
  assert.equal(rebindCli(dir, toPi(), PI_ENV).status, 0);
});

test('a runtime-request selection rebound with the effort null that resume printed is accepted through the CLI', () => {
  const selections = { 'run-opus': { source: 'runtime', request: 'opus', match: 'exact', granularity: 'provider-model', model: 'pi-claude-agent-sdk/opus', thinking: { state: 'host-inherited' }, resolutionRef: 'ref-o', grounds: 'resolve returned exact' } };
  const { ws, dir } = makeWsRun({ plan: { ...planOf({ turns: TURNS.map((entry) => ({ ...entry, selection: 'run-opus' })), selections }), at: 1000 }, rows: [reserve('01#1'), ...finishRows('01#1')] });
  const action = rebindActionCli(ws, dir, CC_ENV);
  assert.equal(action.selections[0].effort, null);
  const input = toCc({ selections: { 'run-opus': { source: 'runtime', effort: action.selections[0].effort, request: 'opus', match: 'exact', granularity: 'harness-ref', model: 'opus', thinking: { state: 'undisclosed' }, grounds: 'the listing shows opus' } } });
  const result = rebindCli(dir, input, CC_ENV);
  assert.equal(result.status, 0, result.out + result.err);
  assert.equal(loadRun(dir).replayed.binding.selections['run-opus'].effort, null);
  assert.equal(loadRun(dir).replayed.binding.selections['run-opus'].model, 'opus');
});

NODE
