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
const { spawnSync, spawn } = require('node:child_process');

const scriptsDir = process.env.MO_SCRIPTS_DIR;
const state = require(path.join(scriptsDir, 'run_state.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'plan-ops-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');

function stage(doc = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'), override = {}, at = undefined) {
  const dir = at ?? path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const input = {
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'] },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
    ...override,
  };
  return { dir, file, input };
}

function cli(scripts, args) {
  const done = spawnSync(process.execPath, [path.join(scripts, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '' } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const PI_SELECTION = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' };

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

function bound(input) {
  const needsDefault = input.selections === undefined && input.turns.some((turn) => turn.mode !== null && turn.selection === undefined);
  const given = input.host === undefined ? undefined : (input.host.harness !== 'pi' || 'environment' in input.host ? input.host : { ...input.host, environment: ENV_ABSENT });
  return {
    host: { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT },
    ...(needsDefault ? { selections: { pro: PI_SELECTION } } : {}),
    route: ROUTE,
    agents: agentRecords(input.turns, input.host ?? { harness: 'pi', agent: 'general-purpose' }),
    ...input,
    ...(given === undefined ? {} : { host: given }),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro', effort: 'effort' in turn ? turn.effort : 'pro' })),
  };
}

function init(staged, scripts = scriptsDir, input = staged.input) {
  const inputFile = path.join(staged.dir, 'init-input.json');
  if ((input.flags ?? []).length > 0 && !fs.existsSync(path.join(staged.dir, 'request.md'))) fs.writeFileSync(path.join(staged.dir, 'request.md'), lf(`launch ${input.flags.join(' ')}`));
  fs.writeFileSync(inputFile, JSON.stringify(bound(input)));
  return cli(scripts, ['init', '--run', staged.dir, '--input', inputFile]);
}

const ledgerOf = (staged) => path.join(staged.dir, 'ledger.jsonl');
const hashOf = (result) => /hash=([0-9a-f]{64})/.exec(result.out)[1];

function evidenceOf(dir, plan, kind) {
  if (kind !== 'auto-invocation') return 'user message: run plan r0';
  const lines = fs.readFileSync(path.join(dir, `${plan}-table.md`), 'utf8').split('\n');
  return lines.find((line) => line.startsWith('Continues:')) ?? lines.find((line) => line.startsWith('Start:'));
}

function approve(staged, hash, scripts = scriptsDir, extra = {}) {
  const args = { kind: 'user-plan', ...extra };
  if (args.kind === 'user-plan') fs.writeFileSync(path.join(staged.dir, 'approval.md'), extra.evidence ?? evidenceOf(staged.dir, 'r0', args.kind));
  return cli(scripts, ['approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', args.kind]);
}

function refused(result, pattern, label) {
  assert.equal(result.status, 1, `${label}: expected a refusal, got ${result.status}: ${result.out}${result.err}`);
  assert.match(result.err, pattern, label);
}

test('init records the plan with its hash, the source table and nothing else started', () => {
  const staged = stage();
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const entries = state.readRecords(ledgerOf(staged));
  assert.deepEqual(entries.map((entry) => entry.record.record), ['plan']);
  const plan = entries[0].record;
  assert.equal(plan.hash, hashOf(result));
  assert.equal(plan.hash, state.planHash(plan.plan));
  assert.equal(plan.plan.items.length, 3);
  assert.equal(plan.plan.turns[1].inputs[0], '01');
  assert.equal(fs.existsSync(path.join(staged.dir, 'r0-task-sources.json')), true);
});

test('a second init in the same run directory is refused and the ledger is unchanged', () => {
  const staged = stage();
  init(staged);
  const before = fs.readFileSync(ledgerOf(staged), 'utf8');
  refused(init(staged), /already holds a plan/, 'second init');
  assert.equal(fs.readFileSync(ledgerOf(staged), 'utf8'), before);
});

const badPlans = [
  ['a duplicate turn key', (i) => { i.turns.push({ ...i.turns[0] }); }, /turn key 01 appears twice/],
  ['a turn whose mode differs from its item', (i) => { i.turns[2].mode = 'execute'; }, /turn 03 has mode execute, but item 3 is review-dev/],
  ['a split item without parts', (i) => { i.items[1].turns = ['02', '04']; i.turns.push({ key: '04', mode: 'execute', inputs: ['02'] }); }, /split across turns, so each of its turns needs a part/],
  ['a split item with one part twice', (i) => { i.items[1].turns = ['02', '04']; i.turns[1].part = 'a'; i.turns.push({ key: '04', mode: 'execute', part: 'a', inputs: ['02'] }); }, /same part/],
];
for (const [label, mutate, pattern] of badPlans) {
  test(`init refuses ${label} and writes no ledger`, () => {
    const staged = stage();
    mutate(staged.input);
    refused(init(staged), pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false, 'a refused plan must leave no history');
  });
}

test('an auto mark on another item does not make this item auto', () => {
  const staged = stage(lf('# Plan', '1. auto-survey the layout', '2. implement the fix', '3. review the change'));
  staged.input.items[0].mode = 'auto-survey';
  staged.input.turns[0].mode = 'auto-survey';
  staged.input.items[1].mode = 'auto-execute';
  staged.input.turns[1].mode = 'auto-execute';
  refused(init(staged), /item 2 is auto-execute/, 'authority carried from item 1 to item 2');
});

test('approve starts the plan once and records the approval', () => {
  const staged = stage();
  const hash = hashOf(init(staged));
  const result = approve(staged, hash);
  assert.equal(result.status, 0, result.err);
  const replayed = state.replay(state.readRecords(ledgerOf(staged)));
  assert.equal(state.holds(replayed, 'start', 'r0'), true);
  const row = state.readRecords(ledgerOf(staged)).map((entry) => entry.record).find((record) => record.record === 'claim');
  assert.deepEqual({ ...row.data, at: typeof row.data.at }, { approval: 'user-plan', evidence: 'user message: run plan r0', hash, session: null, at: 'number', until: null, released: [], flags: [] });
});

test('a second approve of the same plan is refused for a human and adds no claim', () => {
  const staged = stage();
  const hash = hashOf(init(staged));
  approve(staged, hash);
  const before = fs.readFileSync(ledgerOf(staged), 'utf8');
  refused(approve(staged, hash), /needs-human: plan r0 was already started/, 'second approve');
  assert.equal(fs.readFileSync(ledgerOf(staged), 'utf8'), before);
});

test('approve refuses a hash other than the presented plan', () => {
  const staged = stage();
  hashOf(init(staged));
  refused(approve(staged, '0'.repeat(64)), /approve the plan that was presented/, 'wrong hash');
  assert.equal(state.readRecords(ledgerOf(staged)).length, 1);
});

test('approve refuses a source edited after init and a plan record altered after init', () => {
  const edited = stage();
  const hash = hashOf(init(edited));
  fs.appendFileSync(edited.file, '4. one more step\n');
  refused(approve(edited, hash), /source of plan r0 changed since init/, 'edited source');
  const tampered = stage();
  const tamperedHash = hashOf(init(tampered));
  const entries = state.readRecords(ledgerOf(tampered)).map((entry) => entry.record);
  entries[0].plan.turns[1].mode = 'survey';
  fs.writeFileSync(ledgerOf(tampered), entries.map((record) => JSON.stringify(record)).join('\n') + '\n');
  refused(approve(tampered, tamperedHash), /altered after init/, 'altered plan');
});

test('approve refuses a steps.md plan whose document changed since init, and starts one whose document did not', () => {
  const steps = lf('# S', '1. survey a (from: 1)', '2. review b (from: 2) (split: capacity)', '   split-reason: reads other files');
  const items = [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }];
  const turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];
  const edited = stageSteps(lf('# Plan', '1. survey a', '2. review b'), steps, items, turns);
  const hash = hashOf(init(edited));
  fs.appendFileSync(edited.input.source.from.file, '3. one more step\n');
  refused(approve(edited, hash), /document plan r0's steps were written from changed since init/, 'edited document');
  const kept = stageSteps(lf('# Plan', '1. survey a', '2. review b'), steps, items, turns);
  assert.equal(approve(kept, hashOf(init(kept))).status, 0);
});

test('six approvals started at once record exactly one start', async () => {
  const staged = stage();
  const hash = hashOf(init(staged));
  fs.writeFileSync(path.join(staged.dir, 'approval.md'), 'user message: go');
  const results = await Promise.all(Array.from({ length: 6 }, () => new Promise((resolve) => {
    const child = spawn(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), 'approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan'], { stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    child.stdout.on('data', (chunk) => { out += chunk; });
    child.on('close', (code) => resolve({ code, out }));
  })));
  assert.equal(results.filter((result) => result.code === 0 && result.out.startsWith('OK approve')).length, 1, JSON.stringify(results));
  const valid = state.replay(state.readRecords(ledgerOf(staged))).valid;
  assert.equal(valid.size, 1, 'exactly one start claim is valid in the replayed ledger');
});

function stageSteps(original, steps, items, turns) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const docFile = path.join(dir, 'document.md');
  const stepsFile = path.join(dir, 'steps.md');
  fs.writeFileSync(docFile, original);
  fs.writeFileSync(stepsFile, steps);
  const input = {
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(docFile), heading_line: 1 } },
    items, turns,
  };
  return { dir, input };
}

const autoDoc = lf('# Plan', '1. auto-execute fix a', '2. review b');
const twoSteps = lf('# S', '1. fix a (from: 1)', '2. review b (from: 2) (split: capacity)', '   split-reason: reads other files');
const twoTurns = [{ key: '01', mode: 'auto-execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];
const twoItems = [{ mode: 'auto-execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }];

test('a step cannot take an auto mode from another document item than the one it comes from', () => {
  const staged = stageSteps(autoDoc, twoSteps, [twoItems[0], { mode: 'auto-execute', turns: ['02'] }], [twoTurns[0], { ...twoTurns[1], mode: 'auto-execute' }]);
  refused(init(staged), /item 2 is auto-execute, but the document carries no auto-execute mark for it/, 'auto mode moved to item 2');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('a document mark that no step carries is a warning in the table and stops an automatic start', () => {
  const doc = lf('# Plan', '1. fix a (model: opus)', '2. review b');
  const items = [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }];
  const turns = [{ key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];
  const tail = ['2. review b (split: capacity)', '   split-reason: reads other files'];
  const dropped = stageSteps(doc, lf('# S', '1. fix a', ...tail), items, turns);
  dropped.input.flags = ['--auto=0'];
  const result = init(dropped);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^Warning: .*document item 1: \(model: opus\).*--auto cannot start this plan$/m);
  refused(approve(dropped, hashOf(result), scriptsDir, { kind: 'auto-invocation' }), /needs-human: .*\(model: opus\)/, 'automatic start');
  assert.equal(approve(dropped, hashOf(result)).status, 0);
  const kept = stageSteps(doc, lf('# S', '1. fix a (model: opus)', ...tail), items, turns);
  kept.input.flags = ['--auto=0'];
  const keptResult = init(kept);
  assert.equal(keptResult.status, 0, keptResult.err);
  assert.doesNotMatch(keptResult.out, /model: opus\).*--auto cannot start/);
  assert.equal(approve(kept, hashOf(keptResult), scriptsDir, { kind: 'auto-invocation' }).status, 0);
});

test('merging dev rows keeps each workflow mark and warns only for a missing row', () => {
  const doc = lf('# Plan', '1. Fix (workflow-step: implement)', '2. Test (workflow-step: integration-test)');
  for (const merged of [true, false]) {
    const ids = merged ? 'implement, integration-test' : 'implement';
    const staged = stageSteps(doc, lf('# S', `1. Fix and test (workflow-step: ${ids}) (from: 1, 2)`),
      [{ mode: 'execute', turns: ['01'] }], [{ key: '01', mode: 'execute' }]);
    staged.input.workflowSpec = path.join(scriptsDir, '..', 'workflows', 'dev.md');
    const result = init(staged);
    assert.equal(result.status, 0, result.err);
    if (merged) assert.doesNotMatch(result.out, /no step carries/);
    else assert.match(result.out, /no step carries \(document item 2: \(workflow-step: integration-test\)\)/);
  }
});

test('an auto item whose step names no origin is refused', () => {
  const staged = stageSteps(autoDoc, lf('# S', '1. fix a', '2. review b (split: capacity)', '   split-reason: reads other files'), twoItems, twoTurns);
  refused(init(staged), /item 1 is auto-execute, but the document carries no auto-execute mark for it/, 'no origin');
});

test('a step merging an auto item with a plain one is refused whatever mode it runs in', () => {
  const merged = stageSteps(autoDoc, lf('# S', '1. fix a and review b (from: 1, 2)'), [{ mode: 'execute', turns: ['01'] }], [{ key: '01', mode: 'execute', inputs: [] }]);
  refused(init(merged), /item 1 merges document items with different auto modes/, 'merged auto and plain');
});

test('init prints the plan table and keeps the same table beside the ledger', () => {
  const staged = stage(undefined, { gates: [{ target: '02', basis: 'implement the fix', holds: ['03'] }] });
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const [first, ...rest] = result.out.split('\n');
  assert.match(first, /^OK init plan=r0 hash=[0-9a-f]{64}/);
  const table = rest.join('\n');
  assert.equal(fs.readFileSync(path.join(staged.dir, 'r0-table.md'), 'utf8'), table);
  assert.match(table, new RegExp(`Plan r0 \\(hash ${hashOf(result)}\\)`));
  assert.match(table, /\| 2: implement the fix \| 02 \| execute \| .* \| 02-execute\.md \| gate: holds 03 \|/);
  assert.match(table, /\| 3: review the change \| 03 \| review-dev \| .* \| 03-review-dev\.md \| held by the gate on 02 \|/);
  assert.match(table, /Same todolist: none/);
});

const sameDir = (staged, name) => path.join(path.dirname(staged.dir), name);

test('an approved run of the same todolist is shown in the table of a later plan and does not stop it', () => {
  const first = stage();
  approve(first, hashOf(init(first)));
  const second = stage(undefined, {}, sameDir(first, 'run2'));
  const result = init(second);
  assert.match(result.out, new RegExp(`Same todolist: ${slashed(first.dir).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
  assert.equal(approve(second, hashOf(result)).status, 0);
});

test('a run of the same todolist started after the plan was presented stops the approval for a human', () => {
  const first = stage();
  const firstHash = hashOf(init(first));
  const second = stage(undefined, {}, sameDir(first, 'run2'));
  const secondHash = hashOf(init(second));
  approve(first, firstHash);
  refused(approve(second, secondHash), /needs-human: .*started this todolist after plan r0 was presented/, 'started after presenting');
  assert.equal(state.readRecords(ledgerOf(second)).length, 1);
});

test('runs that cannot be compared are counted once and runs with nothing in them are not', () => {
  const first = stage();
  const parent = path.dirname(first.dir);
  fs.mkdirSync(path.join(parent, 'old-run'));
  fs.writeFileSync(path.join(parent, 'old-run', 'index.md'), '# Run index\n');
  fs.mkdirSync(path.join(parent, 'broken-run'));
  fs.writeFileSync(path.join(parent, 'broken-run', 'ledger.jsonl'), '{not json}\n');
  fs.mkdirSync(path.join(parent, 'reserved-run'));
  const result = init(first);
  assert.match(result.out, /Unmatched runs: 2/);
  assert.equal(approve(first, hashOf(result)).status, 0);
});

test('an automatic start stops for a human when the todolist already has a started run, shown or not', () => {
  const first = stage();
  approve(first, hashOf(init(first)));
  const second = stage(undefined, { flags: ['--auto'] }, sameDir(first, 'run2'));
  const hash = hashOf(init(second));
  refused(approve(second, hash, scriptsDir, { kind: 'auto-invocation' }), /needs-human: .*already has a started run/, 'automatic start');
});

test('an automatic start needs a plan launched with --auto', () => {
  const plain = stage();
  refused(approve(plain, hashOf(init(plain)), scriptsDir, { kind: 'auto-invocation' }), /not launched with --auto/, 'automatic start without --auto');
  assert.equal(state.readRecords(ledgerOf(plain)).length, 1);
  const zero = stage(undefined, { flags: ['--auto=0'] });
  assert.equal(approve(zero, hashOf(init(zero)), scriptsDir, { kind: 'auto-invocation' }).status, 0);
});

const parallelItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02', '04'] }, { mode: 'review-dev', turns: ['03'] }];
const parallelTurns = [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'], part: 'a' },
  { key: '04', mode: 'execute', inputs: ['01'], part: 'b' },
  { key: '03', mode: 'review-dev', inputs: ['02', '04'] },
];

const badGroups = [
  ['a turn left out of the groups', [['01'], ['02', '04']], /turn 03 is in no group/],
  ['an input in the same group', [['01', '02'], ['04'], ['03']], /turn 02 takes input 01 from the same or a later group/],
  ['a turn in two groups', [['01'], ['02', '04'], ['04'], ['03']], /turn 04 is in two groups/],
];
for (const [label, groups, pattern] of badGroups) {
  test(`init refuses ${label}`, () => {
    const staged = stage(undefined, { items: parallelItems, turns: parallelTurns, groups });
    refused(init(staged), pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}

test('turns listed before an input they need are refused when no groups are given', () => {
  const staged = stage(undefined, { turns: [
    { key: '01', mode: 'survey', inputs: [] },
    { key: '03', mode: 'review-dev', inputs: ['02'] },
    { key: '02', mode: 'execute', inputs: ['01'] },
  ] });
  refused(init(staged), /turn 03 takes input 02 from the same or a later group/, 'out of order');
});

test('a gate must hold turns that run in a later group than its target', () => {
  const staged = stage(undefined, {
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
    groups: [['01'], ['02', '03']], gates: [{ target: '02', basis: 'implement the fix', holds: ['03'] }],
  });
  refused(init(staged), /holds turn 03, which runs in the same or an earlier group/, 'gate within a group');
});

test('a document of interactive steps only makes a plan with no turn: the table shows them not run, and the started run is done', () => {
  const staged = stage(lf('# Plan', 'Common to every step:', 'follow pj: alpha', '1. discuss the options with the user', '2. explain the result'), { items: [{ mode: 'discuss', turns: [] }, { mode: 'explain', turns: [] }], turns: [] });
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /turns=0/);
  assert.match(result.out, /discuss \/ not run/);
  assert.match(result.out, /^No turn runs: /m);
  assert.equal(approve(staged, hashOf(result)).status, 0);
  assert.match(cli(scriptsDir, ['next', '--run', staged.dir]).out, /action=done/);
});

test('a bare project tag or a Project rules line in the text a turn will get is refused at init, but not inside backticks or in an interactive step', () => {
  const bad = [
    ['a continuation line', lf('# Plan', '1. survey the layout', '   note the pj: alpha conventions', '2. implement the fix', '3. review the change'), /item 1:2: bare project tag/],
    ['a Project rules line', lf('# Plan', '1. survey the layout', '2. implement the fix', '   Project rules: keep it short', '3. review the change'), /item 2:2: project rules block/],
    ['the common block', lf('# Plan', 'Common to every step:', 'follow pj: alpha', '1. survey the layout', '2. implement the fix', '3. review the change'), /common:1: bare project tag/],
  ];
  for (const [label, doc, pattern] of bad) {
    const staged = stage(doc);
    refused(init(staged), pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false, `${label}: a refused plan leaves no history`);
  }
  const parted = stage();
  parted.input.turns[1].part = 'the pj: alpha half';
  refused(init(parted), /turn 02 part:1: bare project tag/, 'a part');
  const quoted = stage(lf('# Plan', '1. survey the layout', '   note the `pj: alpha` conventions', '2. implement the fix', '3. review the change'));
  assert.equal(init(quoted).status, 0, 'a tag in backticks is quoted');
  const asked = stage(lf('# Plan', '1. discuss pj: alpha with the user', '2. implement the fix'), {
    items: [{ mode: 'discuss', turns: [] }, { mode: 'execute', turns: ['01'] }], turns: [{ key: '01', mode: 'execute', inputs: [] }],
  });
  assert.equal(init(asked).status, 0, 'an interactive step is never sent');
});

function makeWorkspace(withRules = false) {
  const ws = path.join(root, `ws${++counter}`);
  fs.mkdirSync(path.join(ws, '_projects', '_state'), { recursive: true });
  fs.mkdirSync(path.join(ws, '_projects', 'proj'), { recursive: true });
  fs.writeFileSync(path.join(ws, '_projects', 'proj', 'index.md'), '# proj\n');
  if (withRules) fs.writeFileSync(path.join(ws, '_projects', 'proj', 'rules.md'), '# rules\n');
  return ws;
}

const withProject = (ws, name = 'proj') => ({ ws, turns: [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'], project: name },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
] });

test('an unknown project and a project with no workspace are refused and leave no history', () => {
  const unknown = stage(undefined, withProject(slashed(makeWorkspace()), 'nope'));
  refused(init(unknown), /no-project nope/, 'unknown project');
  assert.equal(fs.existsSync(ledgerOf(unknown)), false);
  const noWs = stage(undefined, { turns: withProject('x').turns });
  assert.equal(init(noWs).status, 64);
  assert.equal(fs.existsSync(ledgerOf(noWs)), false);
});

const { deliverablePath } = require(path.join(scriptsDir, 'turn_call.js'));
const STOPPED = lf('# Report', '', '## Decision request', '**Question**: which survey?', '**Options**: A, B', '**Impact on remaining steps**: changes them', '**Work state**: stopped');
const DONE = lf('# Report', 'done', '', '## Verification', 'ran it');
const SPLIT = (text, from) => [`${text} (from: ${from}) (split: capacity)`, '   split-reason: reads other files'];

const handedActions = new Map();

function handedAction(out) {
  const lines = out.trimEnd().split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at === -1 ? undefined : JSON.parse(lines[at + 1]);
}

function unread(staged, action) {
  assert.notEqual(action == null ? null : action.action, 'read', `next returned a read: ${JSON.stringify(action)}`);
  return action;
}

function nextOf(staged) {
  if (handedActions.has(staged.dir)) {
    const action = handedActions.get(staged.dir);
    handedActions.delete(staged.dir);
    return unread(staged, action);
  }
  const result = cli(scriptsDir, ['next', '--run', staged.dir]);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return unread(staged, JSON.parse(result.out.trim().split('\n')[1]));
}

function recordOf(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  const result = cli(scriptsDir, ['record', '--run', staged.dir, '--input', file]);
  const handed = result.status === 0 ? handedAction(result.out) : undefined;
  if (handed === undefined) handedActions.delete(staged.dir);
  else handedActions.set(staged.dir, handed);
  return result;
}

function recorded(staged, body) {
  const result = recordOf(staged, body);
  const label = Array.isArray(body) ? body.map((row) => row.kind).join('+') : body.kind;
  assert.equal(result.status, 0, `record ${label} failed: ${result.err}`);
  return result;
}

function answerCall(staged, entry, status, body) {
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode.replace(/^auto-/, '') });
  fs.writeFileSync(file, body);
  recorded(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}-${counter}` });
  recorded(staged, { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: ${status}; file: ${slashed(file)}`) });
}

function acceptNext(staged) {
  const action = nextOf(staged);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  for (const entry of action.calls) {
    answerCall(staged, entry, 'ok', DONE);
    recorded(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' });
  }
  return action;
}

function askToReplan(staged) {
  const action = nextOf(staged);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  const [entry] = action.calls;
  answerCall(staged, entry, 'needs-decision', STOPPED);
  recorded(staged, { kind: 'decision', attempt: entry.attempt, answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  const replan = nextOf(staged);
  assert.equal(replan.action, 'replan', JSON.stringify(replan));
  return replan;
}

function started(override = {}, kind = 'user-plan') {
  const staged = stage(undefined, override);
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.equal(approve(staged, hashOf(result), scriptsDir, { kind }).status, 0);
  return staged;
}

const CONTINUED_STEPS = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3));

function stageContinue(prior, { steps = CONTINUED_STEPS, items, turns, gates, root = prior.file, extra = {} } = {}) {
  const dir = sameDir(prior, `next${++counter}`);
  fs.mkdirSync(dir, { recursive: true });
  const stepsFile = path.join(dir, 'steps.md');
  fs.writeFileSync(stepsFile, steps);
  const input = {
    plan: 'r1', approvalRef: 'ap2',
    source: { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(root), heading_line: 1 } },
    items: items ?? [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: turns ?? [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'] },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
    continues: slashed(prior.dir),
    ...extra,
  };
  if (gates !== undefined) input.gates = gates;
  return { dir, file: root, input };
}

function approveAs(staged, hash, plan, kind) {
  if (kind === 'user-plan') fs.writeFileSync(path.join(staged.dir, 'approval.md'), 'user message: go on');
  return cli(scriptsDir, ['approve', '--run', staged.dir, '--plan', plan, '--hash', hash, '--kind', kind]);
}
const continueClaims = (staged) => state.readRecords(ledgerOf(staged)).map((entry) => entry.record).filter((row) => row.record === 'claim' && row.kind === 'continue');

test('a plan that continues a re-planned run claims the continuation once and fixes where it came from', () => {
  const prior = started({ flags: ['--auto'] });
  askToReplan(prior);
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, new RegExp(`Continues: ${slashed(prior.dir).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
  const plan = state.readRecords(ledgerOf(next))[0].record.plan;
  assert.equal(plan.auto, 2, 'the --auto setting comes from the run it continues');
  assert.deepEqual({ ...plan.continues, gates: undefined }, { run: slashed(prior.dir), plan: 'r0', chain: [slashed(prior.dir)], used: 1, granted: true, stopped: false, until: null, outside: [], gates: undefined, ambiguous: [], grounds: [], carried: [] });
  assert.equal(continueClaims(prior).length, 1);
  const again = stageContinue(prior);
  refused(init(again), /already continued/, 'a second continuation');
  assert.equal(fs.existsSync(ledgerOf(again)), false);
});

test('in a continuing plan, a mark of a document item a step comes from that no step carries stops an automatic start', () => {
  const replanned = () => {
    const prior = stage(lf('# Plan', '1. survey the layout', '2. implement the fix (model: opus)', '3. review the change'), { flags: ['--auto'] });
    assert.equal(approve(prior, hashOf(init(prior))).status, 0);
    askToReplan(prior);
    return prior;
  };
  const dropped = stageContinue(replanned());
  const result = init(dropped);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^Warning: .*document item 2: \(model: opus\).*--auto cannot start this plan$/m);
  refused(approveAs(dropped, hashOf(result), 'r1', 'auto-invocation'), /needs-human: .*\(model: opus\)/, 'automatic start of a continuation that dropped a mark');
  const keptSteps = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix (model: opus)', 2), ...SPLIT('3. review the change', 3));
  const kept = stageContinue(replanned(), { steps: keptSteps });
  const keptResult = init(kept);
  assert.equal(keptResult.status, 0, keptResult.err);
  assert.doesNotMatch(keptResult.out, /model: opus\).*--auto cannot start/);
  assert.equal(approveAs(kept, hashOf(keptResult), 'r1', 'auto-invocation').status, 0);
});

test('init refuses a mode outside the vocabulary, implement included, before any plan is written', () => {
  for (const mode of ['implement', 'bogus-mode', 'auto-review-dev']) {
    const staged = stage(undefined, {
      items: [{ mode: 'survey', turns: ['01'] }, { mode, turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
      turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode, inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
    });
    const result = init(staged);
    assert.equal(result.status, 64, `${mode}: ${result.err}`);
    assert.match(result.err, new RegExp(`mode ${mode}`), mode);
    assert.equal(fs.existsSync(ledgerOf(staged)), false, mode);
  }
  const asking = stage(lf('# Plan', '1. survey the layout', '2. ask which store', '3. review the change'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'ask', turns: [] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
  });
  assert.equal(init(asking).status, 0, 'an interactive item is a mode of the vocabulary');
});

test('a plan that continues a run re-planned for a changed resolution names the change and is never started by --auto', () => {
  const prior = started({ flags: ['--auto'] });
  const action = nextOf(prior);
  recorded(prior, { kind: 'observation', attempt: action.calls[0].attempt, what: 'launch-refused', reason: 'stale', detail: 'resolution host-ref-x was replaced by host-ref-y' });
  assert.equal(nextOf(prior).action, 'replan');
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const continues = state.readRecords(ledgerOf(next))[0].record.plan.continues;
  assert.equal(continues.granted, false);
  assert.equal(continues.used, 0);
  assert.equal(continues.ambiguous.length, 1);
  assert.match(continues.ambiguous[0], /resolution of attempt 01#1 changed after the run it continues was approved: resolution host-ref-x was replaced by host-ref-y/);
  assert.match(result.out, /Warning: the resolution of attempt 01#1 changed/);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /was not granted an automatic start/, 'automatic start of a plan after a stale launch');
});

const CHANGED_NOTE = /document changed since the run it continues was planned/;

test('a continuation of a changed document is presented with a warning and never started unapproved', () => {
  const prior = started({ flags: ['--auto'] });
  askToReplan(prior);
  fs.appendFileSync(prior.file, '4. one more step\n');
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const continues = state.readRecords(ledgerOf(next))[0].record.plan.continues;
  assert.equal(continues.ambiguous.length, 1);
  assert.match(continues.ambiguous[0], CHANGED_NOTE);
  assert.match(result.out, /Warning: .*document changed/);
  assert.equal(continues.granted, true, 'the grant is the earlier run\'s, and the ambiguity alone holds the start back');
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start after the document changed');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

test('a launch that continues nothing is refused while a re-plan of the same todolist is not continued', () => {
  const prior = started();
  askToReplan(prior);
  const fresh = stage(undefined, {}, sameDir(prior, `fresh${++counter}`));
  refused(init(fresh), new RegExp(`re-planned and not continued: ${slashed(prior.dir).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`), 'fresh launch');
  assert.equal(init(stageContinue(prior)).status, 0, 'the continuation is presented and never approved');
  const after = stage(undefined, {}, sameDir(prior, `fresh${++counter}`));
  assert.equal(init(after).status, 0, 'the known-issue workaround: a continued run no longer stops a fresh launch');
});

test('automatic re-plans are counted along the chain: --auto=1 lets the first go and stops the second', () => {
  const first = started({ flags: ['--auto=1'] }, 'auto-invocation');
  assert.deepEqual(askToReplan(first).auto, { limit: 1, used: 0, granted: true });
  const second = stageContinue(first);
  assert.equal(approveAs(second, hashOf(init(second)), 'r1', 'auto-invocation').status, 0);
  assert.deepEqual(askToReplan(second).auto, { limit: 1, used: 1, granted: false });
  const third = stageContinue(second, { extra: { plan: 'r2' } });
  const result = init(third);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(state.readRecords(ledgerOf(third))[0].record.plan.continues.chain, [slashed(first.dir), slashed(second.dir)]);
  refused(approveAs(third, hashOf(result), 'r2', 'auto-invocation'), /was not granted/, 'second automatic re-plan under --auto=1');
});

const taskText = (...steps) => lf('# Task', '', '## Next Steps', '', ...steps.map((text, index) => `${index + 1}. ${text}`), '', '<!-- @log:begin -->', '<!-- @log:end -->');
const THREE_STEPS = ['survey the layout', 'implement the fix', 'review the change'];
const NEXT_STEPS_LINE = 3;

function stageTask(taskFile, { at, mode = 'direct', extra = false } = {}) {
  const dir = at ?? path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const input = {
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'taskflow-next-steps', file: slashed(taskFile) },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
  };
  if (extra && mode === 'direct') {
    input.items.push({ mode: 'review-dev', turns: ['04'] });
    input.turns.push({ key: '04', mode: 'review-dev', inputs: ['02'] });
  }
  if (mode === 'steps') {
    const stepsFile = path.join(dir, 'steps.md');
    fs.writeFileSync(stepsFile, lf('# Steps', '1. survey the layout (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3)));
    input.source = { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(taskFile), heading_line: NEXT_STEPS_LINE, taskflow: true } };
  }
  return { dir, file: taskFile, input };
}

function taskFileOf(...steps) {
  const file = path.join(root, `task${++counter}.md`);
  fs.writeFileSync(file, taskText(...(steps.length === 0 ? THREE_STEPS : steps)));
  return file;
}

const escaped = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');

for (const mode of ['direct', 'steps']) {
  test(`a run of the same task is the same todolist after its Next Steps changed (${mode})`, () => {
    const task = taskFileOf();
    const first = stageTask(task, { mode });
    const firstResult = init(first);
    assert.equal(firstResult.status, 0, firstResult.err);
    assert.equal(approve(first, hashOf(firstResult)).status, 0);
    fs.writeFileSync(task, taskText(...THREE_STEPS, 'write the notes'));
    const second = stageTask(task, { mode, at: sameDir(first, 'run2'), extra: true });
    const result = init(second);
    assert.equal(result.status, 0, result.err);
    assert.match(result.out, new RegExp(`Same todolist: ${escaped(slashed(first.dir))}`));
  });
}

test('a task run is continued only by a plan that names a task, and a document run only by one that names that document', () => {
  const task = taskFileOf();
  const prior = stageTask(task, { mode: 'steps' });
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  askToReplan(prior);
  const plain = stageTask(task, { mode: 'steps', at: sameDir(prior, 'run2') });
  plain.input.source.from = { file: plain.input.source.from.file, heading_line: NEXT_STEPS_LINE };
  plain.input.continues = slashed(prior.dir);
  plain.input.plan = 'r1';
  refused(init(plain), /continuing plan .* the task file of the run it continues/, 'a document source continuing a task run');
  const documentRun = started();
  askToReplan(documentRun);
  const named = stageContinue(documentRun);
  named.input.source.from.taskflow = true;
  refused(init(named), /the task file has no usable Next Steps/, 'a task source continuing a document run');
});

const HELD = { gates: [{ target: '02', basis: 'implement the fix', holds: ['03'] }] };

test('an unresolved gate must be carried by a gate that holds every turn carrying the held work', () => {
  const prior = started(HELD);
  askToReplan(prior);
  refused(init(stageContinue(prior)), /leaves the gate 02 unresolved/, 'gate dropped');
  refused(init(stageContinue(prior, { gates: [{ target: '02', basis: 'implement the fix', holds: ['03'], carries: '09' }] })), /carries 09, which is no unresolved gate/, 'unknown gate');
  const four = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), ...SPLIT('4. write the notes', 3));
  const fourItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }];
  const fourTurns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['02'] }];
  const partial = stageContinue(prior, { steps: four, items: fourItems, turns: fourTurns, gates: [{ target: '02', basis: 'implement the fix', holds: ['04'], carries: '02' }] });
  partial.input.groups = [['01'], ['02'], ['03', '04']];
  refused(init(partial), /turn 03 carries the work of turn 03, which gate 02 held/, 'held work outside the carried gate');
  const carried = stageContinue(prior, { gates: [{ target: '02', basis: 'implement the fix', holds: ['03'], carries: '02' }] });
  const result = init(carried);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(state.readRecords(ledgerOf(carried))[0].record.plan.continues.ambiguous, []);
});

const SPLIT_ORIGIN = lf('# Steps', '1. survey the layout (from: 1)', ...SPLIT('2. design the fix', 2), '3. implement the fix (from: 2) (split: approval)', '   split-reason: "implement the fix"', ...SPLIT('4. review the change', 3));
const splitItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }];
const splitTurns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }, { key: '03', mode: 'execute', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['03'] }];

test('a review, a gate and an implementation split from one item, sent back, never continue unapproved', () => {
  const prior = stageSteps(lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'), SPLIT_ORIGIN, splitItems, splitTurns);
  prior.input.gates = [{ target: '02', basis: 'implement the fix', holds: ['03'] }];
  prior.input.flags = ['--auto'];
  prior.file = path.join(prior.dir, 'document.md');
  const presented = init(prior);
  assert.equal(presented.status, 0, presented.err);
  assert.equal(approve(prior, hashOf(presented), scriptsDir, { kind: 'auto-invocation' }).status, 0);
  acceptNext(prior);
  acceptNext(prior);
  assert.equal(nextOf(prior).action, 'gate-question');
  recorded(prior, { kind: 'answer', gate: '02', answer: 'reject', evidence: 'user message: redo the design' });
  assert.equal(nextOf(prior).action, 'replan');
  const redo = lf('# Steps', '1. redesign the fix (from: 2)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3));
  const next = stageContinue(prior, {
    steps: redo,
    items: [{ mode: 'review-dev', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'review-dev', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
    gates: [{ target: '01', basis: 'redesign the fix', holds: ['02'], carries: '02' }],
  });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(state.readRecords(ledgerOf(next))[0].record.plan.continues.ambiguous.length > 0, true);
  assert.match(result.out, /Warning: /);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start of an ambiguous continuation');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

test('a carried gate whose target finished in the earlier run asks its question before the held turn', () => {
  const doc = lf('# Plan', '1. survey a', '2. survey b', '3. review both');
  const prior = stage(doc, {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'survey', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['01', '02'] }],
    groups: [['01', '02'], ['03']],
    gates: [{ target: '02', basis: 'survey b', holds: ['03'] }],
  });
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  const action = nextOf(prior);
  const [asker, done] = action.calls;
  answerCall(prior, asker, 'needs-decision', STOPPED);
  recorded(prior, { kind: 'decision', attempt: asker.attempt, answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  answerCall(prior, done, 'ok', DONE);
  recorded(prior, { kind: 'judgement', attempt: done.attempt, accept: true, reason: 'meets the item' });
  const replan = nextOf(prior);
  assert.deepEqual(replan.remaining.gates.map((entry) => [entry.id, entry.state]), [['02', 'question']]);
  const next = stageContinue(prior, {
    steps: lf('# Steps', '1. survey c (from: 1)', ...SPLIT('2. review both', 3)),
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }],
    gates: [{ target: null, holds: ['02'], carries: '02' }],
  });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
  const question = nextOf(next);
  assert.equal(question.action, 'gate-question');
  assert.equal(question.gate.id, 'carried:02');
  assert.equal(question.gate.carried.outputs[0], slashed(deliverablePath(prior.dir, { key: '02', mode: 'survey' })));
  assert.equal(state.readRecords(ledgerOf(next)).some((row) => row.record.record === 'claim' && row.record.kind === 'attempt'), false);
  recorded(next, { kind: 'answer', gate: 'carried:02', answer: 'approve', evidence: 'user message: survey b is fine' });
  acceptNext(next);
  assert.deepEqual(nextOf(next).calls.map((entry) => entry.attempt), ['02#1']);
});

test('the held work cannot become the target of the gate that carries it', () => {
  const prior = started(HELD);
  askToReplan(prior);
  const swapped = stageContinue(prior, {
    steps: lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. review the change', 3), ...SPLIT('3. implement the fix', 2)),
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }, { key: '03', mode: 'execute', inputs: ['02'] }],
    gates: [{ target: '02', basis: 'implement the fix', holds: ['03'], carries: '02' }],
  });
  refused(init(swapped), /turn 02 carries the work of turn 03, which gate 02 held, but it is that gate's target/, 'held work as the target');
});

const THREE_ITEMS = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
const THREE_TURNS = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }];

function stageAdded(prior, { mark = '', mode = 'review-dev', first = '' } = {}) {
  return stageContinue(prior, {
    steps: lf('# Steps', `1. survey c instead (from: 1)${first}`, ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), `4. write the notes${mark} (split: capacity)`, '   split-reason: reads other files'),
    items: [...THREE_ITEMS, { mode, turns: ['04'] }],
    turns: [...THREE_TURNS, { key: '04', mode, inputs: ['02'] }],
  });
}

const continuesOf = (staged) => state.readRecords(ledgerOf(staged))[0].record.plan.continues;
const planOfRun = (staged) => state.readRecords(ledgerOf(staged))[0].record.plan;

const BASIS_ONLY_STEPS = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), '4. write the notes (basis: decision:01#1) (split: capacity)', '   split-reason: reads other files');

test('a continuing plan of a task may carry a step that names only the answer asking for it, and a first plan may not', () => {
  const task = taskFileOf();
  const prior = stageTask(task, { mode: 'steps' });
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  askToReplan(prior);
  const next = stageContinue(prior, {
    steps: BASIS_ONLY_STEPS,
    items: [...THREE_ITEMS, { mode: 'review-dev', turns: ['04'] }],
    turns: [...THREE_TURNS, { key: '04', mode: 'review-dev', inputs: ['02'] }],
  });
  next.input.source.from = { file: slashed(task), heading_line: NEXT_STEPS_LINE, taskflow: true };
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(planOfRun(next).items.map((row) => row.bases), [null, null, null, ['decision:01#1']]);
  assert.equal(planOfRun(next).items[3].origins, null);
  const firstTask = taskFileOf();
  const first = stageTask(firstTask, { mode: 'steps' });
  fs.writeFileSync(first.input.source.file, BASIS_ONLY_STEPS);
  first.input.items.push({ mode: 'review-dev', turns: ['04'] });
  first.input.turns.push({ key: '04', mode: 'review-dev', inputs: ['02'] });
  const refusedFirst = init(first);
  assert.equal(refusedFirst.status, 64, refusedFirst.out + refusedFirst.err);
  assert.match(refusedFirst.err, /step 4 names no item of the task's Next Steps/);
});

test('a step that adds work names the answer that asks for it, and the plan records that answer and starts unapproved', () => {
  const prior = started({ flags: ['--auto'] }, 'auto-invocation');
  askToReplan(prior);
  const next = stageAdded(prior, { mark: ' (basis: decision:01#1)' });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const plan = planOfRun(next);
  assert.deepEqual(plan.items.map((row) => row.bases), [null, null, null, ['decision:01#1']]);
  assert.equal(plan.items[3].origins, null);
  assert.deepEqual(plan.continues.ambiguous, []);
  assert.equal(plan.continues.grounds.length, 1);
  const [ground] = plan.continues.grounds;
  assert.deepEqual({ ...ground, evidence: undefined }, { item: 4, token: 'decision:01#1', kind: 'decision', by: 'human', answer: 'survey c instead', evidence: undefined });
  assert.equal(fs.existsSync(ground.evidence), true, 'the evidence of a decision is its record file');
  assert.match(result.out, /Basis: step 4 rests on decision:01#1 \(human: survey c instead/);
  assert.notEqual(state.planHash(plan), state.planHash({ ...plan, continues: { ...plan.continues, grounds: [] } }), 'the recorded answer is part of the hashed plan');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'auto-invocation').status, 0);
  const start = state.readRecords(ledgerOf(next)).map((entry) => entry.record).find((row) => row.record === 'claim' && row.kind === 'start');
  assert.equal(start.data.evidence, evidenceOf(next.dir, 'r1', 'auto-invocation'));
  assert.match(start.data.evidence, /^Continues: /);
});

test('a step that adds work and names neither a document item nor an answer waits for the user', () => {
  const prior = started({ flags: ['--auto'] }, 'auto-invocation');
  askToReplan(prior);
  const next = stageAdded(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(continuesOf(next).ambiguous.some((note) => /turn 04 names no document item and no answer/.test(note)), true);
  assert.match(result.out, /Warning: turn 04 names no document item and no answer/);
  assert.deepEqual(continuesOf(next).grounds, []);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start of ungrounded added work');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

test('an answer the run it continues does not hold cannot be named as a basis', () => {
  const prior = started({ flags: ['--auto'] }, 'auto-invocation');
  askToReplan(prior);
  for (const token of ['decision:09#1', 'decision:01#2', 'gate:02', 'interrupt']) {
    refused(init(stageAdded(prior, { mark: ` (basis: ${token})` })), new RegExp(`step 4 rests on ${escaped(token)}, which is no answer of the run it continues`), token);
  }
  refused(init(stageAdded(prior, { mark: ' (basis: decision:01#1, interrupt)' })), /rests on interrupt, which is no answer/, 'one unknown token among known ones');
});

function approvedThenInterrupted() {
  const prior = started({ ...HELD, flags: ['--auto'] }, 'auto-invocation');
  acceptNext(prior);
  acceptNext(prior);
  assert.equal(nextOf(prior).action, 'gate-question');
  recorded(prior, { kind: 'answer', gate: '02', answer: 'approve', evidence: 'user message: the design is fine' });
  recorded(prior, { kind: 'interrupt', evidence: 'user message: add a step first' });
  assert.equal(nextOf(prior).action, 'replan');
  return prior;
}

test('an answer that does not change the remaining steps does not ground added work, and an interruption does', () => {
  const weak = stageAdded(approvedThenInterrupted(), { mark: ' (basis: gate:02)' });
  const weakResult = init(weak);
  assert.equal(weakResult.status, 0, weakResult.err);
  assert.equal(continuesOf(weak).ambiguous.some((note) => /step 4 rests on gate:02, an answer that does not change the remaining steps/.test(note)), true);
  refused(approveAs(weak, hashOf(weakResult), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start on an approving answer');
  const strong = stageAdded(approvedThenInterrupted(), { mark: ' (basis: interrupt)' });
  const strongResult = init(strong);
  assert.equal(strongResult.status, 0, strongResult.err);
  assert.deepEqual(continuesOf(strong).ambiguous, []);
  assert.deepEqual(continuesOf(strong).grounds.map((entry) => [entry.token, entry.kind, entry.by, entry.answer, entry.evidence]), [['interrupt', 'interrupt', 'human', null, 'user message: add a step first']]);
  assert.match(strongResult.out, /Basis: step 4 rests on interrupt \(human: user message: add a step first\)/);
  assert.equal(approveAs(strong, hashOf(strongResult), 'r1', 'auto-invocation').status, 0);
});

const modesOf = (modes) => ({
  items: modes.map((mode, index) => ({ mode, turns: [`0${index + 1}`] })),
  turns: modes.map((mode, index) => ({ key: `0${index + 1}`, mode, inputs: index === 0 ? [] : [`0${index}`] })),
});

test('added work that does not change the target starts unapproved though the run it continues never planned its mode', () => {
  for (const mode of ['review-dev', 'plan', 'debug', 'survey']) {
    const prior = started({ flags: ['--auto'], ...modesOf(['survey', 'survey', 'survey']) }, 'auto-invocation');
    askToReplan(prior);
    const next = stageAdded(prior, { mark: ' (basis: decision:01#1)', mode });
    const result = init(next);
    assert.equal(result.status, 0, `${mode}: ${result.err}`);
    assert.deepEqual(continuesOf(next).ambiguous, [], mode);
    assert.equal(approveAs(next, hashOf(result), 'r1', 'auto-invocation').status, 0, mode);
  }
});

test('added execute work, which the run it continues never planned, waits for the user even when a person\'s answer asks for it', () => {
  const prior = started({ flags: ['--auto'], ...modesOf(['survey', 'survey', 'survey']) }, 'auto-invocation');
  askToReplan(prior);
  const next = stageAdded(prior, { mark: ' (basis: decision:01#1)', mode: 'execute' });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(continuesOf(next).ambiguous.some((note) => /step 4 adds execute work, and the run it continues planned no execute step/.test(note)), true);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start of execute work in a new mode');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

test('a continuation that adds review, survey and execute work on a person\'s answer starts unapproved when the run it continues planned execute work', () => {
  const prior = started({ flags: ['--auto'], ...modesOf(['plan', 'execute', 'plan']) }, 'auto-invocation');
  askToReplan(prior);
  const added = (number, text) => [`${number}. ${text} (basis: decision:01#1) (split: capacity)`, '   split-reason: reads other files'];
  const next = stageContinue(prior, {
    steps: lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), ...added(4, 'review the design'), ...added(5, 'survey the callers'), ...added(6, 'implement the callers')),
    items: [...THREE_ITEMS, { mode: 'review-dev', turns: ['04'] }, { mode: 'survey', turns: ['05'] }, { mode: 'execute', turns: ['06'] }],
    turns: [...THREE_TURNS, { key: '04', mode: 'review-dev', inputs: ['02'] }, { key: '05', mode: 'survey', inputs: ['02'] }, { key: '06', mode: 'execute', inputs: ['05'] }],
  });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(continuesOf(next).ambiguous, []);
  assert.equal(approveAs(next, hashOf(result), 'r1', 'auto-invocation').status, 0);
});

test('an added parent step that an answer asks for still waits for the user', () => {
  const prior = started({ flags: ['--auto'] }, 'auto-invocation');
  askToReplan(prior);
  const next = stageAdded(prior, { mark: ' (basis: decision:01#1)', mode: null });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(continuesOf(next).ambiguous.some((note) => /^step 4 adds .* work, and the run it continues planned no /.test(note)), true);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start of an added parent step');
});

const CC_HOST = { harness: 'cc', agent: 'orchestrator-turn', deadline: 1800 };
const CC_SELECTION = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'sonnet', thinking: { state: 'undisclosed' }, grounds: 'profile pro' };

const badBindings = [
  ['no deadline on the turn or the host', (i) => { i.host = { harness: 'pi', agent: 'general-purpose' }; }, 64, /turn 01 needs a deadline, or host\.deadline for every turn/],
  ['a Claude Code model that is not an alias the host takes', (i) => { i.host = CC_HOST; i.selections = { pro: { ...CC_SELECTION, model: 'gpt-6' } }; }, 64, /model must be sonnet, opus, haiku, fable on Claude Code/],
  ['a Claude Code selection that asks for thinking', (i) => { i.host = CC_HOST; i.selections = { pro: { ...CC_SELECTION, thinking: { state: 'fixed', value: 'high' } } }; }, 1, /a Claude Code call publishes no per-call thinking/],
  ['a host harness spelled CC instead of cc', (i) => { i.host = { ...CC_HOST, harness: 'CC' }; i.selections = { pro: CC_SELECTION }; }, 64, /host\.harness must be pi or cc/],
  ['a host harness spelled claude-code instead of cc', (i) => { i.host = { ...CC_HOST, harness: 'claude-code' }; i.selections = { pro: CC_SELECTION }; }, 64, /host\.harness must be pi or cc/],
  ['a host that names no harness', (i) => { i.host = { agent: 'general-purpose', deadline: 1800 }; }, 64, /host\.harness must be pi or cc/],
];
for (const [label, mutate, status, pattern] of badBindings) {
  test(`init refuses ${label} and writes no ledger`, () => {
    const staged = stage();
    staged.input.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800 };
    staged.input.selections = { pro: PI_SELECTION };
    mutate(staged.input);
    const result = init(staged);
    assert.equal(result.status, status, `${result.out}${result.err}`);
    assert.match(result.err, pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}

test('a selection that matched its request in any way but exact is a warning in the table and cannot start unapproved', () => {
  for (const match of ['alias', 'prefix', 'series', 'nl-interpret']) {
    const staged = stage(undefined, { flags: ['--auto=1'], selections: { pro: { ...PI_SELECTION, match } } });
    const result = init(staged);
    assert.match(result.out, new RegExp(`Warning: selection pro matched its request as ${match}, not exact: --auto cannot start this plan`));
    const hash = hashOf(result);
    refused(approve(staged, hash, scriptsDir, { kind: 'auto-invocation' }), new RegExp(`needs-human: selection pro matched its request as ${match}.*present plan r0 and wait`), `automatic start of a ${match} match`);
    assert.equal(state.readRecords(ledgerOf(staged)).length, 1);
    assert.equal(approve(staged, hash).status, 0, 'the user\'s own approval still starts the plan');
  }
});

const BUILDER = { name: 'builder', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/builder.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned builder' };
const CC_BUILDER = { name: 'builder', state: 'found', tools: ['Read', 'Write', 'Bash'], disallowedTools: ['Agent'], grounds: 'the listing shows builder' };
const withBuilder = (staged, agent = BUILDER) => {
  staged.input.turns[1].agent = 'builder';
  staged.input.agents = [agent];
  return staged;
};

test('a declared model that is not the turn\'s resolved model is a warning, and it stops an automatic start', () => {
  const staged = stage(undefined, { flags: ['--auto=1'] });
  withBuilder(staged);
  staged.input.agents = [{ ...BUILDER, model: ['pi-claude-agent-sdk/opus'] }];
  const result = init(staged);
  assert.match(result.out, /Warning: agent builder declares model pi-claude-agent-sdk\/opus, but turn 02 runs pi-claude-agent-sdk\/sonnet; the call carries the approved binding: --auto cannot start this plan/);
  const hash = hashOf(result);
  refused(approve(staged, hash, scriptsDir, { kind: 'auto-invocation' }), /needs-human: agent builder declares model pi-claude-agent-sdk\/opus.*present plan r0 and wait/, 'automatic start with a model mismatch');
  assert.equal(approve(staged, hash).status, 0, 'the user\'s own approval still starts the plan');
  const matching = stage(undefined, { flags: ['--auto=1'] });
  withBuilder(matching);
  matching.input.agents = [{ ...BUILDER, model: ['pi-claude-agent-sdk/sonnet'] }];
  assert.equal(approve(matching, hashOf(init(matching)), scriptsDir, { kind: 'auto-invocation' }).status, 0);
});

const onCc = (i, agents, hostAgent = 'orchestrator-turn') => {
  i.host = { ...CC_HOST, agent: hostAgent };
  i.selections = { pro: CC_SELECTION };
  i.turns[1].agent = null;
  i.agents = agents;
};

const badAgents = [
  ['an unavailable native route', (i) => { i.route = { state: 'unavailable', grounds: 'delegation is off in this profile' }; }, 1, /blocked: the native subagent route is unavailable: delegation is off in this profile/],
  ['a turn\'s agent with no record', (i) => { i.agents = []; }, 64, /has no record for agent builder, which the plan uses/],
  ['an agent that was not found', (i) => { i.agents = [{ name: 'builder', state: 'not-found', grounds: 'Unknown agent: builder' }]; }, 1, /agent builder was not found: the plan cannot be approved/],
  ['an agent whose tools hold no write tool and no shell', (i) => { i.agents = [{ ...BUILDER, tools: ['read', 'grep', 'find'] }]; }, 1, /agent builder cannot write the deliverable: its tools hold no write tool and no shell/],
  ['a Claude Code agent that can start a subagent', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'found', tools: null, disallowedTools: null, grounds: 'the listing shows it' }]), 1, /agent orchestrator-turn can start a subagent: its record does not show Agent withheld/],
  ['a Claude Code agent whose tool list grants Task', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'found', tools: ['Read', 'Write', 'Task'], grounds: 'x' }]), 1, /can start a subagent/],
  ['the built-in general-purpose on Claude Code, which has no record to show Agent withheld', (i) => onCc(i, [], 'general-purpose'), 1, /agent general-purpose can start a subagent: the built-in shows no Agent withheld/],
];
for (const [label, mutate, status, pattern] of badAgents) {
  test(`init refuses ${label} and writes no ledger`, () => {
    const staged = withBuilder(stage());
    mutate(staged.input);
    const result = init(staged);
    assert.equal(result.status, status, `${result.out}${result.err}`);
    assert.match(result.err, pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}

test('a diagnosis runs as the default agent, so the default agent needs its record even when every turn names its own agent', () => {
  const staged = stage();
  staged.input.host = { harness: 'pi', agent: 'reviewer', deadline: 1800 };
  for (const turn of staged.input.turns) turn.agent = 'builder';
  staged.input.agents = [BUILDER];
  const result = init(staged);
  assert.equal(result.status, 64, result.out + result.err);
  assert.match(result.err, /has no record for agent reviewer, which the plan uses/);
  staged.input.agents = [BUILDER, { ...BUILDER, name: 'reviewer', file: 'agents/reviewer.md' }];
  assert.equal(init(staged).status, 0);
});

const CONFIGURED = { state: 'configured', candidates: { candidates: [{ provider: 'pi-claude-agent-sdk', model: 'sonnet', thinking: 'high' }] } };
const ENV_SELECTION = { ...PI_SELECTION, source: 'environment', request: 'environment pro', grounds: 'settings.pro.state is configured' };
const RUNTIME_SELECTION = { ...PI_SELECTION, source: 'runtime', request: 'run everything with sonnet', effort: undefined };
const environmentOf = (over) => ({ ...ENV_ABSENT, ...over });

const orderCases = [
  ['the skill profile while the effort is absent', { pro: { state: 'absent' } }, PI_SELECTION, 0, null],
  ['the skill profile while the effort is unset', { pro: { state: 'unset' } }, PI_SELECTION, 0, null],
  ['the skill profile while the environment configures the effort', { pro: CONFIGURED }, PI_SELECTION, 1, /selection pro is the skill's profile for pro, but the environment configures pro: the environment wins/],
  ['the skill profile while the setting is invalid', { pro: { state: 'invalid' } }, PI_SELECTION, 1, /the environment setting for pro is invalid: it is never replaced by a lower source/],
  ['the skill profile while the setting is unobservable', { pro: { state: 'unobservable' } }, PI_SELECTION, 1, /the environment setting for pro is unobservable/],
  ['an environment selection while the effort is configured', { pro: CONFIGURED }, ENV_SELECTION, 0, null],
  ['an environment selection while the effort is unset', { pro: { state: 'unset' } }, ENV_SELECTION, 1, /selection pro binds the environment setting for pro, whose state is unset/],
  ['an environment selection while the effort is absent', {}, ENV_SELECTION, 1, /selection pro binds the environment setting for pro, whose state is absent/],
  ['a runtime selection while the environment configures the effort', { pro: CONFIGURED }, RUNTIME_SELECTION, 0, null],
  ['a runtime selection while the setting is invalid', { pro: { state: 'invalid' } }, RUNTIME_SELECTION, 0, null],
];
for (const [label, over, selection, status, pattern] of orderCases) {
  test(`model order on Pi: ${label}`, () => {
    const staged = stage();
    staged.input.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: environmentOf(over) };
    staged.input.selections = { pro: selection };
    const result = init(staged);
    assert.equal(result.status, status, `${result.out}${result.err}`);
    if (status === 0) return;
    assert.match(result.err, pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false, 'a refused plan must leave no history');
  });
}

test('the order is read per effort: another effort configured does not displace the profile', () => {
  const staged = stage();
  staged.input.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: environmentOf({ ultra: CONFIGURED, basic: { state: 'invalid' } }) };
  assert.equal(init(staged).status, 0);
});

const badEffort = [
  ['a selection source outside runtime, environment and skill', (i) => { i.selections = { pro: { ...PI_SELECTION, source: 'profile' } }; }, /selection pro source must be runtime, environment or skill/],
  ['a skill selection with no effort', (i) => { i.selections = { pro: { ...PI_SELECTION, effort: undefined } }; }, /selection pro needs effort basic, pro or ultra/],
  ['an environment selection with an effort outside the vocabulary', (i) => { i.selections = { pro: { ...ENV_SELECTION, effort: 'high' } }; i.host.environment = environmentOf({ pro: CONFIGURED }); }, /selection pro needs effort basic, pro or ultra/],
  ['a runtime selection with an effort outside the vocabulary', (i) => { i.selections = { pro: { ...RUNTIME_SELECTION, effort: 'high' } }; }, /selection pro effort must be basic, pro or ultra/],
  ['a turn whose effort differs from its selection', (i) => { i.turns[1].effort = 'ultra'; }, /turn 02 runs selection pro, bound to effort pro, but its effort is ultra/],
  ['a turn with no effort on a skill selection', (i) => { i.turns[1].effort = null; }, /turn 02 runs selection pro, bound to effort pro, but its effort is not set/],
  ['a Pi host with no environment', (i) => { i.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: undefined }; }, /host\.environment is needed on Pi: the settings of the observe answer/],
  ['an environment that omits an effort', (i) => { i.host.environment = { basic: { state: 'absent' }, pro: { state: 'absent' } }; }, /host\.environment needs basic, pro and ultra/],
  ['an environment state outside the vocabulary', (i) => { i.host.environment = environmentOf({ pro: { state: 'maybe' } }); }, /host\.environment pro state must be configured, absent, unset, invalid, unobservable, ambiguous or unresolved/],
  ['an environment with a configured effort that gives no candidate', (i) => { i.host.environment = environmentOf({ pro: { state: 'configured' } }); i.selections = { pro: ENV_SELECTION }; }, /host\.environment pro is configured but gives no candidates/],
  ['Claude Code with an environment', (i) => { i.host = { ...CC_HOST, environment: ENV_ABSENT }; i.selections = { pro: CC_SELECTION }; }, /Claude Code publishes no environment setting/],
];
for (const [label, mutate, pattern] of badEffort) {
  test(`init refuses ${label} as a malformed input and writes no ledger`, () => {
    const staged = stage();
    staged.input.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT };
    staged.input.selections = { pro: PI_SELECTION };
    mutate(staged.input);
    const result = init(staged);
    assert.equal(result.status, 64, `${result.out}${result.err}`);
    assert.match(result.err, pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}

test('Claude Code reads every effort as absent: the skill profile runs and an environment selection is refused', () => {
  const ok = stage();
  ok.input.host = CC_HOST;
  ok.input.selections = { pro: CC_SELECTION };
  assert.equal(init(ok).status, 0);
  const bad = stage();
  bad.input.host = CC_HOST;
  bad.input.selections = { pro: { ...CC_SELECTION, source: 'environment', request: 'environment pro' } };
  refused(init(bad), /selection pro binds the environment setting for pro, whose state is absent/, 'a Claude Code environment selection');
});

test('the environment is fixed in the plan and the table shows each effort, with the candidate of a configured one', () => {
  const staged = stage();
  const environment = environmentOf({ pro: CONFIGURED, ultra: { state: 'unset' } });
  staged.input.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment };
  staged.input.selections = { pro: ENV_SELECTION };
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const plan = state.readRecords(ledgerOf(staged))[0].record;
  assert.deepEqual(plan.plan.host.environment, environment);
  assert.equal(plan.hash, state.planHash(plan.plan));
  const changed = JSON.parse(JSON.stringify(plan.plan));
  changed.host.environment.pro = { state: 'absent' };
  assert.notEqual(state.planHash(changed), plan.hash, 'the environment must enter the plan hash');
  assert.match(result.out, /^Environment: basic absent; pro configured \(pi-claude-agent-sdk\/sonnet thinking high\); ultra unset$/m);
});

test('a Claude Code table shows no environment line', () => {
  const staged = stage();
  staged.input.host = CC_HOST;
  staged.input.selections = { pro: CC_SELECTION };
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.doesNotMatch(result.out, /^Environment:/m);
  assert.equal(state.readRecords(ledgerOf(staged))[0].record.plan.host.environment, null);
});

const condDoc = lf('# Plan', '1. implement', '2. review', '3. remediate', '4. check');
const condSteps = lf('# S', '1. implement (from: 1)', '2. review (from: 2) (split: capacity)', '   split-reason: reads other files', '3. remediate (when: 2) (from: 3)', '4. check (from: 4)');
const condItems = [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'execute', turns: ['04'] }];
const condTurns = [
  { key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] },
  { key: '03', mode: 'execute', inputs: ['02'] }, { key: '04', mode: 'execute', inputs: ['03'] },
];
const stageCond = (change = (staged) => staged) => change(stageSteps(condDoc, condSteps, structuredClone(condItems), structuredClone(condTurns)));

test('a step that waits on an earlier step is recorded in the plan, shown as conditional and counted', () => {
  const staged = stageCond();
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const plan = state.readRecords(ledgerOf(staged))[0].record.plan;
  assert.deepEqual(plan.items.map((item) => item.when), [null, null, 2, null]);
  assert.match(result.out, /^\| 3: remediate \|.*\| only when step 2 leaves work \|$/m);
  assert.match(result.out, /^\| 1: implement \|.*\| always \|$/m);
  assert.match(result.out, /^Cost forecast: .*, conditional 1, /m);
});

const badConditions = [
  ['a prerequisite no input of the conditional turn comes from', (staged) => { staged.input.turns[2].inputs = ['01']; }, /step 3 waits on step 2, but turn 03 takes no input from it/],
  ['a prerequisite that is a parent step', (staged) => { staged.input.items[1] = { mode: null, turns: ['02'] }; staged.input.turns[1] = { key: '02', mode: null, inputs: ['01'] }; }, /step 3 waits on step 2, which is a parent step/],
  ['a prerequisite that runs no turn', (staged) => { staged.input.items[1] = { mode: 'discuss', turns: [] }; staged.input.turns.splice(1, 1); staged.input.turns[1].inputs = ['01']; }, /step 3 waits on step 2, which runs no turn/],
  ['a conditional step that is a human gate\'s target', (staged) => { fs.writeFileSync(staged.input.source.file, condSteps.replace('4. check (from: 4)', '4. check (from: 4) (split: approval)\n   split-reason: "check"')); staged.input.gates = [{ target: '03', holds: ['04'] }]; }, /step 3 is conditional, so no human gate can wait on its approval/],
  ['a conditional step that runs no turn', (staged) => { staged.input.items[2] = { mode: 'discuss', turns: [] }; staged.input.turns.splice(2, 1); staged.input.turns[2].inputs = ['02']; }, /step 3 waits on step 2, but it runs no turn/],
];
for (const [label, change, pattern] of badConditions) {
  test(`init refuses ${label} and writes no ledger`, () => {
    const staged = stageCond((s) => { change(s); return s; });
    refused(init(staged), pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}

const writeBack = (staged) => cli(scriptsDir, ['next-steps', '--run', staged.dir]);
const settle = (staged) => cli(scriptsDir, ['settle', '--run', staged.dir]);
const settleClaims = (staged) => state.readRecords(ledgerOf(staged)).map((entry) => entry.record).filter((row) => row.record === 'claim' && row.kind === 'settle');
const { sectionBody, stepsOf } = require(path.join(scriptsDir, 'taskflow_pj.js'));

function taskWith(...lines) {
  const file = path.join(root, `task${++counter}.md`);
  fs.writeFileSync(file, lf('# Task', '', '## Next Steps', '', ...lines, '', '<!-- @log:begin -->', '<!-- @log:end -->'));
  return file;
}

function applyBody(task, printed) {
  const text = fs.readFileSync(task, 'utf8');
  const eol = text.includes('\r\n') ? '\r\n' : '\n';
  const asFile = (body) => body.replace(/\n/g, eol);
  const heading = `## Next Steps${eol}`;
  const section = heading + asFile(sectionBody(text.replace(/\r\n/g, '\n')));
  assert.equal(text.includes(section), true, 'the task file holds the section next-steps read');
  fs.writeFileSync(task, text.replace(section, () => heading + asFile(printed.slice(printed.indexOf('\n') + 1))));
}

function startedTask(task, options = {}, change = () => {}) {
  const staged = stageTask(task, options);
  change(staged.input);
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.equal(approveAs(staged, hashOf(result), staged.input.plan, 'user-plan').status, 0);
  return staged;
}

function ensureStopped(staged) {
  recorded(staged, { kind: 'halt', evidence: 'the person stopped the run' });
  assert.equal(nextOf(staged).action, 'stop');
}

function stopNext(staged) {
  const action = nextOf(staged);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  answerCall(staged, action.calls[0], 'blocked', DONE);
  ensureStopped(staged);
}

function refuseNext(staged) {
  const action = nextOf(staged);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  recorded(staged, { kind: 'observation', attempt: action.calls[0].attempt, what: 'launch-refused', reason: 'permission', detail: 'denied by the permission layer' });
  assert.equal(nextOf(staged).action, 'stop', 'a launch the permission layer refused stops the run');
}

function acceptAll(staged) {
  let action = nextOf(staged);
  while (action.action === 'dispatch') {
    for (const entry of action.calls) {
      answerCall(staged, entry, 'ok', DONE);
      recorded(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' });
    }
    action = nextOf(staged);
  }
  assert.equal(action.action, 'done', JSON.stringify(action));
}

const written = (task, staged, counts, body) => {
  const result = writeBack(staged);
  assert.equal(result.status, 0, result.err);
  assert.equal(result.out, `OK next-steps task=${slashed(task)} ${counts}\n${body}`);
  return result.out;
};

const MIXED = ['1. survey the layout', '2. discuss the options with the user', '   with the notes from the survey', '- explain the result', '3. review the change'];
const mixedRun = (task) => startedTask(task, {}, (input) => {
  input.items = [{ mode: 'survey', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'explain', turns: [] }, { mode: 'review-dev', turns: ['02'] }];
  input.turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];
});

test('next-steps of an ended run drops the finished items, renumbers the numbered ones and keeps bullets and continuation lines', () => {
  const task = taskWith(...MIXED);
  const run = mixedRun(task);
  acceptAll(run);
  const before = fs.readFileSync(task, 'utf8');
  written(task, run, 'kept=2 removed=2 settles=yes', lf('', '1. discuss the options with the user', '   with the notes from the survey', '- explain the result', ''));
  assert.equal(fs.readFileSync(task, 'utf8'), before, 'next-steps only prints: the parent writes the task file');
  assert.equal(settleClaims(run).length, 0, 'next-steps writes no ledger');
});

test('settle refuses a task file that does not hold the printed items, and once it does, a later plan of the task names no same todolist and may start automatically', () => {
  const task = taskWith(...MIXED);
  const run = mixedRun(task);
  acceptAll(run);
  const printed = written(task, run, 'kept=2 removed=2 settles=yes', lf('', '1. discuss the options with the user', '   with the notes from the survey', '- explain the result', ''));
  const ledgerBefore = fs.readFileSync(ledgerOf(run), 'utf8');
  refused(settle(run), /are not the ones next-steps printed: replace the section's body with the printed body exactly/, 'settle before the write-back');
  assert.equal(fs.readFileSync(ledgerOf(run), 'utf8'), ledgerBefore);
  applyBody(task, printed);
  const later = (name) => startedLater(task, sameDir(run, name));
  const pending = later('pending');
  assert.match(init(pending).out, new RegExp(`Same todolist: ${escaped(slashed(run.dir))}`), 'before settle the written-back task still names the run');
  const result = settle(run);
  assert.equal(result.status, 0, result.err);
  assert.equal(result.out, `OK settle task=${slashed(task)} runs=1\n`);
  assert.deepEqual(settleClaims(run).map((row) => row.data), [{ run: slashed(run.dir), task: slashed(task), kept: [2, 3], removed: [1, 4] }]);
  const next = later('next');
  next.input.flags = ['--auto=0'];
  const presented = init(next);
  assert.equal(presented.status, 0, presented.err);
  assert.match(presented.out, /Same todolist: none/);
  assert.equal(approve(next, hashOf(presented), scriptsDir, { kind: 'auto-invocation' }).status, 0, 'a settled run does not hold an automatic start back');
});

function startedLater(task, at) {
  const staged = stageTask(task, { at });
  staged.input.items = [{ mode: 'discuss', turns: [] }, { mode: 'explain', turns: [] }];
  staged.input.turns = [];
  return staged;
}

test('a stopped run keeps the items it did not finish, and does not settle while a kept item was attempted', () => {
  const task = taskFileOf();
  const run = startedTask(task);
  acceptNext(run);
  stopNext(run);
  const printed = written(task, run, 'kept=2 removed=1 settles=no', lf('', '1. implement the fix', '2. review the change', ''));
  applyBody(task, printed);
  refused(settle(run), /settle applies only where next-steps prints settles=yes/, 'settle of a partly run item');
  assert.equal(settleClaims(run).length, 0);
});

test('next-steps is refused for a run that never started, waits or re-planned, and for a run of no task', () => {
  const task = taskFileOf();
  const fresh = stageTask(task);
  assert.equal(init(fresh).status, 0);
  refused(writeBack(fresh), /state not-started/, 'not started');
  const going = startedTask(taskFileOf());
  assert.equal(nextOf(going).action, 'dispatch');
  refused(writeBack(going), /state waiting/, 'waiting');
  const replanned = startedTask(taskFileOf());
  askToReplan(replanned);
  refused(writeBack(replanned), /the run re-planned: its remaining work is written back when the run that continues it ends or stops/, 'replan');
  refused(settle(replanned), /the run re-planned/, 'settle of a re-planned run');
  const document = started();
  stopNext(document);
  refused(writeBack(document), /not made from a taskflow task's Next Steps/, 'a document run');
});

test('next-steps is refused once the Next Steps were edited after planning, and once the task file moved', () => {
  const task = taskFileOf();
  const run = startedTask(task);
  stopNext(run);
  const original = fs.readFileSync(task, 'utf8');
  fs.writeFileSync(task, taskText(...THREE_STEPS, 'write the notes'));
  refused(writeBack(run), /changed since .* was planned from them, so their item numbers cannot be compared/, 'edited Next Steps');
  fs.writeFileSync(task, original);
  assert.equal(writeBack(run).status, 0, 'the same Next Steps as planned are written back');
  fs.renameSync(task, `${task}.moved`);
  refused(writeBack(run), /task file is no longer at/, 'moved task file');
});

const NO_ORIGIN = lf('# Steps', '1. survey the layout', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3));

test('a designed step of a task names the items it comes from, and a step the user edited without one leaves the run unattributable', () => {
  const task = taskFileOf();
  const designed = stageTask(task, { mode: 'steps' });
  fs.writeFileSync(designed.input.source.file, NO_ORIGIN);
  const rejected = init(designed);
  assert.equal(rejected.status, 64, rejected.err);
  assert.match(rejected.err, /steps\.md step 1 names no item of the task's Next Steps/);
  assert.equal(fs.existsSync(ledgerOf(designed)), false);
  const run = startedTask(task, { mode: 'steps', at: sameDir(designed, 'edited') }, (input) => {
    fs.writeFileSync(input.source.file, NO_ORIGIN);
    input.userEdited = true;
  });
  stopNext(run);
  refused(writeBack(run), /step 1 of .* names no item of the task's Next Steps/, 'a step with no origin');
  refused(settle(run), /step 1 of .* names no item of the task's Next Steps/, 'settle of a step with no origin');
});

test('with every item finished the section keeps only the lines before its list, and a second settle is a duplicate', () => {
  const task = taskFileOf();
  const run = startedTask(task);
  acceptAll(run);
  applyBody(task, written(task, run, 'kept=0 removed=3 settles=yes', lf('')));
  assert.equal(fs.readFileSync(task, 'utf8'), lf('# Task', '', '## Next Steps', '', '<!-- @log:begin -->', '<!-- @log:end -->'), 'an empty Next Steps is taskflow\'s own sign that no step is left');
  assert.equal(stepsOf(fs.readFileSync(task, 'utf8')).reason, 'empty-next-steps', 'a later read of the task finds no step rather than a bogus one');
  assert.equal(settle(run).status, 0);
  const ledgerBefore = fs.readFileSync(ledgerOf(run), 'utf8');
  const again = settle(run);
  assert.equal(again.status, 0, again.err);
  assert.equal(again.out, `OK settle task=${slashed(task)} runs=1 duplicate\n`);
  assert.equal(fs.readFileSync(ledgerOf(run), 'utf8'), ledgerBefore);
});

test('a continuing run writes back across the chain, counting what the re-planned run finished, and settles every run of it', () => {
  const task = taskFileOf();
  const first = startedTask(task);
  acceptNext(first);
  askToReplan(first);
  const second = startedTask(task, { mode: 'steps', at: sameDir(first, 'next') }, (input) => {
    fs.writeFileSync(input.source.file, lf('# Steps', '1. implement the fix differently (from: 2)', ...SPLIT('2. review the change', 3)));
    input.items = [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }];
    input.turns = [{ key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];
    input.continues = slashed(first.dir);
    input.plan = 'r1';
  });
  acceptAll(second);
  applyBody(task, written(task, second, 'kept=0 removed=3 settles=yes', lf('')));
  assert.equal(settle(second).status, 0);
  assert.equal(settleClaims(first).length, 1, 'the re-planned run is settled with the run that continues it');
  assert.equal(settleClaims(second).length, 1);
  fs.writeFileSync(task, taskText('discuss the options with the user'));
  const later = startedLater(task, sameDir(first, 'later'));
  later.input.items = [{ mode: 'discuss', turns: [] }];
  assert.match(init(later).out, /Same todolist: none/, 'neither run of the settled chain is the same todolist of a new step added later');
});

function continuedTask(task, prior, steps) {
  return startedTask(task, { mode: 'steps', at: sameDir(prior, `next${++counter}`) }, (input) => {
    fs.writeFileSync(input.source.file, lf('# Steps', ...steps));
    input.items = [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }];
    input.turns = [{ key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }];
    input.continues = slashed(prior.dir);
    input.plan = 'r1';
  });
}

test('a continuing run keeps an item it left open, though the re-planned run it continues had finished that item', () => {
  const task = taskFileOf();
  const first = startedTask(task);
  acceptNext(first);
  acceptNext(first);
  askToReplan(first);
  const second = continuedTask(task, first, ['1. implement the fix again (from: 2)', ...SPLIT('2. review the change', 3)]);
  stopNext(second);
  written(task, second, 'kept=2 removed=1 settles=no', lf('', '1. implement the fix', '2. review the change', ''));
});

test('next-steps is refused when an earlier run of the chain was planned from other Next Steps, though the last run was planned from the current ones', () => {
  const task = taskFileOf();
  const first = startedTask(task);
  acceptNext(first);
  askToReplan(first);
  fs.writeFileSync(task, taskText(...THREE_STEPS, 'write the notes'));
  const second = continuedTask(task, first, ['1. implement the fix differently (from: 2)', ...SPLIT('2. review the change', 3)]);
  acceptAll(second);
  refused(writeBack(second), new RegExp(`changed since ${escaped(slashed(first.dir))} was planned from them`), 'an earlier run planned from other Next Steps');
});

test('a run whose steps were designed from the task settles against the task items its plan recorded', () => {
  const task = taskFileOf();
  const run = startedTask(task, { mode: 'steps' });
  acceptNext(run);
  refuseNext(run);
  const printed = written(task, run, 'kept=2 removed=1 settles=yes', lf('', '1. implement the fix', '2. review the change', ''));
  refused(settle(run), /are not the ones next-steps printed/, 'settle of a designed run with the section unchanged');
  fs.writeFileSync(task, taskText('implement the fix', 'review the work'));
  refused(settle(run), /are not the ones next-steps printed/, 'settle with a kept item reworded');
  fs.writeFileSync(task, taskText(...THREE_STEPS));
  applyBody(task, printed);
  const result = settle(run);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(settleClaims(run).map((row) => row.data), [{ run: slashed(run.dir), task: slashed(task), kept: [2, 3], removed: [1] }]);
});

function withoutItemHashes(staged) {
  const file = ledgerOf(staged);
  const [first, ...rest] = fs.readFileSync(file, 'utf8').split('\n');
  const row = JSON.parse(first);
  assert.equal(Array.isArray(row.plan.source.from.item_sha256), true, 'init records the hashes of the task items');
  delete row.plan.source.from.item_sha256;
  row.hash = state.planHash(row.plan);
  fs.writeFileSync(file, [JSON.stringify(row), ...rest].join('\n'));
  return row.hash;
}

test('a chain whose plans hold neither the task items nor their hashes gives settles=no, and settle is refused', () => {
  const task = taskFileOf();
  const run = stageTask(task, { mode: 'steps' });
  assert.equal(init(run).status, 0);
  assert.equal(approveAs(run, withoutItemHashes(run), 'r0', 'user-plan').status, 0);
  acceptAll(run);
  applyBody(task, written(task, run, 'kept=0 removed=3 settles=no', lf('')));
  refused(settle(run), /no plan of this run's chain holds the text of the task's items/, 'settle of a chain with no item hashes');
  assert.equal(settleClaims(run).length, 0);
});

test('a task item split into a dialogue and a turn stays while the dialogue never ran, though the turn finished', () => {
  const task = taskFileOf('survey the layout', 'discuss the API with the user, then implement it', 'review the change');
  const run = startedTask(task, { mode: 'steps' }, (input) => {
    fs.writeFileSync(input.source.file, lf('# Steps', '1. survey the layout (from: 1)', ...SPLIT('2. discuss the API with the user', 2), ...SPLIT('3. implement it', 2), ...SPLIT('4. review the change', 3)));
    input.items = [{ mode: 'survey', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
    input.turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }];
  });
  acceptAll(run);
  written(task, run, 'kept=1 removed=2 settles=no', lf('', '1. discuss the API with the user, then implement it', ''));
});

test('a task item split into two steps stays while one of them is not complete', () => {
  const task = taskFileOf();
  const run = startedTask(task, { mode: 'steps' }, (input) => {
    fs.writeFileSync(input.source.file, lf('# Steps', '1. survey the layout (from: 1)', ...SPLIT('2. design the fix', 2), ...SPLIT('3. implement the fix', 2), ...SPLIT('4. review the change', 3)));
    input.items = [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }];
    input.turns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }, { key: '03', mode: 'execute', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['03'] }];
  });
  acceptNext(run);
  acceptNext(run);
  stopNext(run);
  written(task, run, 'kept=2 removed=1 settles=no', lf('', '1. implement the fix', '2. review the change', ''));
});

test('a step split into parts stays while one part is not complete', () => {
  const task = taskFileOf();
  const run = startedTask(task, {}, (input) => {
    input.items = structuredClone(parallelItems);
    input.turns = structuredClone(parallelTurns);
    input.groups = [['01'], ['02', '04'], ['03']];
  });
  acceptNext(run);
  const action = nextOf(run);
  const byTurn = (key) => action.calls.find((entry) => entry.turn === key);
  answerCall(run, byTurn('02'), 'ok', DONE);
  recorded(run, { kind: 'judgement', attempt: byTurn('02').attempt, accept: true, reason: 'meets the item' });
  answerCall(run, byTurn('04'), 'blocked', DONE);
  ensureStopped(run);
  written(task, run, 'kept=2 removed=1 settles=no', lf('', '1. implement the fix', '2. review the change', ''));
});

test('a turn whose launch was refused is no attempt, so the run still settles', () => {
  const task = taskFileOf();
  const run = startedTask(task);
  acceptNext(run);
  refuseNext(run);
  applyBody(task, written(task, run, 'kept=2 removed=1 settles=yes', lf('', '1. implement the fix', '2. review the change', '')));
  const result = settle(run);
  assert.equal(result.status, 0, result.err);
});

test('next-steps keeps the item behind a gate of the stopped run that waits for a person\'s answer, and settle stays refused while that item was attempted', () => {
  const task = taskFileOf();
  const run = startedTask(task, {}, (input) => {
    input.turns[1].inputs = [];
    input.groups = [['01', '02'], ['03']];
    input.gates = [{ target: '01', basis: 'survey the layout', holds: ['03'] }];
  });
  const action = nextOf(run);
  const byTurn = (key) => action.calls.find((entry) => entry.turn === key);
  answerCall(run, byTurn('01'), 'ok', DONE);
  recorded(run, { kind: 'judgement', attempt: byTurn('01').attempt, accept: true, reason: 'meets the item' });
  answerCall(run, byTurn('02'), 'blocked', DONE);
  ensureStopped(run);
  written(task, run, 'kept=3 removed=0 settles=no', lf('', '1. survey the layout', '2. implement the fix', '3. review the change', ''));
  refused(settle(run), /settle applies only where next-steps prints settles=yes/, 'settle with an unanswered gate');
  assert.equal(settleClaims(run).length, 0);
});

const UNPLANNED = (token, evidence) => new RegExp(`the run holds an answer that changes its remaining steps, and no re-plan took it up: ${escaped(token)} \\(evidence: ${escaped(evidence)}\\); a person must carry it into the task's Next Steps, so nothing is written back`);

function stoppedAfterAnswer(answer, gates = []) {
  const task = taskFileOf();
  const run = startedTask(task, {}, (input) => {
    input.turns[1].inputs = [];
    input.groups = [['01', '02'], ['03']];
    input.gates = gates;
  });
  const action = nextOf(run);
  const byTurn = (key) => action.calls.find((entry) => entry.turn === key);
  answer(run, byTurn('01'));
  recorded(run, { kind: 'observation', attempt: byTurn('02').attempt, what: 'launch-refused', reason: 'permission', detail: 'denied by the permission layer' });
  assert.equal(nextOf(run).action, 'stop');
  assert.match(cli(scriptsDir, ['report', '--run', run.dir]).out, /^OK report state=stopped /, 'the answer is in the ledger and the run reads as stopped');
  return { task, run };
}

test('next-steps and settle are refused for a stopped run that holds a decision changing its remaining steps', () => {
  const { task, run } = stoppedAfterAnswer((staged, entry) => {
    answerCall(staged, entry, 'needs-decision', STOPPED);
    recorded(staged, { kind: 'decision', attempt: entry.attempt, answer: 'survey c instead', option: 'unlisted', changes_plan: true });
  });
  const before = fs.readFileSync(task, 'utf8');
  const message = UNPLANNED('decision:01#1', slashed(path.join(run.dir, '01-decision-1.md')));
  refused(writeBack(run), message, 'a decision no re-plan took up');
  refused(settle(run), message, 'settle with a decision no re-plan took up');
  assert.equal(fs.readFileSync(task, 'utf8'), before);
  assert.equal(settleClaims(run).length, 0);
});

test('next-steps is refused for a stopped run whose gate a person rejected', () => {
  const { run } = stoppedAfterAnswer((staged, entry) => {
    answerCall(staged, entry, 'ok', DONE);
    recorded(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' });
    recorded(staged, { kind: 'answer', gate: '01', answer: 'reject', evidence: 'survey c instead' });
  }, [{ target: '01', basis: 'survey the layout', holds: ['03'] }]);
  refused(writeBack(run), UNPLANNED('gate:01', slashed(ledgerOf(run))), 'a rejected gate no re-plan took up');
});

test('next-steps is refused for a run the user interrupted that then stopped', () => {
  const task = taskFileOf();
  const run = startedTask(task);
  const [entry] = nextOf(run).calls;
  recorded(run, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` });
  recorded(run, { kind: 'interrupt', evidence: 'skip the survey' });
  const file = deliverablePath(run.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  recorded(run, [
    { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: blocked; file: ${slashed(file)}`) },
    { kind: 'response', attempt: entry.attempt, reply: lf('other text', 'status: ok; file: x') },
  ]);
  assert.equal(nextOf(run).action, 'stop');
  assert.match(cli(scriptsDir, ['report', '--run', run.dir]).out, /^OK report state=stopped /);
  refused(writeBack(run), UNPLANNED('interrupt', slashed(ledgerOf(run))), 'an interrupt no re-plan took up');
});

test('a re-planned run that a conflicting reply stopped afterwards is not written back', () => {
  const task = taskFileOf();
  const run = startedTask(task);
  acceptNext(run);
  askToReplan(run);
  const conflict = recordOf(run, { kind: 'response', attempt: '02#1', reply: lf('other text', 'status: ok; file: x') });
  const conflictLines = conflict.out.trimEnd().split('\n');
  assert.match(conflictLines[0], /^OK record kind=response attempt=02#1 conflict next=stop$/);
  assert.equal(conflictLines[1], 'OK next action=stop');
  assert.equal(JSON.parse(conflictLines[2]).action, 'stop');
  assert.equal(conflictLines.length, 3);
  assert.match(cli(scriptsDir, ['report', '--run', run.dir]).out, /^OK report state=stopped /, 'the re-planned run now reads as stopped');
  refused(writeBack(run), /the run re-planned: its remaining work is written back when the run that continues it ends or stops/, 'a re-planned run read as stopped');
});

function recordPrint(result) {
  assert.equal(result.status, 0, result.err);
  const lines = result.out.trimEnd().split('\n');
  const nextAt = lines.findIndex((line) => line.startsWith('OK next action='));
  return {
    heads: lines.filter((line) => line.startsWith('OK record ')),
    next: nextAt === -1 ? null : { line: lines[nextAt], action: JSON.parse(lines[nextAt + 1]) },
    nextLines: lines.filter((line) => line.startsWith('OK next ')).length,
    lines,
  };
}

test('a dispatch call keeps the step and the rules of the turn in its task file, and its task argument holds the mode, a pointer to that file and the status line shape', () => {
  const staged = started();
  const [entry] = nextOf(staged).calls;
  assert.equal(entry.task_file, `${slashed(staged.dir)}/01-task.md`);
  const file = fs.readFileSync(entry.task_file, 'utf8');
  assert.ok(file.includes('survey the layout'), 'the task file holds the step');
  assert.match(file, /status: <ok\|blocked\|needs-human\|needs-decision>; file: <path>/, 'the task file holds the reply contract');
  assert.ok(file.includes(`Reply within ${entry.deadline}s of launch`), 'the task file holds the deadline of this call');
  const sent = entry.args.task ?? entry.args.prompt;
  assert.match(sent, /^mode: survey$/m);
  assert.ok(sent.includes(`First read ${entry.task_file} in full`), 'the task argument points to the task file');
  assert.match(sent, /^status: <ok\|blocked\|needs-human\|needs-decision>; file: <path>$/m);
  assert.equal(sent.includes('survey the layout'), false, 'the step is not repeated in the task argument');
  assert.equal(sent.includes('Context to read'), false, 'the inputs are not repeated in the task argument');
});

test('record prints its record line and then the next action, and a dispatch it reserves is handed once, not again by next', () => {
  const staged = started();
  const [entry] = nextOf(staged).calls;
  const sent = recordPrint(recordOf(staged, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` }));
  assert.deepEqual(sent.heads, ['OK record kind=sent attempt=01#1 next=wait']);
  assert.equal(sent.next.line, 'OK next action=wait');
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  const answered = recordPrint(recordOf(staged, { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: ok; file: ${slashed(file)}`) }));
  assert.equal(answered.heads.length, 1);
  assert.equal(answered.nextLines, 1);
  const judged = recordPrint(recordOf(staged, { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' }));
  assert.deepEqual(judged.heads, ['OK record kind=judgement attempt=01#1 next=dispatch']);
  assert.equal(judged.next.line, 'OK next action=dispatch');
  assert.equal(judged.next.action.action, 'dispatch');
  assert.deepEqual(judged.next.action.calls.map((call) => call.attempt), ['02#1']);
  assert.ok(judged.next.action.token, 'the handed dispatch holds the token of its reservation');
  const again = JSON.parse(cli(scriptsDir, ['next', '--run', staged.dir]).out.trim().split('\n')[1]);
  assert.equal(again.action, 'wait', 'the reservation was made by record: next hands no second dispatch');
  assert.ok(state.readRecords(ledgerOf(staged)).filter((row) => row.record.record === 'claim' && row.record.kind === 'attempt').length === 2);
});

test('record takes an array of facts, appends them in order, prints one record line each and one next action after them', () => {
  const staged = started();
  const [entry] = nextOf(staged).calls;
  const file = deliverablePath(staged.dir, { key: entry.turn, mode: entry.mode });
  fs.writeFileSync(file, DONE);
  const printed = recordPrint(recordOf(staged, [
    { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` },
    { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: ok; file: ${slashed(file)}`) },
    { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' },
  ]));
  assert.equal(printed.heads.length, 3);
  assert.deepEqual(printed.heads.map((line) => /^OK record kind=([a-z-]+) /.exec(line)[1]), ['sent', 'response', 'judgement']);
  assert.equal(printed.nextLines, 1);
  assert.equal(printed.lines.indexOf(printed.next.line) > printed.lines.indexOf(printed.heads[2]), true, 'the next action follows the last record line');
  assert.equal(printed.next.action.action, 'dispatch');
  assert.deepEqual(printed.next.action.calls.map((call) => call.attempt), ['02#1']);
  assert.deepEqual(state.readRecords(ledgerOf(staged)).map((row) => row.record.record).filter((name) => ['sent', 'response', 'judgement'].includes(name)), ['sent', 'response', 'judgement']);
});

test('an array stopped at a refused fact keeps the facts before it and prints no next action', () => {
  const staged = started();
  const [entry] = nextOf(staged).calls;
  const result = recordOf(staged, [
    { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}` },
    { kind: 'response', attempt: '09#1', reply: lf('did it', 'status: ok; file: -') },
  ]);
  assert.equal(result.status, 1, result.out + result.err);
  assert.match(result.out, /^OK record kind=sent attempt=01#1 next=wait$/m, 'what was appended is printed');
  assert.equal(/^OK next /m.test(result.out), false);
  assert.match(result.out + result.err, /09#1/);
  const rows = state.readRecords(ledgerOf(staged)).map((row) => row.record);
  assert.equal(rows.some((row) => row.record === 'sent' && row.attempt === entry.attempt), true);
  assert.equal(rows.some((row) => row.record === 'response'), false);
});

for (const [shape, wrap] of [['alone', (body) => body], ['in an array', (body) => [body]]]) {
  test(`a decision recorded ${shape} prints its record line and leaves the next action to a next call`, () => {
    const staged = started();
    const [entry] = nextOf(staged).calls;
    answerCall(staged, entry, 'needs-decision', STOPPED);
    const printed = recordPrint(recordOf(staged, wrap({ kind: 'decision', attempt: entry.attempt, answer: 'survey c instead', option: 'unlisted', changes_plan: true })));
    assert.equal(printed.heads.length, 1);
    assert.match(printed.heads[0], /^OK record kind=decision attempt=01#1 /);
    assert.equal(printed.next, null, 'a batch holding a decision hands no next action');
    assert.equal(printed.nextLines, 0);
    assert.equal(nextOf(staged).action, 'replan');
  });
}

test('a task file with CRLF line ends is written back and settled like any other', () => {
  const task = taskFileOf();
  fs.writeFileSync(task, fs.readFileSync(task, 'utf8').replace(/\n/g, '\r\n'));
  const run = startedTask(task);
  acceptNext(run);
  refuseNext(run);
  applyBody(task, written(task, run, 'kept=2 removed=1 settles=yes', lf('', '1. implement the fix', '2. review the change', '')));
  assert.equal(fs.readFileSync(task, 'utf8'), taskText('implement the fix', 'review the change').replace(/\n/g, '\r\n'));
  const result = settle(run);
  assert.equal(result.status, 0, result.err);
});

test('a Next Steps section that ends at the next heading is written back without that heading\'s section', () => {
  const task = path.join(root, `task${++counter}.md`);
  const notes = ['## Notes', '', 'keep this', '', '<!-- @log:begin -->', '<!-- @log:end -->'];
  fs.writeFileSync(task, lf('# Task', '', '## Next Steps', '', ...THREE_STEPS.map((text, index) => `${index + 1}. ${text}`), '', ...notes));
  const run = startedTask(task);
  acceptNext(run);
  stopNext(run);
  applyBody(task, written(task, run, 'kept=2 removed=1 settles=no', lf('', '1. implement the fix', '2. review the change', '')));
  assert.equal(fs.readFileSync(task, 'utf8'), lf('# Task', '', '## Next Steps', '', '1. implement the fix', '2. review the change', '', ...notes));
});

test('the lines before the list stay, and are all that is left once every item finished', () => {
  const lines = ['Work in this order.', '', ...THREE_STEPS.map((text, index) => `${index + 1}. ${text}`)];
  const partial = taskWith(...lines);
  const stopped = startedTask(partial);
  acceptNext(stopped);
  stopNext(stopped);
  written(partial, stopped, 'kept=2 removed=1 settles=no', lf('', 'Work in this order.', '', '1. implement the fix', '2. review the change', ''));
  const finished = taskWith(...lines);
  const run = startedTask(finished);
  acceptAll(run);
  applyBody(finished, written(finished, run, 'kept=0 removed=3 settles=yes', lf('', 'Work in this order.', '')));
  assert.equal(stepsOf(fs.readFileSync(finished, 'utf8')).reason, 'empty-next-steps', 'text with no list is an empty Next Steps for taskflow');
  assert.equal(settle(run).status, 0);
});

test('the table says how the plan starts, how many re-plans may start by themselves and who decides, and has no Automatic line', () => {
  const staged = stage(undefined, { flags: ['--auto'] });
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^Start: automatic \(--auto from request\.md\)$/m);
  assert.match(result.out, /^Re-plans: 2 \(--auto from request\.md\)$/m);
  assert.match(result.out, /^Decider: human \(default\)$/m);
  assert.doesNotMatch(result.out, /^Automatic:/m);
  const plain = stage();
  const plainResult = init(plain);
  assert.match(plainResult.out, /^Start: presented \(default\)$/m);
  assert.match(plainResult.out, /^Re-plans: 0 \(default\)$/m);
});

test('a re-plan may start unapproved when every run of its todolist that was started is one the approved first plan of its chain showed', () => {
  const earlier = stage();
  assert.equal(approve(earlier, hashOf(init(earlier))).status, 0);
  const later = stage(undefined, {}, sameDir(earlier, 'run2'));
  assert.equal(approve(later, hashOf(init(later))).status, 0);
  const prior = stage(undefined, { flags: ['--auto'] }, sameDir(earlier, 'run3'));
  const presented = init(prior);
  assert.match(presented.out, new RegExp(`Same todolist: ${escaped(slashed(earlier.dir))}, ${escaped(slashed(later.dir))}`));
  assert.equal(approve(prior, hashOf(presented)).status, 0);
  askToReplan(prior);
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(approveAs(next, hashOf(result), 'r1', 'auto-invocation').status, 0);
});

test('a run of the todolist that started after the approved plan was shown still stops an automatic re-plan, and so does one the chain started by itself', () => {
  const earlier = stage();
  assert.equal(approve(earlier, hashOf(init(earlier))).status, 0);
  const prior = stage(undefined, { flags: ['--auto'] }, sameDir(earlier, 'run2'));
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  askToReplan(prior);
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const stranger = stage(undefined, {}, sameDir(earlier, 'run3'));
  assert.equal(approve(stranger, hashOf(init(stranger))).status, 0);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /needs-human: .*already has a started run: .*run3/, 'a run started after the first plan');
  const solo = started({ flags: ['--auto'] }, 'auto-invocation');
  askToReplan(solo);
  const second = stageContinue(solo);
  assert.equal(approveAs(second, hashOf(init(second)), 'r1', 'auto-invocation').status, 0, 'the chain\'s own runs never count');
});

test('a step that comes from document items does not warn about an answer that leaves the steps as they are, and a step with no item warns unless another answer changes them', () => {
  const withOrigin = stageAdded(approvedThenInterrupted(), { first: ' (basis: gate:02)', mark: ' (basis: interrupt)' });
  const originResult = init(withOrigin);
  assert.equal(originResult.status, 0, originResult.err);
  assert.deepEqual(continuesOf(withOrigin).ambiguous, []);
  const mixed = stageAdded(approvedThenInterrupted(), { mark: ' (basis: gate:02, interrupt)' });
  const mixedResult = init(mixed);
  assert.equal(mixedResult.status, 0, mixedResult.err);
  assert.deepEqual(continuesOf(mixed).ambiguous, []);
  const weakOnly = stageAdded(approvedThenInterrupted(), { mark: ' (basis: gate:02)' });
  const weakResult = init(weakOnly);
  assert.equal(weakResult.status, 0, weakResult.err);
  assert.equal(continuesOf(weakOnly).ambiguous.length, 1);
  assert.match(continuesOf(weakOnly).ambiguous[0], /step 4 rests on gate:02/);
});

function withRequest(prior, next, added) {
  const first = 'review the plan and run it\n';
  fs.writeFileSync(path.join(prior.dir, 'request.md'), first);
  fs.writeFileSync(path.join(next.dir, 'request.md'), added === null ? first : `${first}\n${added}\n`);
}

const ADDED = 'also write the release notes';

function stoppedRun(override = {}) {
  const prior = started(override);
  ensureStopped(prior);
  return prior;
}

test('a plan continues a run that stopped, and its table and record say so and spend no automatic re-plan', () => {
  const prior = stoppedRun({ flags: ['--auto'] });
  const next = stageContinue(prior);
  withRequest(prior, next, ADDED);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const continues = continuesOf(next);
  assert.equal(continues.stopped, true);
  assert.equal(continues.granted, false);
  assert.equal(continues.used, 0);
  assert.match(result.out, new RegExp(`^Continues: ${escaped(slashed(prior.dir))} \\(the run stopped; `, 'm'));
  assert.equal(planOfRun(next).auto, 2, 'the automatic re-plans come from the run it continues');
  assert.deepEqual(planOfRun(next).flags, ['--auto']);
  assert.equal(continueClaims(prior).length, 1);
});

test('a run that is neither re-planned nor stopped is not continued', () => {
  const waiting = started();
  refused(init(stageContinue(waiting)), /neither re-planned nor stopped/, 'a run that still has work to do');
  assert.equal(continueClaims(waiting).length, 0);
});

test('a plan that continues a stopped run starts only on the user\'s continuation request, which request.md holds word for word', () => {
  const prior = stoppedRun({ flags: ['--auto'] });
  const next = stageContinue(prior);
  withRequest(prior, next, ADDED);
  const result = init(next);
  const hash = hashOf(result);
  refused(approveAs(next, hash, 'r1', 'auto-invocation'), /stopped run.*continue-request/, 'automatic start of a stopped run\'s continuation');
  const ask = () => cli(scriptsDir, ['approve', '--run', next.dir, '--plan', 'r1', '--hash', hash, '--kind', 'continue-request']);
  const first = fs.readFileSync(path.join(prior.dir, 'request.md'), 'utf8');
  fs.writeFileSync(path.join(next.dir, 'request.md'), `another request\n${ADDED}\n`);
  const unrelated = ask();
  assert.equal(unrelated.status, 64, unrelated.err);
  assert.match(unrelated.err, /request\.md does not extend the request of/);
  fs.writeFileSync(path.join(next.dir, 'request.md'), `${first}\n  \n`);
  const nothing = ask();
  assert.equal(nothing.status, 64, nothing.err);
  assert.match(nothing.err, /request\.md appends nothing to the request of/);
  fs.writeFileSync(path.join(next.dir, 'request.md'), `${first}\n${ADDED}\n`);
  const done = ask();
  assert.equal(done.status, 0, done.err);
  const start = state.readRecords(ledgerOf(next)).map((entry) => entry.record).find((row) => row.record === 'claim' && row.kind === 'start');
  assert.equal(start.data.approval, 'continue-request');
  assert.equal(start.data.evidence, ADDED);
});

test('continue-request is for a stopped run\'s continuation only, and stops where an automatic start stops', () => {
  const replanned = started({ flags: ['--auto'] }, 'auto-invocation');
  askToReplan(replanned);
  const afterReplan = stageContinue(replanned);
  withRequest(replanned, afterReplan, null);
  const replanResult = init(afterReplan);
  const wrongKind = (staged, hash, plan = 'r1') => cli(scriptsDir, ['approve', '--run', staged.dir, '--plan', plan, '--hash', hash, '--kind', 'continue-request']);
  refused(wrongKind(afterReplan, hashOf(replanResult)), /continue-request.*stopped run/, 'a re-plan\'s continuation');
  const first = stage();
  const firstResult = init(first);
  refused(wrongKind(first, hashOf(firstResult), 'r0'), /continue-request.*stopped run/, 'a first plan');
  const stopped = stoppedRun();
  const ungrounded = stageAdded(stopped);
  withRequest(stopped, ungrounded, ADDED);
  const ungroundedResult = init(ungrounded);
  assert.equal(continuesOf(ungrounded).ambiguous.length > 0, true);
  refused(wrongKind(ungrounded, hashOf(ungroundedResult), 'r1'), /cannot be matched/, 'work no document item or answer asks for');
});

test('a stopped run with an attempt that may still be running is continued only after a person approves the table', () => {
  const prior = started();
  const action = nextOf(prior);
  recorded(prior, { kind: 'abandon', attempt: action.calls[0].attempt });
  assert.equal(nextOf(prior).action, 'stop');
  const next = stageContinue(prior);
  withRequest(prior, next, ADDED);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^Warning: .*attempt 01#1.*waits for the user's approval$/m);
  const ask = cli(scriptsDir, ['approve', '--run', next.dir, '--plan', 'r1', '--hash', hashOf(result), '--kind', 'continue-request']);
  refused(ask, /cannot be matched/, 'continue-request over an attempt of unknown end');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

test('a step may rest on the user\'s request of a stopped run\'s continuation, with the added words as its evidence', () => {
  const prior = stoppedRun({ flags: ['--auto'] });
  const next = stageAdded(prior, { mark: ' (basis: request)' });
  withRequest(prior, next, ADDED);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const [ground] = continuesOf(next).grounds;
  assert.deepEqual({ item: ground.item, token: ground.token, kind: ground.kind, by: ground.by, answer: ground.answer, evidence: ground.evidence }, { item: 4, token: 'request', kind: 'request', by: 'user', answer: ADDED, evidence: slashed(path.join(next.dir, 'request.md')) });
  assert.match(result.out, new RegExp(`Basis: step 4 rests on request \\(user: ${escaped(ADDED)}`));
  assert.deepEqual(continuesOf(next).ambiguous, []);
});

test('a step cannot rest on the request when the new request.md adds nothing, or when the run it continues was re-planned', () => {
  const stopped = stoppedRun();
  const same = stageAdded(stopped, { mark: ' (basis: request)' });
  withRequest(stopped, same, null);
  refused(init(same), /step 4 rests on request, but request\.md holds no text beyond the one of/, 'a request with nothing added');
  const replanned = started();
  askToReplan(replanned);
  const after = stageAdded(replanned, { mark: ' (basis: request)' });
  withRequest(replanned, after, ADDED);
  refused(init(after), /step 4 rests on request, which only a stopped run's continuation has/, 'a request after a re-plan');
});

const BULLETED = lf('# Plan', '- survey the layout', '- implement the fix', '- review the change');
const UNMARKED_STEPS = lf('# Steps', '1. survey the layout', '2. implement the fix (split: capacity)', '   split-reason: reads other files', '3. review the change (split: capacity)', '   split-reason: reads other files');
const CARRIED = (text, numbers) => [`${text} (carries: ${numbers}) (split: capacity)`, '   split-reason: reads other files'];
const CARRY_ALL = lf('# Steps', '1. survey the layout (carries: 1)', ...CARRIED('2. implement the fix', 2), ...CARRIED('3. review the change', 3));
const approveContinue = (staged, result) => cli(scriptsDir, ['approve', '--run', staged.dir, '--plan', 'r1', '--hash', hashOf(result), '--kind', 'continue-request']);

function stoppedFrom(original, steps, { abandon = false, gates } = {}) {
  const prior = stageSteps(original, steps, THREE_ITEMS, THREE_TURNS);
  if (gates !== undefined) prior.input.gates = gates;
  prior.file = path.join(prior.dir, 'document.md');
  const result = init(prior);
  assert.equal(result.status, 0, result.err);
  assert.equal(approve(prior, hashOf(result)).status, 0);
  if (abandon) {
    const action = nextOf(prior);
    recorded(prior, { kind: 'abandon', attempt: action.calls[0].attempt });
    assert.equal(nextOf(prior).action, 'stop');
  } else ensureStopped(prior);
  return prior;
}

test('the steps of a plan that continues a stopped run of a document with no numbered line rest on the open steps they carry, and the continuation request starts it', () => {
  const prior = stoppedFrom(BULLETED, UNMARKED_STEPS);
  const next = stageContinue(prior, { steps: CARRY_ALL });
  withRequest(prior, next, 'go on');
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(continuesOf(next).ambiguous, []);
  assert.deepEqual(planOfRun(next).items.map((item) => [item.text, item.carries, item.origins]), [['survey the layout', [1], null], ['implement the fix', [2], null], ['review the change', [3], null]]);
  assert.match(result.out, new RegExp(`^Carries: step 2 carries on step 2 \\(implement the fix\\) of ${escaped(slashed(prior.dir))}$`, 'm'));
  assert.equal(approveContinue(next, result).status, 0);
});

test('carried steps do not get past an attempt of the stopped run that may still be running', () => {
  const prior = stoppedFrom(BULLETED, UNMARKED_STEPS, { abandon: true });
  const next = stageContinue(prior, { steps: CARRY_ALL });
  withRequest(prior, next, 'go on');
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(continuesOf(next).ambiguous.map((note) => /may still be running/.test(note)), [true]);
  refused(approveContinue(next, result), /cannot be matched/, 'continue-request over an attempt of unknown end');
});

test('a (carries:) mark is a continuing plan\'s, lists open steps of the run it continues in order, and a step that differs in mode from them waits for approval', () => {
  const first = stageSteps(BULLETED, CARRY_ALL, THREE_ITEMS, THREE_TURNS);
  const firstResult = init(first);
  assert.equal(firstResult.status, 64, firstResult.out + firstResult.err);
  assert.match(firstResult.err, /steps\.md step 1 carries a \(carries: \.\.\.\) mark, which only a plan that continues a run takes/);
  const prior = stoppedFrom(BULLETED, UNMARKED_STEPS);
  for (const [mark, pattern] of [['(carries: x)', /steps\.md step 1 \(carries: \.\.\.\) must list step numbers of the run it continues, each from 1/], ['(carries: 9)', /steps\.md step 1 carries step 9, which is no open step of the run it continues \(its open steps: 1, 2, 3\)/]]) {
    const wrong = stageContinue(prior, { steps: lf('# Steps', `1. survey the layout ${mark}`, ...CARRIED('2. implement the fix', 2), ...CARRIED('3. review the change', 3)) });
    const result = init(wrong);
    assert.equal(result.status, 64, `${mark}: ${result.out}${result.err}`);
    assert.match(result.err, pattern, mark);
  }
  const otherMode = stageContinue(prior, {
    steps: CARRY_ALL,
    items: [{ mode: 'review-dev', turns: ['01'] }, ...THREE_ITEMS.slice(1)],
    turns: [{ key: '01', mode: 'review-dev', inputs: [] }, ...THREE_TURNS.slice(1)],
  });
  assert.equal(init(otherMode).status, 0);
  assert.equal(continuesOf(otherMode).ambiguous.some((note) => /step 1 is review-dev work and carries step 1 of the run it continues, which is survey work/.test(note)), true);
});

test('a turn that carries the work a gate of the stopped run held is matched to it with no document item, so the gate carrying it must hold that turn', () => {
  const markedSteps = lf('# Steps', '1. survey the layout', '2. implement the fix (split: approval)', '   split-reason: "implement the fix"', '3. review the change (split: capacity)', '   split-reason: reads other files');
  const prior = stoppedFrom(BULLETED, markedSteps, { gates: [{ target: '01', holds: ['02'] }] });
  const loose = stageContinue(prior, { steps: CARRY_ALL, gates: [{ target: '01', holds: ['03'], carries: '01', basis: 'review the change' }] });
  refused(init(loose), /turn 02 carries the work of turn 02, which gate 01 held, but the gate carrying 01 does not hold it/, 'a carried gate that leaves the carried work out');
  const held = stageContinue(prior, { steps: CARRY_ALL, gates: [{ target: '01', holds: ['02'], carries: '01' }] });
  const result = init(held);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(continuesOf(held).ambiguous, []);
});

test('the (carries:) marks of a first line are taken together, in any order, and none is left in the step text', () => {
  const prior = stoppedFrom(BULLETED, UNMARKED_STEPS);
  const next = stageContinue(prior, {
    steps: lf('# Steps', '1. survey the layout (carries: 1)', '2. implement the fix (carries: 3) (carries: 2) (split: capacity)', '   split-reason: reads other files', '3. review the change (carries: 3, 2) (split: capacity)', '   split-reason: reads other files'),
  });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(planOfRun(next).items.map((item) => [item.text, item.carries]), [['survey the layout', [1]], ['implement the fix', [2, 3]], ['review the change', [2, 3]]]);
});

test('a step that carries an auto step and a plain step of the run it continues merges their document items and is refused', () => {
  const doc = lf('# Plan', '1. survey the layout', '2. auto-execute implement the fix', '3. review the change');
  const modes = ['survey', 'auto-execute', 'review-dev'];
  const prior = stage(doc, {
    items: modes.map((mode, index) => ({ mode, turns: [`0${index + 1}`] })),
    turns: modes.map((mode, index) => ({ key: `0${index + 1}`, mode, inputs: index === 0 ? [] : [`0${index}`] })),
  });
  const presented = init(prior);
  assert.equal(presented.status, 0, presented.err);
  assert.equal(approve(prior, hashOf(presented)).status, 0);
  ensureStopped(prior);
  const next = stageContinue(prior, {
    steps: lf('# Steps', '1. survey the layout (carries: 1)', ...CARRIED('2. implement and review the fix', '2, 3')),
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }],
  });
  refused(init(next), /item 2 merges document items with different auto modes/, 'auto and plain work carried into one step');
});

test('a mark on a step the continuing plan carries, which no step keeps, is shown as dropped and stops the continuation request', () => {
  const marked = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change (agent: builder)');
  const markedSteps = lf('# Steps', '1. survey the layout', '2. implement the fix (split: capacity)', '   split-reason: reads other files', '3. review the change (agent: builder) (split: capacity)', '   split-reason: reads other files');
  const prior = stoppedFrom(marked, markedSteps);
  const next = stageContinue(prior, { steps: CARRY_ALL });
  withRequest(prior, next, 'go on');
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, new RegExp(`^Warning: marks the document gives and no step carries \\(step 3 of ${escaped(slashed(prior.dir))}: \\(agent: builder\\)\\)`, 'm'));
  refused(approveContinue(next, result), /no step carries these marks of the document: step 3 of/, 'continue-request over a dropped mark');
});

test('a carried step of a task takes the task items of the step it carries as its origins', () => {
  const task = taskFileOf();
  const prior = stageTask(task, { mode: 'steps' });
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  ensureStopped(prior);
  const next = stageContinue(prior, { steps: CARRY_ALL });
  next.input.source.from = { file: slashed(task), heading_line: NEXT_STEPS_LINE, taskflow: true };
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(planOfRun(next).items.map((item) => item.origins), [[1], [2], [3]]);
  assert.deepEqual(continuesOf(next).ambiguous, []);
});

test('an unreleased range of the run it continues is shown, and no automatic start or continue-request passes it', () => {
  const ranged = stage(undefined, { flags: ['--auto'] });
  const rangedResult = init(ranged);
  assert.equal(cli(scriptsDir, ['approve', '--run', ranged.dir, '--plan', 'r0', '--hash', hashOf(rangedResult), '--kind', 'auto-invocation', '--until', '1']).status, 0);
  ensureStopped(ranged);
  const next = stageContinue(ranged);
  withRequest(ranged, next, ADDED);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(continuesOf(next).until, 1);
  assert.match(result.out, /^Unreleased scope: --until=1 \(steps after 1 of .*: 2: implement the fix; 3: review the change\)$/m);
  const ask = cli(scriptsDir, ['approve', '--run', next.dir, '--plan', 'r1', '--hash', hashOf(result), '--kind', 'continue-request']);
  refused(ask, /unreleased scope/, 'continue-request over an unreleased range');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

test('a gate needs a basis that is a stretch of the text of its target\'s step or of a step it holds', () => {
  const missing = stage(undefined, { gates: [{ target: '02', holds: ['03'] }] });
  const noBasis = init(missing);
  assert.equal(noBasis.status, 64, noBasis.out + noBasis.err);
  assert.match(noBasis.err, /gate 1 needs a basis/);
  const invented = stage(undefined, { gates: [{ target: '02', basis: 'deploy to production', holds: ['03'] }] });
  refused(init(invented), /the basis of the gate on turn 02 is not in the text of step 2 or of a step it holds: "deploy to production"/, 'a basis the steps do not hold');
  assert.equal(fs.existsSync(ledgerOf(invented)), false);
  const held = stage(undefined, { gates: [{ target: '02', basis: 'review   the change', holds: ['03'] }] });
  assert.equal(init(held).status, 0, 'a held step\'s words count, and whitespace is not compared');
  const shown = stage(undefined, { gates: [{ target: '02', basis: 'implement the fix', holds: ['03'] }] });
  assert.match(init(shown).out, /^Human gate: turn 02 must be approved by a person before turn 03; basis: "implement the fix"$/m);
});

test('a gate that carries another keeps the basis of the gate it carries, whatever basis the input gives, and needs no (split: approval)', () => {
  const prior = started(HELD);
  askToReplan(prior);
  const next = stageContinue(prior, { gates: [{ target: '02', holds: ['03'], carries: '02' }] });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(planOfRun(next).gates[0].basis, 'implement the fix');
  const other = started(HELD);
  askToReplan(other);
  const given = stageContinue(other, { gates: [{ target: '02', basis: 'something else', holds: ['03'], carries: '02' }] });
  const givenResult = init(given);
  assert.equal(givenResult.status, 0, givenResult.err);
  assert.equal(planOfRun(given).gates[0].basis, 'implement the fix');
});

const APPROVAL_DOC = lf('# Plan', '1. design the fix', '2. implement the fix once a person has approved the design', '3. review the change');
const PLAIN_DOC = lf('# Plan', '1. design the fix', '2. implement the fix', '3. review the change');
const DESIGN_ITEMS = [{ mode: 'plan', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
const DESIGN_TURNS = [{ key: '01', mode: 'plan', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }];
const REVIEW_SPLIT = ['3. review the change (split: review)', '   split-reason: judges the change step 2 makes'];
const approvalSteps = (quote) => lf('# Steps', '1. design the fix', '2. implement the fix (split: approval)', `   split-reason: the user asks "${quote}"`, ...REVIEW_SPLIT);

function stageApproval(doc, steps, { gates = [{ target: '01', holds: ['02'] }], request } = {}) {
  const staged = stageSteps(doc, steps, DESIGN_ITEMS, DESIGN_TURNS);
  staged.input.gates = gates;
  if (request !== undefined) fs.writeFileSync(path.join(staged.dir, 'request.md'), request);
  return staged;
}

function replanAnswering(staged, answer) {
  const action = nextOf(staged);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  answerCall(staged, action.calls[0], 'needs-decision', STOPPED);
  recorded(staged, { kind: 'decision', attempt: action.calls[0].attempt, answer, option: 'unlisted', changes_plan: true });
  assert.equal(nextOf(staged).action, 'replan');
}

const continuingApproval = (prior, quote) => stageContinue(prior, {
  steps: lf('# Steps', '1. survey c instead (from: 1)', '2. implement the fix (from: 2) (split: approval)', `   split-reason: the user asks "${quote}"`, ...SPLIT('3. review the change', 3)),
  gates: [{ target: '01', holds: ['02'] }],
});

test('a gate in steps a step-design child wrote stands on the user\'s words its held step quotes for (split: approval), found in the document or request.md', () => {
  const fromDocument = stageApproval(APPROVAL_DOC, approvalSteps('once a person has approved the design'), { gates: [{ target: '01', holds: ['02'], basis: 'whatever the parent wrote' }] });
  const documentResult = init(fromDocument);
  assert.equal(documentResult.status, 0, documentResult.err);
  assert.equal(planOfRun(fromDocument).gates[0].basis, 'once a person has approved the design');
  assert.match(documentResult.out, /^Human gate: turn 01 must be approved by a person before turn 02; basis: "once a person has approved the design"$/m);
  const fromRequest = stageApproval(PLAIN_DOC, approvalSteps('let me approve the design first'), { request: lf('run it, and let me approve the design first') });
  const requestResult = init(fromRequest);
  assert.equal(requestResult.status, 0, requestResult.err);
  assert.equal(planOfRun(fromRequest).gates[0].basis, 'let me approve the design first');
});

test('a (split: approval) quote that none of the user\'s words holds goes back to the step-design child, and writes no ledger', () => {
  const staged = stageApproval(PLAIN_DOC, approvalSteps('a person approves the design'));
  const result = init(staged);
  assert.equal(result.status, 64, result.out + result.err);
  assert.match(result.err, /delegation_plan: steps\.md step 2 quotes "a person approves the design" for \(split: approval\), which none of the user's words holds/);
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('a (split: approval) quote may come from a person\'s answer of the run it continues or of an earlier run of its chain, and not from a deliverable', () => {
  const prior = started();
  replanAnswering(prior, 'survey c instead, and let me approve it before the fix');
  const fromAnswer = continuingApproval(prior, 'let me approve it before the fix');
  const answerResult = init(fromAnswer);
  assert.equal(answerResult.status, 0, answerResult.err);
  assert.equal(planOfRun(fromAnswer).gates[0].basis, 'let me approve it before the fix');
  const first = started();
  replanAnswering(first, 'let me approve the survey before the fix');
  const second = stageContinue(first);
  assert.equal(approveAs(second, hashOf(init(second)), 'r1', 'user-plan').status, 0);
  askToReplan(second);
  const third = continuingApproval(second, 'let me approve the survey before the fix');
  const chainResult = init(third);
  assert.equal(chainResult.status, 0, chainResult.err);
  assert.equal(planOfRun(third).gates[0].basis, 'let me approve the survey before the fix');
  const proposed = started();
  askToReplan(proposed);
  const fromDeliverable = continuingApproval(proposed, 'which survey?');
  const deliverableResult = init(fromDeliverable);
  assert.equal(deliverableResult.status, 64, deliverableResult.out + deliverableResult.err);
  assert.match(deliverableResult.err, /steps\.md step 2 quotes "which survey\?" for \(split: approval\)/);
});

test('a gate in steps a step-design child wrote, holding no step marked (split: approval), goes back to the step-design child', () => {
  const staged = stageApproval(PLAIN_DOC, lf('# Steps', '1. design the fix', '2. implement the fix (split: boundary)', '   split-reason: the design must be approved first', ...REVIEW_SPLIT), { gates: [{ target: '01', holds: ['02'], basis: 'implement the fix' }] });
  const result = init(staged);
  assert.equal(result.status, 64, result.out + result.err);
  assert.match(result.err, /steps\.md step 2: a gate holds this step, and no step that gate holds carries \(split: approval\)/);
});

test('a step marked (split: approval) that no gate holds is refused for the parent to add the gate', () => {
  const staged = stageApproval(APPROVAL_DOC, approvalSteps('once a person has approved the design'), { gates: [] });
  refused(init(staged), /step 2 waits for a person's approval \(\(split: approval\): "once a person has approved the design"\), and no gate holds turn 02: add a gate that holds them/, 'an approval wait with no gate');
});

test('a gate in steps the user edited stands on a basis from the steps\' text, and needs one', () => {
  const plainSteps = lf('# Steps', '1. design the fix', '2. implement the fix', '3. review the change');
  const edited = stageApproval(PLAIN_DOC, plainSteps, { gates: [{ target: '01', holds: ['02'], basis: 'implement the fix' }] });
  edited.input.userEdited = true;
  const editedResult = init(edited);
  assert.equal(editedResult.status, 0, editedResult.err);
  assert.equal(planOfRun(edited).gates[0].basis, 'implement the fix');
  const bare = stageApproval(PLAIN_DOC, plainSteps);
  bare.input.userEdited = true;
  const bareResult = init(bare);
  assert.equal(bareResult.status, 64, bareResult.out + bareResult.err);
  assert.match(bareResult.err, /gate 1 needs a basis/);
});

function inputTodolist(body, request, { omitRequest = false } = {}) {
  const staged = stage();
  const todolist = path.join(staged.dir, 'input-todolist.md');
  fs.writeFileSync(todolist, body);
  staged.input.source = { kind: 'document', file: slashed(todolist), heading_line: 0 };
  if (!omitRequest) fs.writeFileSync(path.join(staged.dir, 'request.md'), request);
  return staged;
}

const LISTED = lf('1. survey the layout', '2. implement the fix', '3. review the change');

test('a todolist saved as input-todolist.md must be a stretch of request.md, line ends aside', () => {
  const exact = inputTodolist(LISTED, lf('pj:ai-workflow') + LISTED + 'and then nothing else\n');
  assert.equal(init(exact).status, 0);
  const crlf = inputTodolist(LISTED, LISTED.replace(/\n/g, '\r\n'));
  assert.equal(init(crlf).status, 0, 'request.md written with CRLF still holds the todolist');
  const written = inputTodolist(LISTED, lf('1. survey the layout', '2. implement the fix and add a changelog', '3. review the change'));
  const refusedWrite = init(written);
  assert.equal(refusedWrite.status, 64, refusedWrite.out + refusedWrite.err);
  assert.match(refusedWrite.err, /input-todolist\.md is not a stretch of request\.md/);
  assert.equal(fs.existsSync(ledgerOf(written)), false);
  const lacking = inputTodolist(LISTED, '', { omitRequest: true });
  const noRequest = init(lacking);
  assert.equal(noRequest.status, 64, noRequest.out + noRequest.err);
  assert.match(noRequest.err, /request\.md/);
});

test('a document of the user\'s own is not compared with request.md', () => {
  const staged = stage();
  fs.writeFileSync(path.join(staged.dir, 'request.md'), 'something else entirely\n');
  assert.equal(init(staged).status, 0);
});

test('an automatic start is refused for a plan whose todolist has a newer plan that waits unstarted, and the older plan may still be approved by the user', () => {
  const older = stage(undefined, { flags: ['--auto'] });
  const olderHash = hashOf(init(older));
  const newer = stage(undefined, { flags: ['--auto'] }, sameDir(older, 'run2'));
  init(newer);
  refused(approve(older, olderHash, scriptsDir, { kind: 'auto-invocation' }), /needs-human: .*newer plan.*run2/, 'automatic start of a superseded plan');
  assert.equal(approve(older, olderHash).status, 0, 'a person who read this table may still start it');
});
NODE
