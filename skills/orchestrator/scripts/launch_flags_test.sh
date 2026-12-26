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
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'launch-flags-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const escaped = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

const NO_SESSION = { CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '' };

function cli(args, env = {}) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...process.env, ...NO_SESSION, ...env } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const PI_SELECTION = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' };
const ROUTE = { state: 'available', constraints: null, grounds: 'the native route is listed' };
const AGENT = { name: 'general-purpose', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/general-purpose.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned general-purpose' };

function bound(input) {
  return {
    host: { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT },
    selections: { pro: PI_SELECTION },
    route: ROUTE,
    agents: [AGENT],
    ...input,
    turns: input.turns.map((turn) => (turn.mode === null ? turn : { ...turn, selection: 'pro', effort: 'pro' })),
  };
}

const DOC = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change');
const taskText = (...steps) => lf('# Task', '', '## Next Steps', '', ...steps.map((text, index) => `${index + 1}. ${text}`), '', '<!-- @log:begin -->', '<!-- @log:end -->');
const THREE_STEPS = ['survey the layout', 'implement the fix', 'review the change'];

function stage({ flags, request, task = false, at, gates, extra = {} } = {}) {
  const dir = at ?? path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, task ? 'task.md' : 'todolist.md');
  fs.writeFileSync(file, task ? taskText(...THREE_STEPS) : DOC);
  if (request !== undefined || (flags ?? []).length > 0) fs.writeFileSync(path.join(dir, 'request.md'), request ?? lf(`launch ${flags.join(' ')}`));
  const input = {
    plan: 'r0', approvalRef: 'ap1',
    source: task ? { kind: 'taskflow-next-steps', file: slashed(file) } : { kind: 'document', file: slashed(file), heading_line: 1 },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
    ...(flags === undefined ? {} : { flags }),
    ...(gates === undefined ? {} : { gates }),
    ...extra,
  };
  return { dir, file, input };
}

function init(staged, input = staged.input) {
  const inputFile = path.join(staged.dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(bound(input)));
  return cli(['init', '--run', staged.dir, '--input', inputFile]);
}

const ledgerOf = (staged) => path.join(staged.dir, 'ledger.jsonl');
const rowsOf = (staged) => state.readRecords(ledgerOf(staged)).map((entry) => entry.record);
const planRow = (staged) => rowsOf(staged).find((row) => row.record === 'plan');
const startRow = (staged) => rowsOf(staged).find((row) => row.record === 'claim' && row.kind === 'start');
const hashOf = (result) => /hash=([0-9a-f]{64})/.exec(result.out)[1];

function refused(result, pattern, label, status = 1) {
  assert.equal(result.status, status, `${label}: expected exit ${status}, got ${result.status}: ${result.out}${result.err}`);
  assert.match(result.err, pattern, label);
}

const tableLine = (staged, prefix) => fs.readFileSync(path.join(staged.dir, 'r0-table.md'), 'utf8').split('\n').find((line) => line.startsWith(prefix));

function approve(staged, hash, { kind = 'user-plan', evidence, extra = [], env } = {}) {
  if (kind === 'user-plan') fs.writeFileSync(path.join(staged.dir, 'approval.md'), evidence ?? 'user message: run plan r0');
  return cli(['approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', kind, ...extra], env);
}

const LAUNCHES = [
  ['no flag, a document', [], false, { start: 'presented', auto: 0, decider: 'human', flags: [] }],
  ['no flag, a task\'s Next Steps', [], true, { start: 'presented', auto: 2, decider: 'human', flags: [] }],
  ['--auto', ['--auto'], false, { start: 'automatic', auto: 2, decider: 'human', flags: ['--auto'] }],
  ['--auto, a task', ['--auto'], true, { start: 'automatic', auto: 2, decider: 'human', flags: ['--auto'] }],
  ['--auto=5', ['--auto=5'], false, { start: 'automatic', auto: 5, decider: 'human', flags: ['--auto=5'] }],
  ['--auto=0', ['--auto=0'], true, { start: 'automatic', auto: 0, decider: 'human', flags: ['--auto=0'] }],
  ['--replans=3', ['--replans=3'], false, { start: 'presented', auto: 3, decider: 'human', flags: ['--replans=3'] }],
  ['--replans=0, a task', ['--replans=0'], true, { start: 'presented', auto: 0, decider: 'human', flags: ['--replans=0'] }],
  ['--decider=llm, a document', ['--decider=llm'], false, { start: 'presented', auto: 0, decider: 'llm', flags: ['--decider=llm'] }],
  ['--decider=llm, a task', ['--decider=llm'], true, { start: 'presented', auto: 2, decider: 'llm', flags: ['--decider=llm'] }],
  ['--decider=human --auto=1, in this order', ['--decider=human', '--auto=1'], false, { start: 'automatic', auto: 1, decider: 'human', flags: ['--auto=1', '--decider=human'] }],
];
for (const [label, flags, task, expected] of LAUNCHES) {
  test(`the launch ${label} fixes how the plan starts, its re-plans and its decider`, () => {
    const staged = stage({ flags, task });
    const result = init(staged);
    assert.equal(result.status, 0, result.err);
    const { plan } = planRow(staged);
    assert.deepEqual({ start: plan.start, auto: plan.auto, decider: plan.decider, flags: plan.flags }, expected);
    assert.equal(Number.isSafeInteger(plan.at) && plan.at > 0, true, 'the plan records when it was made, in milliseconds');
    assert.match(result.out, new RegExp(`^Start: ${expected.start} \\(`, 'm'));
    assert.match(result.out, new RegExp(`^Re-plans: ${expected.auto} \\(`, 'm'));
    assert.match(result.out, new RegExp(`^Decider: ${expected.decider} \\(`, 'm'));
  });
}

test('the table names where each setting came from: the request, the task\'s default, or nothing', () => {
  const asked = stage({ flags: ['--replans=3', '--decider=llm'], task: true });
  const result = init(asked);
  assert.match(result.out, /^Start: presented \(--replans=3 from request\.md\)$/m);
  assert.match(result.out, /^Re-plans: 3 \(--replans=3 from request\.md\)$/m);
  assert.match(result.out, /^Decider: llm \(--decider=llm from request\.md\)$/m);
  const defaulted = stage({ task: true });
  const defaultResult = init(defaulted);
  assert.match(defaultResult.out, /^Start: presented \(default\)$/m);
  assert.match(defaultResult.out, /^Re-plans: 2 \(taskflow task default\)$/m);
  assert.match(defaultResult.out, /^Decider: human \(default\)$/m);
});

const REFUSED_LAUNCHES = [
  [['--auto', '--replans=2'], /--auto and --replans cannot be given together/],
  [['--auto', '--auto=3'], /--auto is given twice/],
  [['--replans=1', '--replans=2'], /--replans is given twice/],
  [['--decider=human', '--decider=llm'], /--decider is given twice/],
  [['--auto=x'], /--auto=x: N must be a whole number/],
  [['--auto=-1'], /--auto=-1: N must be a whole number/],
  [['--auto='], /--auto=: N must be a whole number/],
  [['--replans'], /--replans needs =N/],
  [['--replans=x'], /--replans=x: N must be a whole number/],
  [['--decider=bot'], /--decider=bot: the decider is human or llm/],
  [['--decider'], /--decider needs =human or =llm/],
  [['--until=0'], /--until=0: a step number is a whole number from 1/],
  [['--until=x'], /--until=x: a step number is a whole number from 1/],
  [['--until=2', '--until=3'], /--until is given twice/],
  [['--release-gates=', ], /--release-gates=: name turn keys of two or more digits/],
  [['--release-gates=2'], /--release-gates=2: name turn keys of two or more digits/],
  [['--release-gates', '--release-gates=02'], /--release-gates is given twice/],
];
for (const [flags, pattern] of REFUSED_LAUNCHES) {
  test(`init refuses the launch ${flags.join(' ')} and writes no ledger`, () => {
    const staged = stage({ flags });
    refused(init(staged), pattern, flags.join(' '));
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}

test('init refuses a token that is no flag of the plan or of its start, and one the request does not hold word for word', () => {
  const unknown = stage({ flags: ['--plan'], request: lf('launch --plan') });
  refused(init(unknown), /--plan is no flag init takes/, 'unknown token', 64);
  const absent = stage({ flags: ['--auto'], request: lf('run the plan, please') });
  refused(init(absent), /--auto is not in request\.md/, 'token missing from the request', 64);
  const longer = stage({ flags: ['--auto'], request: lf('launch --auto=2') });
  refused(init(longer), /--auto is not in request\.md/, 'a token that is only the start of another', 64);
  const prefixed = stage({ flags: ['--auto'], request: lf('launch --auto-invocation') });
  refused(init(prefixed), /--auto is not in request\.md/, 'a token inside a longer word', 64);
  const noRequest = stage({ flags: ['--auto'] });
  fs.rmSync(path.join(noRequest.dir, 'request.md'));
  refused(init(noRequest), /request\.md/, 'no request.md', 64);
  const notText = stage({ flags: [] });
  refused(init(notText, { ...notText.input, flags: [2] }), /flags must be an array of the launch's tokens/, 'a non-text token', 64);
  const notArray = stage({});
  refused(init(notArray, { ...notArray.input, flags: '--auto' }), /flags must be an array of the launch's tokens/, 'flags not an array', 64);
  for (const staged of [unknown, absent, longer, prefixed, noRequest, notText, notArray]) assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('init takes no auto or decider of its own any more', () => {
  for (const extra of [{ auto: 2 }, { decider: 'llm' }]) {
    const staged = stage({ extra });
    refused(init(staged), /auto and decider are no init fields: pass the launch's tokens in flags/, JSON.stringify(extra), 64);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  }
});

test('a start token is shown and kept as the launch\'s evidence, and stays out of the plan\'s flags', () => {
  const staged = stage({ flags: ['--auto', '--until=2', '--release-gates=02'] });
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const row = planRow(staged);
  assert.deepEqual(row.plan.flags, ['--auto']);
  assert.deepEqual(row.startTokens, ['--until=2', '--release-gates=02']);
});

test('a plan that continues a run takes its plan flags from it, and refuses other ones and any start token', () => {
  const prior = stage({ flags: ['--auto', '--decider=llm'] });
  const presented = init(prior);
  assert.equal(presented.status, 0, presented.err);
  assert.equal(approve(prior, hashOf(presented)).status, 0);
  ranToStop(prior);
  const continuing = (flags) => {
    const dir = path.join(path.dirname(prior.dir), `next${++counter}`);
    fs.mkdirSync(dir, { recursive: true });
    const steps = path.join(dir, 'steps.md');
    fs.writeFileSync(steps, lf('# Steps', '1. survey the layout (from: 1)', '2. implement the fix (from: 2) (split: boundary)', '   split-reason: reads other files', '3. review the change (from: 3) (split: boundary)', '   split-reason: reads other files'));
    fs.writeFileSync(path.join(dir, 'request.md'), lf('launch --auto --decider=llm --until=2 --auto=4'));
    const input = {
      plan: 'r1', approvalRef: 'ap2', continues: slashed(prior.dir),
      source: { kind: 'document', file: slashed(steps), heading_line: 1, from: { file: slashed(prior.file), heading_line: 1 } },
      items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
      turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
      ...(flags === undefined ? {} : { flags }),
    };
    return { dir, input };
  };
  refused(init(continuing(['--auto=4'])), /a plan that continues a run takes its settings from that run and from the leading tokens of the continuation request \(--auto --decider=llm\), and flags would give --auto=4 --decider=llm: leave the plan tokens out of flags/, 'other plan flags', 64);
  refused(init(continuing(['--until=2'])), /a plan that continues a run takes no start token at init/, 'a start token', 64);
  const same = continuing(['--decider=llm', '--auto']);
  assert.equal(init(same).status, 0);
  assert.deepEqual(planRow(same).plan.flags, ['--auto', '--decider=llm']);
  assert.equal(planRow(same).plan.auto, 2);
  assert.equal(planRow(same).plan.decider, 'llm');
});

function ranToStop(staged) {
  const file = path.join(staged.dir, 'halt.json');
  fs.writeFileSync(file, JSON.stringify({ kind: 'halt', evidence: 'the person stopped the run' }));
  assert.equal(cli(['record', '--run', staged.dir, '--input', file]).status, 0);
}

function followUp(prior, flags, extra = {}) {
  const dir = path.join(path.dirname(prior.dir), `followup${++counter}`);
  const staged = stage({ flags, at: dir, extra: { follows: slashed(prior.dir), ...extra } });
  return staged;
}

test('a follow-up takes the plan flags of the run it follows, family by family, and --auto and --replans override one another', () => {
  const prior = stage({ flags: ['--auto=4', '--decider=llm'] });
  assert.equal(init(prior).status, 0);
  const plain = followUp(prior, []);
  const plainResult = init(plain);
  assert.equal(plainResult.status, 0, plainResult.err);
  assert.deepEqual({ start: planRow(plain).plan.start, auto: planRow(plain).plan.auto, decider: planRow(plain).plan.decider, flags: planRow(plain).plan.flags }, { start: 'automatic', auto: 4, decider: 'llm', flags: ['--auto=4', '--decider=llm'] });
  assert.match(plainResult.out, new RegExp(`^Start: automatic \\(--auto=4 carried from ${escaped(slashed(prior.dir))}\\)$`, 'm'));
  assert.match(plainResult.out, new RegExp(`^Re-plans: 4 \\(--auto=4 carried from ${escaped(slashed(prior.dir))}\\)$`, 'm'));
  assert.equal(planRow(plain).plan.follows, slashed(prior.dir));
  const replans = followUp(prior, ['--replans=1']);
  assert.equal(init(replans).status, 0);
  assert.deepEqual({ start: planRow(replans).plan.start, auto: planRow(replans).plan.auto, decider: planRow(replans).plan.decider, flags: planRow(replans).plan.flags }, { start: 'presented', auto: 1, decider: 'llm', flags: ['--replans=1', '--decider=llm'] });
  const human = followUp(prior, ['--decider=human', '--auto']);
  assert.equal(init(human).status, 0);
  assert.deepEqual(planRow(human).plan.flags, ['--auto', '--decider=human']);
  const reverse = stage({ flags: ['--replans=2'] });
  assert.equal(init(reverse).status, 0);
  const auto = followUp(reverse, ['--auto']);
  assert.equal(init(auto).status, 0);
  assert.deepEqual(planRow(auto).plan.flags, ['--auto']);
});

test('a follow-up of a run with no flag has none either, and a task\'s default re-plans apply to the follow-up\'s own source', () => {
  const prior = stage({});
  assert.equal(init(prior).status, 0);
  const next = followUp(prior, []);
  assert.equal(init(next).status, 0);
  assert.deepEqual({ start: planRow(next).plan.start, auto: planRow(next).plan.auto, flags: planRow(next).plan.flags }, { start: 'presented', auto: 0, flags: [] });
  const dir = path.join(path.dirname(prior.dir), `followup${++counter}`);
  const task = stage({ task: true, at: dir, extra: { follows: slashed(prior.dir) } });
  const result = init(task);
  assert.equal(result.status, 0, result.err);
  assert.equal(planRow(task).plan.auto, 2);
  assert.match(result.out, /^Re-plans: 2 \(taskflow task default\)$/m);
});

test('a follow-up carries neither --until nor --release-gates, and its own start tokens are its own', () => {
  const prior = stage({ flags: ['--auto', '--until=2', '--release-gates'] });
  assert.equal(init(prior).status, 0);
  const next = followUp(prior, []);
  assert.equal(init(next).status, 0);
  assert.deepEqual(planRow(next).plan.flags, ['--auto']);
  assert.deepEqual(planRow(next).startTokens, []);
  const own = followUp(prior, ['--until=3']);
  assert.equal(init(own).status, 0);
  assert.deepEqual(planRow(own).startTokens, ['--until=3']);
});

test('follows and continues together, a follows run that does not exist or holds no plan, are refused', () => {
  const prior = stage({ flags: ['--auto'] });
  assert.equal(init(prior).status, 0);
  const both = followUp(prior, [], { continues: slashed(prior.dir) });
  refused(init(both), /follows and continues cannot be given together/, 'both', 64);
  const missing = stage({ extra: { follows: slashed(path.join(root, 'nowhere')) } });
  assert.equal(init(missing).status, 1);
  const empty = path.join(root, `empty${++counter}`);
  fs.mkdirSync(empty);
  const noPlan = stage({ extra: { follows: slashed(empty) } });
  refused(init(noPlan), /holds no plan|is not a directory|cannot read/, 'a run without a plan');
  const old = stage({});
  assert.equal(init(old).status, 0);
  const rows = rowsOf(old).map((row) => {
    if (row.record !== 'plan') return row;
    const { flags, ...plan } = row.plan;
    return { ...row, plan, hash: state.planHash(plan) };
  });
  fs.writeFileSync(ledgerOf(old), rows.map((row) => JSON.stringify(row)).join('\n') + '\n');
  refused(init(followUp(old, [])), /the plan records no flags: the ledger was written by an earlier form of the skill and is not read/, 'a ledger written before plan flags existed');
});

test('an automatic start takes no evidence and records the table\'s Start line, and a plan that starts presented never starts that way', () => {
  const staged = stage({ flags: ['--auto'] });
  const hash = hashOf(init(staged));
  for (const kind of ['user-plan', 'auto-invocation', 'continue-request']) {
    refused(cli(['approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', kind, '--evidence', tableLine(staged, 'Start:')]), /approve takes no --evidence/, `--evidence with ${kind}`, 64);
    refused(cli(['approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', kind, '--evidence=go']), /approve takes no --evidence/, `--evidence= with ${kind}`, 64);
  }
  assert.equal(startRow(staged), undefined);
  assert.equal(approve(staged, hash, { kind: 'auto-invocation' }).status, 0);
  assert.equal(startRow(staged).data.evidence, 'Start: automatic (--auto from request.md)');
  const presented = stage({ flags: ['--replans=2'] });
  refused(approve(presented, hashOf(init(presented)), { kind: 'auto-invocation' }), /not launched with --auto: present its table and wait/, 'a plan launched with --replans only');
});

test('a user-plan approval reads the user\'s words from approval.md as written, and refuses one that is missing or empty', () => {
  const missing = stage({});
  const hash = hashOf(init(missing));
  const file = path.join(missing.dir, 'approval.md');
  refused(cli(['approve', '--run', missing.dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan']), new RegExp(`${slashed(file).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')} cannot be read`), 'no approval.md', 64);
  fs.writeFileSync(file, '\uFEFF \r\n\t\r\n');
  refused(cli(['approve', '--run', missing.dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan']), /approval\.md is empty/, 'a blank approval.md', 64);
  assert.equal(startRow(missing), undefined);
  fs.writeFileSync(file, '\uFEFF/1 でお願いします\r\nc:/work と /tmp も\r\n');
  assert.equal(cli(['approve', '--run', missing.dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan']).status, 0);
  assert.equal(startRow(missing).data.evidence, '/1 でお願いします\nc:/work と /tmp も');
});

test('a follow-up that carried --auto starts automatically on the carried Start line', () => {
  const prior = stage({ flags: ['--auto'] });
  assert.equal(init(prior).status, 0);
  const next = followUp(prior, []);
  const result = init(next);
  const evidence = result.out.split('\n').find((line) => line.startsWith('Start:'));
  assert.match(evidence, /carried from/);
  const done = cli(['approve', '--run', next.dir, '--plan', 'r0', '--hash', hashOf(result), '--kind', 'auto-invocation']);
  assert.equal(done.status, 0, done.err);
  assert.equal(rowsOf(next).find((row) => row.record === 'claim' && row.kind === 'start').data.evidence, evidence);
});

test('approve records the session, the time, the range and the gates a start released', () => {
  const gates = [{ target: '02', basis: 'implement the fix', holds: ['03'] }];
  const staged = stage({ gates });
  const result = init(staged);
  const done = approve(staged, hashOf(result), { env: { PI_SESSION_ID: 'session-a' } });
  assert.equal(done.status, 0, done.err);
  const { data } = startRow(staged);
  assert.deepEqual({ ...data, at: typeof data.at, evidence: undefined }, { approval: 'user-plan', evidence: undefined, hash: hashOf(result), session: 'session-a', at: 'number', until: null, released: [], flags: [] });
  assert.match(done.out, /until=none released=none session=session-a/);
  const unobserved = stage({ gates });
  const other = approve(unobserved, hashOf(init(unobserved)));
  assert.equal(other.status, 0, other.err);
  assert.equal(startRow(unobserved).data.session, null, 'with no session id in the environment the session is not known');
  assert.match(other.out, /session=unobserved/);
});

test('a plan started by another session is refused to a session that tries to start it again, and plainly when no session is known', () => {
  const staged = stage({});
  const hash = hashOf(init(staged));
  assert.equal(approve(staged, hash, { env: { PI_SESSION_ID: 'pi-1' } }).status, 0);
  refused(approve(staged, hash, { env: { PI_SESSION_ID: 'pi-2' } }), /needs-human: plan r0 was started by another session \(pi-1\)/, 'another session');
  refused(approve(staged, hash, { env: { PI_SESSION_ID: 'pi-1' } }), /needs-human: plan r0 was already started\s*$/, 'the same session');
  refused(approve(staged, hash), /needs-human: plan r0 was already started\s*$/, 'no session known');
});

const GATES = [{ target: '02', basis: 'implement the fix', holds: ['03'] }];

test('--until N limits the start to the first N steps and the plan must have turns beyond N', () => {
  const staged = stage({ gates: GATES });
  const hash = hashOf(init(staged));
  assert.equal(approve(staged, hash, { extra: ['--until', '2'] }).status, 0);
  assert.equal(startRow(staged).data.until, 2);
  const forms = stage({});
  const formsHash = hashOf(init(forms));
  assert.equal(approve(forms, formsHash, { extra: ['--until=1'] }).status, 0, 'the --until=N spelling is read too');
  assert.equal(startRow(forms).data.until, 1);
  for (const [extra, pattern, status] of [
    [['--until', '0'], /--until=0: a step number is a whole number from 1/, 64],
    [['--until', 'two'], /--until=two: a step number is a whole number from 1/, 64],
    [['--until', '3'], /no step after step 3 runs a turn: omit --until/, 1],
    [['--until', '9'], /the plan has no step 9/, 1],
  ]) {
    const each = stage({});
    refused(approve(each, hashOf(init(each)), { extra }), pattern, extra.join(' '), status);
    assert.equal(startRow(each), undefined);
  }
});

test('a range that cuts a turn off from its input or from its gate\'s target is refused', () => {
  const late = stage({
    extra: { groups: [['03'], ['01'], ['02']], turns: [{ key: '01', mode: 'survey', inputs: ['03'] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: [] }] },
  });
  const result = init(late);
  assert.equal(result.status, 0, result.err);
  refused(approve(late, hashOf(result), { extra: ['--until', '2'] }), /turn 01 \(step 1\) takes input 03 from step 3, which --until 2 leaves out/, 'a plain range', 1);
  const reordered = stage({
    gates: [{ target: '03', basis: 'review the change', holds: ['01'] }],
    extra: { groups: [['03'], ['01'], ['02']], turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: [] }] },
  });
  const reorderedResult = init(reordered);
  assert.equal(reorderedResult.status, 0, reorderedResult.err);
  refused(approve(reordered, hashOf(reorderedResult), { extra: ['--until', '2'] }), /the gate on turn 03 holds turn 01 of step 1, but its target is in step 3, which --until 2 leaves out/, 'a gate whose target is outside', 1);
});

test('--release-gates needs the token word for word in the launch or in the execution command, and names gates of the plan', () => {
  const launched = stage({ flags: ['--release-gates=02'], gates: GATES });
  const launchedHash = hashOf(init(launched));
  assert.equal(approve(launched, launchedHash, { extra: ['--release-gates=02'] }).status, 0);
  assert.deepEqual(startRow(launched).data.released, ['02']);
  const said = stage({ gates: GATES });
  const saidHash = hashOf(init(said));
  refused(approve(said, saidHash, { extra: ['--release-gates=02'] }), /--release-gates=02 is in neither the launch's tokens nor the evidence \(approval\.md\)/, 'no token anywhere', 64);
  refused(approve(said, saidHash, { evidence: 'go and release gate 02 as well', extra: ['--release-gates=02'] }), /--release-gates=02 is in neither/, 'words, not the token', 64);
  refused(approve(said, saidHash, { evidence: 'go --release-gates=02,06', extra: ['--release-gates=02'] }), /--release-gates=02 is in neither/, 'a longer list is another token', 64);
  refused(approve(said, saidHash, { evidence: 'go --release-gates=02', extra: ['--release-gates'] }), /--release-gates is in neither/, 'all gates are not 02 alone', 64);
  assert.equal(startRow(said), undefined);
  assert.equal(approve(said, saidHash, { evidence: 'go --release-gates=02 now', extra: ['--release-gates=02'] }).status, 0);
  assert.deepEqual(startRow(said).data.released, ['02']);
  const all = stage({ gates: GATES });
  assert.equal(approve(all, hashOf(init(all)), { evidence: 'go --release-gates please', extra: ['--release-gates'] }).status, 0);
  assert.deepEqual(startRow(all).data.released, ['02']);
  const unknown = stage({ gates: GATES });
  refused(approve(unknown, hashOf(init(unknown)), { evidence: 'go --release-gates=04', extra: ['--release-gates=04'] }), /--release-gates=04 names turn 04, which is the target of no gate/, 'a key with no gate', 1);
});

test('a range named in the launch\'s tokens or the evidence must be the one approve is given', () => {
  const staged = stage({ flags: ['--until=2'] });
  const hash = hashOf(init(staged));
  refused(approve(staged, hash, { extra: ['--until', '1'] }), /--until 1 contradicts --until=2 in the launch's tokens/, 'a range that differs from the launch', 64);
  assert.equal(approve(staged, hash, { extra: ['--until', '2'] }).status, 0);
  const worded = stage({});
  refused(approve(worded, hashOf(init(worded)), { evidence: 'go until --until=3', extra: ['--until', '1'] }), /--until 1 contradicts --until=3 in the evidence/, 'a range that differs from the words', 64);
  const natural = stage({});
  assert.equal(approve(natural, hashOf(init(natural)), { evidence: 'step 1 まで進めろ', extra: ['--until', '1'] }).status, 0, 'a range in plain words has no token to compare with');
});

test('approve takes only the three kinds of approval', () => {
  const staged = stage({});
  refused(approve(staged, hashOf(init(staged)), { kind: 'nonsense' }), /--kind must be user-plan, auto-invocation or continue-request/, 'another kind', 64);
  assert.equal(startRow(staged), undefined);
});

const { FlagProblem, planTokensSaid } = require(path.join(scriptsDir, 'launch_flags.js'));
const { loadRun } = require(path.join(scriptsDir, 'exec_state.js'));

test('the plan tokens of a message are its leading ones; one after the path or in the text is outside them, and one in code is a mention', () => {
  assert.deepEqual(planTokensSaid('pj:proj /orchestrator --decider=llm C:/ws/work/r'), { tokens: ['--decider=llm'], outside: [] });
  assert.deepEqual(planTokensSaid('--auto=1 続けろ'), { tokens: ['--auto=1'], outside: [] });
  assert.deepEqual(planTokensSaid('mode:execute --plan --until=2 --replans=2 c:/x'), { tokens: ['--replans=2'], outside: [] });
  assert.deepEqual(planTokensSaid('/orchestrator C:/runs/r --decider=llm'), { tokens: [], outside: ['--decider=llm'] });
  assert.deepEqual(planTokensSaid('続けろ。README に --auto の説明も足せ'), { tokens: [], outside: ['--auto'] });
  assert.deepEqual(planTokensSaid('続けろ。`--auto` の説明'), { tokens: [], outside: [] });
  assert.deepEqual(planTokensSaid(lf('go', '```', '--decider=llm', '```')), { tokens: [], outside: [] });
  assert.deepEqual(planTokensSaid('--automatic --auto-x --plan go --auto-invocation'), { tokens: [], outside: [] });
  assert.throws(() => planTokensSaid('--decider=gpt go'), FlagProblem);
  assert.throws(() => planTokensSaid('--auto --replans=1 go'), FlagProblem);
});

test('before a plan starts, the settings its run would use are the plan\'s own', () => {
  for (const [label, flags, task] of LAUNCHES) {
    const staged = stage({ flags, task });
    assert.equal(init(staged).status, 0, label);
    const { plan } = planRow(staged);
    const { settings } = loadRun(staged.dir);
    assert.deepEqual([settings.start, settings.auto, settings.decider], [plan.start, plan.auto, plan.decider], label);
  }
});

function continuingStopped(prior, appended) {
  const dir = path.join(path.dirname(prior.dir), `next${++counter}`);
  fs.mkdirSync(dir, { recursive: true });
  const steps = path.join(dir, 'steps.md');
  fs.writeFileSync(steps, lf('# Steps', '1. survey the layout (from: 1)', '2. implement the fix (from: 2) (split: boundary)', '   split-reason: reads other files', '3. review the change (from: 3) (split: boundary)', '   split-reason: reads other files'));
  fs.writeFileSync(path.join(dir, 'request.md'), `${fs.readFileSync(path.join(prior.dir, 'request.md'), 'utf8')}${appended}\n`);
  const input = {
    plan: 'r1', approvalRef: 'ap2', continues: slashed(prior.dir),
    source: { kind: 'document', file: slashed(steps), heading_line: 1, from: { file: slashed(prior.file), heading_line: 1 } },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
  };
  return { dir, input };
}

function stoppedWith(words) {
  const prior = stage({ request: lf('launch') });
  assert.equal(approve(prior, hashOf(init(prior)), { evidence: words }).status, 0);
  ranToStop(prior);
  return prior;
}

const tableOf = (staged, plan = 'r1') => fs.readFileSync(path.join(staged.dir, `${plan}-table.md`), 'utf8');
const approveContinue = (staged, result) => cli(['approve', '--run', staged.dir, '--plan', 'r1', '--hash', hashOf(result), '--kind', 'continue-request']);

test('a plan that continues a run takes the settings that run used, not the ones its plan recorded', () => {
  const prior = stoppedWith('--decider=llm go');
  const next = continuingStopped(prior, 'go on');
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(planRow(next).plan.decider, 'llm');
  assert.match(tableOf(next), new RegExp(`^Decider: llm \\(--decider=llm carried from ${escaped(slashed(prior.dir))}\\)$`, 'm'));
});

test('the leading tokens of a continuation request set the plan that continues a stopped run; one after its text sets nothing and holds the plan for approval; one in backticks is a mention', () => {
  const leading = continuingStopped(stoppedWith('go'), '--decider=llm \u7d9a\u3051\u308d');
  const leadingResult = init(leading);
  assert.equal(leadingResult.status, 0, leadingResult.err);
  assert.match(tableOf(leading), /^Decider: llm \(--decider=llm from request\.md\)$/m);
  assert.equal(approveContinue(leading, leadingResult).status, 0);
  assert.deepEqual(startRow(leading).data.flags, []);
  const trailing = continuingStopped(stoppedWith('go'), '\u7d9a\u3051\u308d --decider=llm');
  const trailingResult = init(trailing);
  assert.equal(trailingResult.status, 0, trailingResult.err);
  assert.equal(planRow(trailing).plan.decider, 'human');
  assert.match(tableOf(trailing), /^Warning: the continuation request in request\.md holds --decider=llm outside its leading tokens: it was not applied \(the user sets it by writing it first, or mentions it in backticks\); this plan waits for the user's approval$/m);
  refused(approveContinue(trailing, trailingResult), /cannot be matched/, 'continue-request over a token outside the leading ones');
  const mentioned = continuingStopped(stoppedWith('go'), '\u7d9a\u3051\u308d\u3002`--decider=llm` \u306e\u8aac\u660e\u3092\u76f4\u305b');
  assert.equal(init(mentioned).status, 0);
  assert.equal(planRow(mentioned).plan.decider, 'human');
  assert.deepEqual(planRow(mentioned).plan.continues.ambiguous, []);
});

test('a plan that continues a stopped run takes plan tokens in flags that give the settings the code reads, and refuses ones that would change them', () => {
  const appended = '--decider=llm 続けろ。--replans=1 の説明';
  const none = continuingStopped(stoppedWith('go'), appended);
  assert.equal(init(none).status, 0);
  assert.equal(planRow(none).plan.decider, 'llm');
  const same = continuingStopped(stoppedWith('go'), appended);
  same.input.flags = ['--decider=llm'];
  const sameResult = init(same);
  assert.equal(sameResult.status, 0, sameResult.err);
  assert.equal(planRow(same).plan.decider, 'llm');
  const other = continuingStopped(stoppedWith('go'), appended);
  other.input.flags = ['--replans=1'];
  refused(init(other), /takes its settings from that run and from the leading tokens of the continuation request \(--decider=llm\), and flags would give --replans=1 --decider=llm: leave the plan tokens out of flags/, 'a plan token that changes the settings', 64);
  assert.equal(fs.existsSync(ledgerOf(other)), false);
});

test('approve takes no plan token as an argument: it reads the settings from approval.md', () => {
  const staged = stage({});
  const hash = hashOf(init(staged));
  refused(approve(staged, hash, { evidence: '--decider=llm go', extra: ['--decider=llm'] }), /unknown argument: --decider=llm/, 'a plan token as an argument', 64);
  assert.equal(startRow(staged), undefined);
  const begun = approve(staged, hash, { evidence: '--decider=llm go' });
  assert.equal(begun.status, 0, begun.err);
  assert.deepEqual(startRow(staged).data.flags, ['--decider=llm']);
  assert.match(begun.out, /^Settings: re-plans 0 \(as planned\); decider llm \(--decider=llm from approval\.md\)$/m);
});

test('a follow-up takes the re-plan limit the run it follows started with', () => {
  const prior = stage({ request: lf('launch') });
  assert.equal(approve(prior, hashOf(init(prior)), { evidence: '--replans=1 go' }).status, 0);
  const after = followUp(prior, []);
  const result = init(after);
  assert.equal(result.status, 0, result.err);
  assert.equal(planRow(after).plan.auto, 1);
  assert.match(result.out, new RegExp(`^Re-plans: 1 \\(--replans=1 carried from ${escaped(slashed(prior.dir))}\\)$`, 'm'));
});

test('a re-planned run whose ledger is of an earlier form is counted as unmatched and does not stop a new plan of its todolist', () => {
  const old = stage({});
  assert.equal(approve(old, hashOf(init(old))).status, 0);
  const rows = rowsOf(old).map((row) => (row.record === 'claim' && row.kind === 'start' ? { ...row, data: { ...row.data, flags: undefined } } : row));
  rows.push({ record: 'claim', kind: 'replan', keys: ['r0'], id: 'old-replan', data: { at: Date.now(), cause: { interrupt: 'user message: change it' } } });
  fs.writeFileSync(ledgerOf(old), rows.map((row) => JSON.stringify(row)).join('\n') + '\n');
  const fresh = stage({ at: path.join(path.dirname(old.dir), 'fresh') });
  const result = init(fresh);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^Unmatched runs: 1$/m);
});
NODE
