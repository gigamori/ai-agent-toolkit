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
  const done = spawnSync(process.execPath, [path.join(scripts, 'delegation_plan.js'), ...args], { encoding: 'utf8' });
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
  fs.writeFileSync(inputFile, JSON.stringify(bound(input)));
  return cli(scripts, ['init', '--run', staged.dir, '--input', inputFile]);
}

const ledgerOf = (staged) => path.join(staged.dir, 'ledger.jsonl');
const hashOf = (result) => /hash=([0-9a-f]{64})/.exec(result.out)[1];

function approve(staged, hash, scripts = scriptsDir, extra = {}) {
  const args = { kind: 'user-plan', evidence: 'user message: run plan r0', ...extra };
  return cli(scripts, ['approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', args.kind, '--evidence', args.evidence]);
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
  assert.deepEqual(row.data, { approval: 'user-plan', evidence: 'user message: run plan r0', hash });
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
  const steps = lf('# S', '1. survey a (from: 1)', '2. review b (from: 2) (split: context)', '   split-reason: reads other files');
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
  const results = await Promise.all(Array.from({ length: 6 }, () => new Promise((resolve) => {
    const child = spawn(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), 'approve', '--run', staged.dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan', '--evidence', 'user message: go'], { stdio: ['ignore', 'pipe', 'pipe'] });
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
const twoSteps = lf('# S', '1. fix a (from: 1)', '2. review b (from: 2) (split: context)', '   split-reason: reads other files');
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
  const tail = ['2. review b (split: context)', '   split-reason: reads other files'];
  const dropped = stageSteps(doc, lf('# S', '1. fix a', ...tail), items, turns);
  dropped.input.auto = 0;
  const result = init(dropped);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^Warning: .*document item 1: \(model: opus\).*--auto cannot start this plan$/m);
  refused(approve(dropped, hashOf(result), scriptsDir, { kind: 'auto-invocation' }), /needs-human: .*\(model: opus\)/, 'automatic start');
  assert.equal(approve(dropped, hashOf(result)).status, 0);
  const kept = stageSteps(doc, lf('# S', '1. fix a (model: opus)', ...tail), items, turns);
  kept.input.auto = 0;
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
  const staged = stageSteps(autoDoc, lf('# S', '1. fix a', '2. review b (split: context)', '   split-reason: reads other files'), twoItems, twoTurns);
  refused(init(staged), /item 1 is auto-execute, but the document carries no auto-execute mark for it/, 'no origin');
});

test('a step merging an auto item with a plain one is refused whatever mode it runs in', () => {
  const merged = stageSteps(autoDoc, lf('# S', '1. fix a and review b (from: 1, 2)'), [{ mode: 'execute', turns: ['01'] }], [{ key: '01', mode: 'execute', inputs: [] }]);
  refused(init(merged), /item 1 merges document items with different auto modes/, 'merged auto and plain');
});

test('init prints the plan table and keeps the same table beside the ledger', () => {
  const staged = stage(undefined, { gates: [{ target: '02', holds: ['03'] }] });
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
  const second = stage(undefined, { auto: 2 }, sameDir(first, 'run2'));
  const hash = hashOf(init(second));
  refused(approve(second, hash, scriptsDir, { kind: 'auto-invocation' }), /needs-human: .*already has a started run/, 'automatic start');
});

test('an automatic start needs a plan launched with --auto', () => {
  const plain = stage();
  refused(approve(plain, hashOf(init(plain)), scriptsDir, { kind: 'auto-invocation' }), /not launched with --auto/, 'automatic start without --auto');
  assert.equal(state.readRecords(ledgerOf(plain)).length, 1);
  const zero = stage(undefined, { auto: 0 });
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
    groups: [['01'], ['02', '03']], gates: [{ target: '02', holds: ['03'] }],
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
const SPLIT = (text, from) => [`${text} (from: ${from}) (split: context)`, '   split-reason: reads other files'];

function nextOf(staged) {
  const result = cli(scriptsDir, ['next', '--run', staged.dir]);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return JSON.parse(result.out.trim().split('\n')[1]);
}

function recordOf(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  return cli(scriptsDir, ['record', '--run', staged.dir, '--input', file]);
}

function recorded(staged, body) {
  const result = recordOf(staged, body);
  assert.equal(result.status, 0, `record ${body.kind} failed: ${result.err}`);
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

const approveAs = (staged, hash, plan, kind) => cli(scriptsDir, ['approve', '--run', staged.dir, '--plan', plan, '--hash', hash, '--kind', kind, '--evidence', 'user message: go on']);
const continueClaims = (staged) => state.readRecords(ledgerOf(staged)).map((entry) => entry.record).filter((row) => row.record === 'claim' && row.kind === 'continue');

test('a plan that continues a re-planned run claims the continuation once and fixes where it came from', () => {
  const prior = started({ auto: 2 });
  askToReplan(prior);
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, new RegExp(`Continues: ${slashed(prior.dir).replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
  const plan = state.readRecords(ledgerOf(next))[0].record.plan;
  assert.equal(plan.auto, 2, 'the --auto setting comes from the run it continues');
  assert.deepEqual({ ...plan.continues, gates: undefined }, { run: slashed(prior.dir), plan: 'r0', chain: [slashed(prior.dir)], used: 1, granted: true, gates: undefined, ambiguous: [], grounds: [] });
  assert.equal(continueClaims(prior).length, 1);
  const again = stageContinue(prior);
  refused(init(again), /already continued/, 'a second continuation');
  assert.equal(fs.existsSync(ledgerOf(again)), false);
});

test('in a continuing plan, a mark of a document item a step comes from that no step carries stops an automatic start', () => {
  const replanned = () => {
    const prior = stage(lf('# Plan', '1. survey the layout', '2. implement the fix (model: opus)', '3. review the change'), { auto: 2 });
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
  const prior = started({ auto: 2 });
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
  const prior = started({ auto: 2 });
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
  const first = started({ auto: 1 }, 'auto-invocation');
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

const HELD = { gates: [{ target: '02', holds: ['03'] }] };

test('an unresolved gate must be carried by a gate that holds every turn carrying the held work', () => {
  const prior = started(HELD);
  askToReplan(prior);
  refused(init(stageContinue(prior)), /leaves the gate 02 unresolved/, 'gate dropped');
  refused(init(stageContinue(prior, { gates: [{ target: '02', holds: ['03'], carries: '09' }] })), /carries 09, which is no unresolved gate/, 'unknown gate');
  const four = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), ...SPLIT('4. write the notes', 3));
  const fourItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }];
  const fourTurns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['02'] }];
  const partial = stageContinue(prior, { steps: four, items: fourItems, turns: fourTurns, gates: [{ target: '02', holds: ['04'], carries: '02' }] });
  partial.input.groups = [['01'], ['02'], ['03', '04']];
  refused(init(partial), /turn 03 carries the work of turn 03, which gate 02 held/, 'held work outside the carried gate');
  const carried = stageContinue(prior, { gates: [{ target: '02', holds: ['03'], carries: '02' }] });
  const result = init(carried);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(state.readRecords(ledgerOf(carried))[0].record.plan.continues.ambiguous, []);
});

const SPLIT_ORIGIN = lf('# Steps', '1. survey the layout (from: 1)', ...SPLIT('2. design the fix', 2), ...SPLIT('3. implement the fix', 2), ...SPLIT('4. review the change', 3));
const splitItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }, { mode: 'execute', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }];
const splitTurns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }, { key: '03', mode: 'execute', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['03'] }];

test('a review, a gate and an implementation split from one item, sent back, never continue unapproved', () => {
  const prior = stageSteps(lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'), SPLIT_ORIGIN, splitItems, splitTurns);
  prior.input.gates = [{ target: '02', holds: ['03'] }];
  prior.input.auto = 2;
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
    gates: [{ target: '01', holds: ['02'], carries: '02' }],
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
    gates: [{ target: '02', holds: ['03'] }],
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
    gates: [{ target: '02', holds: ['03'], carries: '02' }],
  });
  refused(init(swapped), /turn 02 carries the work of turn 03, which gate 02 held, but it is that gate's target/, 'held work as the target');
});

const THREE_ITEMS = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
const THREE_TURNS = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }];

function stageAdded(prior, { mark = '', mode = 'review-dev', first = '' } = {}) {
  return stageContinue(prior, {
    steps: lf('# Steps', `1. survey c instead (from: 1)${first}`, ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), `4. write the notes${mark} (split: context)`, '   split-reason: reads other files'),
    items: [...THREE_ITEMS, { mode, turns: ['04'] }],
    turns: [...THREE_TURNS, { key: '04', mode, inputs: ['02'] }],
  });
}

const continuesOf = (staged) => state.readRecords(ledgerOf(staged))[0].record.plan.continues;
const planOfRun = (staged) => state.readRecords(ledgerOf(staged))[0].record.plan;

test('a step that adds work names the answer that asks for it, and the plan records that answer and starts unapproved', () => {
  const prior = started({ auto: 2 }, 'auto-invocation');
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
});

test('a step that adds work and names neither a document item nor an answer waits for the user', () => {
  const prior = started({ auto: 2 }, 'auto-invocation');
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
  const prior = started({ auto: 2 }, 'auto-invocation');
  askToReplan(prior);
  for (const token of ['decision:09#1', 'decision:01#2', 'gate:02', 'interrupt']) {
    refused(init(stageAdded(prior, { mark: ` (basis: ${token})` })), new RegExp(`step 4 rests on ${escaped(token)}, which is no answer of the run it continues`), token);
  }
  refused(init(stageAdded(prior, { mark: ' (basis: decision:01#1, interrupt)' })), /rests on interrupt, which is no answer/, 'one unknown token among known ones');
});

function approvedThenInterrupted() {
  const prior = started({ ...HELD, auto: 2 }, 'auto-invocation');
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

test('added work in a mode the run it continues never planned waits for the user even when an answer asks for it', () => {
  const prior = started({ auto: 2 }, 'auto-invocation');
  askToReplan(prior);
  const next = stageAdded(prior, { mark: ' (basis: decision:01#1)', mode: 'debug' });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(continuesOf(next).ambiguous.some((note) => /step 4 adds debug work, and the run it continues planned no debug step/.test(note)), true);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start of work in a new mode');
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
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
    const staged = stage(undefined, { auto: 1, selections: { pro: { ...PI_SELECTION, match } } });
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
  const staged = stage(undefined, { auto: 1 });
  withBuilder(staged);
  staged.input.agents = [{ ...BUILDER, model: ['pi-claude-agent-sdk/opus'] }];
  const result = init(staged);
  assert.match(result.out, /Warning: agent builder declares model pi-claude-agent-sdk\/opus, but turn 02 runs pi-claude-agent-sdk\/sonnet; the call carries the approved binding: --auto cannot start this plan/);
  const hash = hashOf(result);
  refused(approve(staged, hash, scriptsDir, { kind: 'auto-invocation' }), /needs-human: agent builder declares model pi-claude-agent-sdk\/opus.*present plan r0 and wait/, 'automatic start with a model mismatch');
  assert.equal(approve(staged, hash).status, 0, 'the user\'s own approval still starts the plan');
  const matching = stage(undefined, { auto: 1 });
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
const condSteps = lf('# S', '1. implement (from: 1)', '2. review (from: 2) (split: context)', '   split-reason: reads other files', '3. remediate (when: 2) (from: 3)', '4. check (from: 4)');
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
  ['a conditional step that is a human gate\'s target', (staged) => { staged.input.gates = [{ target: '03', holds: ['04'] }]; }, /step 3 is conditional, so no human gate can wait on its approval/],
  ['a conditional step that runs no turn', (staged) => { staged.input.items[2] = { mode: 'discuss', turns: [] }; staged.input.turns.splice(2, 1); staged.input.turns[2].inputs = ['02']; }, /step 3 waits on step 2, but it runs no turn/],
];
for (const [label, change, pattern] of badConditions) {
  test(`init refuses ${label} and writes no ledger`, () => {
    const staged = stageCond((s) => { change(s); return s; });
    refused(init(staged), pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
  });
}
NODE
