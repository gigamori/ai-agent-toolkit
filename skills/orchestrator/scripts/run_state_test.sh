#!/usr/bin/env bash
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi
export MO_RUN_STATE_JS="$(native "$here/run_state.js")"
node - <<'NODE'
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync, spawn } = require('node:child_process');

const modulePath = process.env.MO_RUN_STATE_JS;
const state = require(modulePath);
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'run-state-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const ledgerFile = () => path.join(root, `ledger${++counter}.jsonl`);

test('the canonical form ignores object key order and keeps array order', () => {
  assert.equal(state.canonical({ b: 1, a: { d: 2, c: 3 } }), state.canonical({ a: { c: 3, d: 2 }, b: 1 }));
  assert.notEqual(state.canonical({ a: [1, 2] }), state.canonical({ a: [2, 1] }), 'an array order that carries meaning must change the plan hash');
});

const malformed = [
  ['a line that is a JSON array', '[1]\n'],
  ['a record with no record name', '{"id":"r0"}\n'],
  ['a last line with no newline', '{"record":"plan"}'],
];
for (const [label, text] of malformed) {
  test(`${label} is refused with its line number and nothing is guessed`, () => {
    const file = ledgerFile();
    fs.writeFileSync(file, text);
    assert.throws(() => state.readRecords(file), (error) => error instanceof state.Refusal && /line \d+/.test(error.message));
  });
}

test('the first claim on a key wins and a second claim on it loses', () => {
  const file = ledgerFile();
  const first = state.claim(file, { kind: 'start', keys: ['r0'] });
  const second = state.claim(file, { kind: 'start', keys: ['r0'] });
  assert.equal(first.won, true);
  assert.equal(second.won, false, 'a repeated start of the same plan must not both be granted');
});

test('a group claim is one row: any held key loses the whole row and frees nothing', () => {
  const file = ledgerFile();
  assert.equal(state.claim(file, { kind: 'reserve', keys: ['02'] }).won, true);
  const group = state.claim(file, { kind: 'reserve', keys: ['02', '03'] });
  assert.equal(group.won, false);
  assert.equal(state.claim(file, { kind: 'reserve', keys: ['03'] }).won, true, 'the key of a losing group row must stay free');
});

test('a claim needs a kind and a non-empty list of distinct text keys', () => {
  const file = ledgerFile();
  for (const bad of [{ keys: ['a'] }, { kind: 'start' }, { kind: 'start', keys: [] }, { kind: 'start', keys: [1] }, { kind: 'start', keys: ['a', 'a'] }, { kind: 'start', keys: [''] }]) {
    assert.throws(() => state.claim(file, bad), state.Refusal);
  }
  assert.equal(fs.existsSync(file), false);
});

test('a claim row in the ledger with a bad shape makes the replay refuse', () => {
  const file = ledgerFile();
  fs.writeFileSync(file, '{"record":"claim","kind":"start","keys":"r0","id":"x"}\n');
  assert.throws(() => state.replay(state.readRecords(file)), state.Refusal);
});

test('the winner gets a token and the ledger holds only its hash', () => {
  const file = ledgerFile();
  const got = state.claim(file, { kind: 'reserve', keys: ['02'], withToken: true });
  assert.equal(typeof got.token, 'string');
  assert.equal(fs.readFileSync(file, 'utf8').includes(got.token), false, 'the token itself must never reach the ledger');
  const replayed = state.replay(state.readRecords(file));
  assert.equal(state.holdsToken(replayed, 'reserve', '02', got.token), true);
  assert.equal(state.holdsToken(replayed, 'reserve', '02', 'wrong'), false);
  assert.equal(state.holdsToken(replayed, 'reserve', '03', got.token), false);
});

const worker = path.join(root, 'worker.js');
fs.writeFileSync(worker, [
  "const state = require(process.argv[2]);",
  "const [file, kind, key] = process.argv.slice(3);",
  "const result = state.claim(file, { kind, keys: [key] });",
  "process.stdout.write(result.won ? 'won' : 'lost');",
].join('\n'));

function race(modulePathToUse, file, count) {
  return Promise.all(Array.from({ length: count }, () => new Promise((resolve) => {
    const child = spawn(process.execPath, [worker, modulePathToUse, file, 'start', 'r0'], { stdio: ['ignore', 'pipe', 'inherit'] });
    let out = '';
    child.stdout.on('data', (chunk) => { out += chunk; });
    child.on('close', () => resolve(out));
  })));
}

test('eight processes claiming one key at once yield exactly one winner', async () => {
  const outcomes = await race(modulePath, ledgerFile(), 8);
  assert.equal(outcomes.filter((outcome) => outcome === 'won').length, 1, `outcomes: ${outcomes.join(',')}`);
  assert.equal(outcomes.filter((outcome) => outcome === 'lost').length, 7);
});

const HOST_PI = { harness: 'pi', agent: 'general-purpose', environment: null };
const HOST_CC = { harness: 'cc', agent: 'orchestrator-turn', environment: null };
const planRow = (harness = 'pi') => ({ record: 'plan', id: 'p1', hash: 'x', plan: { host: harness === 'pi' ? HOST_PI : HOST_CC } });
const startRow = (session, at = 1000) => ({ record: 'claim', kind: 'start', keys: ['p1'], id: 'start1', data: { at, session } });
let rowCounter = 0;
const reserve = (keys, { session = 'S1', harness = 'pi', at = 5000, extra = {} } = {}) => ({ record: 'claim', kind: 'attempt', keys, id: `res${++rowCounter}`, data: { at, harness, session, group: 1, ...extra } });
const entriesOf = (rows) => rows.map((record, index) => ({ line: index + 1, record }));
const replayOf = (rows) => state.replay(entriesOf(rows));
const stOf = (rows, harness = 'pi') => ({ plan: planRow(harness).plan, replayed: replayOf(rows) });
const unfinishedKeys = (rows) => state.unfinished(stOf(rows)).map((entry) => entry.attempt);
const drive = (session, from, extra = {}) => ({ record: 'drive', id: `drv${++rowCounter}`, session, from, at: 9000, ...extra });
const rebind = (to, from, { driver = 'S1', session = 'S2', extra = {} } = {}) => ({
  record: 'rebind', id: `rb${++rowCounter}`, session, from, driver, at: 9500,
  host: to === 'cc' ? HOST_CC : HOST_PI, selections: {}, route: { state: 'available', constraints: null, grounds: 'g' }, agents: [], ...extra,
});

test('the session is read from the environment: Claude Code first, then Pi, else unknown', () => {
  const saved = { cc: process.env.CLAUDE_CODE_SESSION_ID, pi: process.env.PI_SESSION_ID };
  try {
    process.env.CLAUDE_CODE_SESSION_ID = ' cc-1 ';
    process.env.PI_SESSION_ID = 'pi-1';
    assert.deepEqual(state.currentSession(), { harness: 'cc', session: 'cc-1' }, 'the Claude Code variable wins when both are set');
    process.env.CLAUDE_CODE_SESSION_ID = '  ';
    assert.deepEqual(state.currentSession(), { harness: 'pi', session: 'pi-1' });
    process.env.PI_SESSION_ID = '';
    assert.deepEqual(state.currentSession(), { harness: 'pi', session: null });
  } finally {
    for (const [name, value] of [['CLAUDE_CODE_SESSION_ID', saved.cc], ['PI_SESSION_ID', saved.pi]]) {
      if (value === undefined) delete process.env[name]; else process.env[name] = value;
    }
  }
});

test('the start claim names the driving session; none when it recorded none', () => {
  assert.equal(replayOf([planRow(), startRow('S1')]).driver, 'S1');
  assert.equal(replayOf([planRow(), { ...startRow(null), data: { at: 1 } }]).driver, null);
  assert.equal(replayOf([planRow()]).driver, null);
});

test('a reservation of another session than the driver is invalid, and says why', () => {
  const mine = reserve(['01#1']);
  const theirs = reserve(['02#1'], { session: 'S9' });
  const unknown = reserve(['03#1'], { session: null });
  const replayed = replayOf([planRow(), startRow('S1'), mine, theirs, unknown]);
  assert.equal(replayed.valid.has(mine.id), true);
  assert.equal(replayed.valid.has(theirs.id), false);
  assert.equal(replayed.reasons.get(theirs.id), 'session');
  assert.equal(replayed.valid.has(unknown.id), true, 'a reservation whose session could not be read is not refused for it');
});

test('a reservation on the host the plan is no longer bound to is invalid', () => {
  const onCc = reserve(['01#1'], { harness: 'cc' });
  const onPi = reserve(['01#1'], { harness: 'pi' });
  const replayed = replayOf([planRow('pi'), startRow('S1'), onCc, onPi]);
  assert.equal(replayed.valid.has(onCc.id), false);
  assert.equal(replayed.reasons.get(onCc.id), 'harness');
  assert.equal(replayed.valid.has(onPi.id), true, 'the refused reservation holds no key');
});

test('a parent step reservation is not refused for its harness', () => {
  const step = reserve(['01#1'], { harness: 'parent' });
  assert.equal(replayOf([planRow('cc'), startRow('S1'), step]).valid.has(step.id), true);
});

const sent = (attempt, call = `call-${attempt}`) => ({ record: 'sent', attempt, call_id: call });
const response = (attempt, reply = 'did it\nstatus: ok; file: -') => ({ record: 'response', attempt, reply });
const observation = (attempt, what, extra = {}) => ({ record: 'observation', attempt, what, ...extra });
const base = (harness = 'pi') => [planRow(harness), startRow('S1')];

test('a reservation with no send is unfinished while active and after it expired, with its expiry', () => {
  const active = state.unfinished(stOf([...base(), reserve(['01#1'], { at: Date.now() })]));
  assert.equal(active.length, 1);
  assert.equal(active[0].attempt, '01#1');
  assert.equal(active[0].call_id, null);
  assert.ok(active[0].expires > Date.now(), 'an active reservation reports when it expires');
  const old = state.unfinished(stOf([...base(), reserve(['01#1'], { at: 1 })]));
  assert.equal(old.length, 1, 'an expired reservation still leaves its child unaccounted for');
  assert.equal(old[0].expires, 1 + 120000);
});

test('a sent attempt with no reply is unfinished and names its call', () => {
  const found = state.unfinished(stOf([...base(), reserve(['01#1']), sent('01#1', 'run-9')]));
  assert.deepEqual(found.map((entry) => [entry.attempt, entry.call_id]), [['01#1', 'run-9']]);
  assert.equal(found[0].expires, undefined);
});

test('abandoned counts as unfinished; cancelled and refused launches do not', () => {
  assert.deepEqual(unfinishedKeys([...base(), reserve(['01#1']), { record: 'abandon', attempt: '01#1' }]), ['01#1']);
  assert.deepEqual(unfinishedKeys([...base(), reserve(['01#1']), { record: 'cancel', attempt: '01#1' }]), []);
  assert.deepEqual(unfinishedKeys([...base(), reserve(['01#1']), sent('01#1'), observation('01#1', 'launch-refused', { reason: 'rejected' })]), []);
});

test('a reservation left open by an interrupt is not unfinished', () => {
  assert.deepEqual(unfinishedKeys([...base(), reserve(['01#1']), { record: 'interrupt', evidence: 'user' }]), []);
});

test('a Claude Code attempt is finished by its reply or by a confirmed stop, not by an unconfirmed one', () => {
  const cc = (rows) => state.unfinished(stOf([...base('cc'), reserve(['01#1'], { harness: 'cc' }), sent('01#1'), ...rows], 'cc')).map((entry) => entry.attempt);
  assert.deepEqual(cc([response('01#1')]), []);
  assert.deepEqual(cc([response('01#1'), observation('01#1', 'deny-scan', { verdict: 'DENIED' })]), []);
  assert.deepEqual(cc([observation('01#1', 'time-bound', { cause: 'stall' })]), ['01#1'], 'a stop requested but not observed leaves the child possibly running');
  assert.deepEqual(cc([observation('01#1', 'time-bound', { cause: 'stall' }), observation('01#1', 'stop-observed', { verdict: 'UNCONFIRMED' })]), ['01#1']);
  assert.deepEqual(cc([observation('01#1', 'time-bound', { cause: 'stall' }), observation('01#1', 'stop-observed', { verdict: 'CONFIRMED' })]), []);
  assert.deepEqual(cc([observation('01#1', 'time-bound', { cause: 'stall' }), observation('01#1', 'stop-observed', { verdict: 'UNCONFIRMED' }), response('01#1')]), [], 'a reply that arrived after the stop shows the child ended');
});

test('a Pi attempt is finished by the child reply or a confirmed host end, not by an unconfirmed one', () => {
  const pi = (reply) => state.unfinished(stOf([...base(), reserve(['01#1']), sent('01#1'), response('01#1', reply)])).map((entry) => entry.attempt);
  assert.deepEqual(pi('did it\nstatus: ok; file: x'), []);
  assert.deepEqual(pi('[subagent] outcome=completed'), []);
  assert.deepEqual(pi('[subagent] outcome=stopped cause=delegation'), []);
  assert.deepEqual(pi('[subagent] outcome=completed unconfirmed_descendants=2'), ['01#1']);
  assert.deepEqual(pi('[subagent] outcome=completed unconfirmed_descendants=0'), []);
  assert.deepEqual(pi('[subagent] outcome=stopped cause=timeout'), ['01#1']);
  assert.deepEqual(pi('[subagent] stop_unconfirmed'), ['01#1']);
  assert.deepEqual(pi('did it\nstatus: ok; file: x\n[subagent] outcome=completed unconfirmed_descendants=1'), ['01#1']);
  assert.deepEqual(pi(''), ['01#1'], 'an empty reply shows neither a child reply nor a host end');
});

test('a Pi reply of the host\'s lines alone ends the child only by a completed, error or stopped outcome, and an evidence line alone does not', () => {
  const pi = (reply) => state.unfinished(stOf([...base(), reserve(['01#1']), sent('01#1'), response('01#1', reply)])).map((entry) => entry.attempt);
  assert.deepEqual(pi('[subagent] evidence=host-ref-x\n[subagent] outcome=error cause=provider elapsed=12s'), []);
  assert.deepEqual(pi('[subagent] evidence=host-ref-x\n[subagent] outcome=stopped cause=delegation elapsed=95s'), []);
  assert.deepEqual(pi('[subagent] evidence=host-ref-x\n[subagent] outcome=completed'), []);
  assert.deepEqual(pi('[subagent] evidence=host-ref-x'), ['01#1'], 'an evidence line shows no end');
  assert.deepEqual(pi('[subagent] evidence=host-ref-x\n[subagent] outcome=stop_unconfirmed cause=timeout elapsed=1800s'), ['01#1']);
  assert.deepEqual(pi('[subagent] evidence=host-ref-x\n[subagent] outcome=error cause=provider\n[subagent] outcome=stopped cause=delegation'), ['01#1'], 'two outcomes confirm nothing');
});

test('a parent step is unfinished from its begin to its end', () => {
  const step = [...base(), reserve(['01#1'], { harness: 'parent' }), sent('01#1', 'parent')];
  assert.deepEqual(unfinishedKeys(step), ['01#1']);
  assert.deepEqual(unfinishedKeys([...step, response('01#1')]), []);
});

test('a drive row takes the run over only when nothing is unfinished and it follows the driver it saw', () => {
  const take = replayOf([...base(), drive('S2', 'S1')]);
  assert.equal(take.driver, 'S2');
  assert.equal(take.driverAt, 9000);
  const stale = replayOf([...base(), drive('S2', 'S1'), drive('S3', 'S1')]);
  assert.equal(stale.driver, 'S2', 'two sessions that read the same driver cannot both take over; the first row in the ledger wins');
  const second = drive('S3', 'S1');
  assert.equal(replayOf([...base(), drive('S2', 'S1'), second]).reasons.get(second.id), 'driver');
});

test('a drive after a reservation with no end fails, a drive before it makes the reservation invalid', () => {
  const late = drive('S2', 'S1');
  const open = replayOf([...base(), reserve(['01#1']), late]);
  assert.equal(open.driver, 'S1');
  assert.equal(open.reasons.get(late.id), 'unfinished');
  const old = reserve(['01#1'], { session: 'S1' });
  const after = replayOf([...base(), drive('S2', 'S1'), old]);
  assert.equal(after.driver, 'S2');
  assert.equal(after.valid.has(old.id), false, 'a session that lost the drive must not dispatch');
  assert.equal(after.reasons.get(old.id), 'session');
  const closed = replayOf([...base(), reserve(['01#1']), sent('01#1'), response('01#1'), drive('S2', 'S1')]);
  assert.equal(closed.driver, 'S2');
});

test('a drive before the plan is started is not recorded as a takeover', () => {
  const early = drive('S2', null);
  const replayed = replayOf([planRow(), early]);
  assert.equal(replayed.driver, null);
  assert.equal(replayed.reasons.get(early.id), 'not-started');
});

test('a rebind row binds the run to the new host and makes reservations on the old one invalid', () => {
  const row = rebind('cc', 'pi');
  const old = reserve(['01#1'], { harness: 'pi' });
  const fresh = reserve(['01#1'], { harness: 'cc' });
  const replayed = replayOf([...base(), row, old, fresh]);
  assert.equal(replayed.binding.id, row.id);
  assert.equal(replayed.binding.host.harness, 'cc');
  assert.equal(replayed.valid.has(old.id), false);
  assert.equal(replayed.valid.has(fresh.id), true);
  assert.equal(state.effectiveHarness({ plan: planRow().plan, replayed }), 'cc');
  assert.equal(replayOf(base()).binding, null);
});

test('a rebind is invalid after a reservation with no end, from another driver, for the same host or from a stale host', () => {
  const reasonOf = (rows, row) => replayOf([...rows, row]).reasons.get(row.id);
  const open = rebind('cc', 'pi');
  assert.equal(reasonOf([...base(), reserve(['01#1'])], open), 'unfinished');
  assert.equal(reasonOf(base(), rebind('cc', 'pi', { driver: 'S7' })), 'driver');
  assert.equal(reasonOf(base(), rebind('pi', 'pi')), 'same-host');
  assert.equal(reasonOf(base(), rebind('pi', 'cc')), 'from');
  assert.equal(replayOf([...base(), open]).binding.id, open.id);
  const twice = rebind('cc', 'pi');
  assert.equal(replayOf([...base(), open, twice]).binding.id, open.id, 'a second rebind that read the same host is stale once the first is in the ledger');
});

test('a rebind may bind a plan that was not started yet', () => {
  const row = rebind('cc', 'pi', { driver: null });
  assert.equal(replayOf([planRow(), row]).binding.id, row.id);
});

test('a rebind after a drive must have read that driver, so it cannot race the takeover', () => {
  const rows = [...base(), drive('S2', 'S1')];
  const stale = rebind('cc', 'pi', { driver: 'S1' });
  assert.equal(replayOf([...rows, stale]).binding, null);
  assert.equal(replayOf([...rows, rebind('cc', 'pi', { driver: 'S2' })]).binding.host.harness, 'cc');
});

test('a drive or rebind row with a bad shape makes the replay refuse', () => {
  for (const bad of [{ record: 'drive', id: 'd', session: '', from: null, at: 1 }, { record: 'drive', id: 'd', session: 'S2', from: 3, at: 1 }, { record: 'drive', session: 'S2', from: null, at: 1 }, rebind('cc', 'pi', { extra: { host: 'cc' } }), rebind('cc', 'pi', { extra: { agents: {} } }), rebind('cc', 'pi', { extra: { id: '' } })]) {
    assert.throws(() => replayOf([...base(), bad]), state.Refusal);
  }
});

test('a lost claim carries the reason it lost', () => {
  const file = ledgerFile();
  fs.writeFileSync(file, `${JSON.stringify(planRow())}\n${JSON.stringify(startRow('S1'))}\n`);
  const refused = state.claim(file, { kind: 'attempt', keys: ['01#1'], data: { at: 1, harness: 'pi', session: 'S9', group: 1 } });
  assert.equal(refused.won, false);
  assert.equal(refused.reason, 'session');
  const won = state.claim(file, { kind: 'attempt', keys: ['01#1'], data: { at: 1, harness: 'pi', session: 'S1', group: 1 } });
  assert.equal(won.won, true);
  assert.equal(won.reason, undefined);
});

function withSession(env, body) {
  const saved = { cc: process.env.CLAUDE_CODE_SESSION_ID, pi: process.env.PI_SESSION_ID };
  process.env.CLAUDE_CODE_SESSION_ID = env.cc ?? '';
  process.env.PI_SESSION_ID = env.pi ?? '';
  try { body(); } finally {
    for (const [name, value] of [['CLAUDE_CODE_SESSION_ID', saved.cc], ['PI_SESSION_ID', saved.pi]]) {
      if (value === undefined) delete process.env[name]; else process.env[name] = value;
    }
  }
}

test('checkDriver lets the driver on the bound host pass and names the driver to anyone else', () => {
  const st = stOf([...base(), drive('S2', 'S1')]);
  withSession({ pi: 'S2' }, () => state.checkDriver(st));
  withSession({ pi: 'S1' }, () => assert.throws(() => state.checkDriver(st), (error) => error instanceof state.Refusal && /S2/.test(error.message) && /resume/.test(error.message)));
});

test('checkDriver refuses a session on the other host and points to resume', () => {
  const st = stOf(base());
  withSession({ cc: 'S1' }, () => assert.throws(() => state.checkDriver(st), (error) => error instanceof state.Refusal && /resume/.test(error.message) && /Claude Code/.test(error.message)));
});

test('checkDriver follows a rebind: the bound host is the new one', () => {
  const st = stOf([...base(), rebind('cc', 'pi', { driver: 'S1' })]);
  withSession({ pi: 'S1' }, () => assert.throws(() => state.checkDriver(st), state.Refusal));
  withSession({ cc: 'S1' }, () => state.checkDriver(st));
});

test('checkDriver checks nothing when the session cannot be read', () => {
  withSession({}, () => state.checkDriver(stOf([...base(), drive('S2', 'S1')])));
});

test('checkDriver passes a run whose start recorded no driver', () => {
  withSession({ pi: 'anyone' }, () => state.checkDriver(stOf([planRow()])));
});
NODE
