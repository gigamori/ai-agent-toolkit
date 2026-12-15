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

const PI_SELECTION = { source: 'skill', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' };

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
  return {
    host: { harness: 'pi', agent: 'general-purpose', deadline: 1800 },
    ...(needsDefault ? { selections: { pro: PI_SELECTION } } : {}),
    route: ROUTE,
    agents: agentRecords(input.turns, input.host ?? { harness: 'pi', agent: 'general-purpose' }),
    ...input,
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro' })),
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
  ['a turn no item lists', (i) => { i.turns.push({ key: '04', mode: 'execute', inputs: [] }); }, /turn 04 belongs to no item/],
  ['an item that lists a turn the plan does not define', (i) => { i.turns.pop(); }, /lists turn 03, which the plan does not define/],
  ['a duplicate turn key', (i) => { i.turns.push({ ...i.turns[0] }); }, /turn key 01 appears twice/],
  ['an input that is not a turn', (i) => { i.turns[1].inputs = ['09']; }, /input 09, which is not a turn/],
  ['a turn that takes itself as input', (i) => { i.turns[1].inputs = ['02']; }, /takes itself as input/],
  ['a dependency cycle', (i) => { i.turns[0].inputs = ['03']; }, /depends on itself/],
  ['a turn whose mode differs from its item', (i) => { i.turns[2].mode = 'execute'; }, /turn 03 has mode execute, but item 3 is review-dev/],
  ['a parent step under a native item', (i) => { i.turns[0].mode = null; }, /turn 01 has mode null, but item 1 is survey/],
  ['a split item without parts', (i) => { i.items[1].turns = ['02', '04']; i.turns.push({ key: '04', mode: 'execute', inputs: ['02'] }); }, /split across turns, so each of its turns needs a part/],
  ['a split item with one part twice', (i) => { i.items[1].turns = ['02', '04']; i.turns[1].part = 'a'; i.turns.push({ key: '04', mode: 'execute', part: 'a', inputs: ['02'] }); }, /same part/],
  ['a gate on an unknown target', (i) => { i.gates = [{ target: '09', holds: ['03'] }]; }, /gate targets turn 09/],
  ['a gate that holds its own target', (i) => { i.gates = [{ target: '02', holds: ['02'] }]; }, /holds its own target/],
  ['a gate that holds what its target needs first', (i) => { i.gates = [{ target: '03', holds: ['01'] }]; }, /holds turn 01, which the target needs first/],
];
for (const [label, mutate, pattern] of badPlans) {
  test(`init refuses ${label} and writes no ledger`, () => {
    const staged = stage();
    mutate(staged.input);
    refused(init(staged), pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false, 'a refused plan must leave no history');
  });
}

test('an auto mode is accepted only when the item carries the mark', () => {
  const marked = stage(lf('# Plan', '1. survey the layout', '2. auto-execute the fix', '3. review the change'));
  marked.input.items[1].mode = 'auto-execute';
  marked.input.turns[1].mode = 'auto-execute';
  assert.equal(init(marked).status, 0);
  const unmarked = stage();
  unmarked.input.items[1].mode = 'auto-execute';
  unmarked.input.turns[1].mode = 'auto-execute';
  refused(init(unmarked), /item 2 is auto-execute, but the document carries no auto-execute mark for it/, 'unmarked auto item');
});

test('an auto mark on another item does not make this item auto', () => {
  const staged = stage(lf('# Plan', '1. auto-survey the layout', '2. implement the fix', '3. review the change'));
  staged.input.items[0].mode = 'auto-survey';
  staged.input.turns[0].mode = 'auto-survey';
  staged.input.items[1].mode = 'auto-execute';
  staged.input.turns[1].mode = 'auto-execute';
  refused(init(staged), /item 2 is auto-execute/, 'authority carried from item 1 to item 2');
});

test('the plan hash ignores key order in the input and follows every fixed value', () => {
  const first = stage();
  const a = hashOf(init(first));
  const reordered = stage();
  reordered.input.source.file = first.input.source.file;
  reordered.input.turns = reordered.input.turns.map((turn) => ({ inputs: turn.inputs, mode: turn.mode, key: turn.key }));
  assert.equal(hashOf(init(reordered)), a, 'the same plan with its fields in another order must keep its hash');
  const partChanged = stage();
  partChanged.input.source.file = first.input.source.file;
  partChanged.input.turns[1].part = 'half';
  assert.notEqual(hashOf(init(partChanged)), a, 'a changed part must change the hash');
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

test('approve refuses an unknown plan, an unknown kind and empty evidence', () => {
  const staged = stage();
  const hash = hashOf(init(staged));
  refused(cli(scriptsDir, ['approve', '--run', staged.dir, '--plan', 'r9', '--hash', hash, '--kind', 'user-plan', '--evidence', 'x']), /holds no plan r9/, 'unknown plan');
  assert.equal(approve(staged, hash, scriptsDir, { kind: 'whim' }).status, 64);
  assert.equal(approve(staged, hash, scriptsDir, { evidence: '  ' }).status, 64);
  assert.equal(state.readRecords(ledgerOf(staged)).length, 1);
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

test('a step takes an auto mode from the document item it comes from', () => {
  const staged = stageSteps(autoDoc, twoSteps, twoItems, twoTurns);
  assert.equal(init(staged).status, 0);
  const plan = state.readRecords(ledgerOf(staged))[0].record.plan;
  assert.deepEqual(plan.items.map((item) => item.origins), [[1], [2]]);
});

test('a step cannot take an auto mode from another document item than the one it comes from', () => {
  const staged = stageSteps(autoDoc, twoSteps, [twoItems[0], { mode: 'auto-execute', turns: ['02'] }], [twoTurns[0], { ...twoTurns[1], mode: 'auto-execute' }]);
  refused(init(staged), /item 2 is auto-execute, but the document carries no auto-execute mark for it/, 'auto mode moved to item 2');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('an auto item whose step names no origin is refused', () => {
  const staged = stageSteps(autoDoc, lf('# S', '1. fix a', '2. review b (split: context)', '   split-reason: reads other files'), twoItems, twoTurns);
  refused(init(staged), /item 1 is auto-execute, but the document carries no auto-execute mark for it/, 'no origin');
});

test('a step merging an auto item with a plain one is refused whatever mode it runs in', () => {
  const merged = stageSteps(autoDoc, lf('# S', '1. fix a and review b (from: 1, 2)'), [{ mode: 'execute', turns: ['01'] }], [{ key: '01', mode: 'execute', inputs: [] }]);
  refused(init(merged), /item 1 merges document items with different auto modes/, 'merged auto and plain');
});

test('control: without the every-origin comparison an auto mode moved to another item is accepted', () => {
  const dir = mutantScripts('plan_ops.js', '(number) => autoOf(from, number) === `mode ${row.mode}`', '(number) => true');
  const staged = stageSteps(autoDoc, twoSteps, [twoItems[0], { mode: 'auto-execute', turns: ['02'] }], [twoTurns[0], { ...twoTurns[1], mode: 'auto-execute' }]);
  assert.equal(init(staged, dir).status, 0);
});

test('control: without the merge check an auto item merged with a plain one is accepted', () => {
  const dir = mutantScripts('plan_ops.js', 'if (new Set(autos).size > 1)', 'if (false)');
  const merged = stageSteps(autoDoc, lf('# S', '1. fix a and review b (from: 1, 2)'), [{ mode: 'execute', turns: ['01'] }], [{ key: '01', mode: 'execute', inputs: [] }]);
  assert.equal(init(merged, dir).status, 0);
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

test('an interactive item is listed as not run', () => {
  const staged = stage(lf('# Plan', '1. survey the layout', '2. discuss the options', '3. review the change'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
  });
  assert.match(init(staged).out, /\| 2: discuss the options \| — \| discuss \/ not run \|/);
});

test('a split item lists each of its parts in the table', () => {
  const staged = stage(lf('# Plan', '1. survey the layout'), {
    items: [{ mode: 'survey', turns: ['01', '02'] }],
    turns: [{ key: '01', mode: 'survey', part: 'north', inputs: [] }, { key: '02', mode: 'survey', part: 'south', inputs: [] }],
  });
  const out = init(staged).out;
  assert.match(out, /\| north \|/);
  assert.match(out, /\| south \|/);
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

test('a plan that was only initialised is not a run of the same todolist', () => {
  const first = stage();
  init(first);
  const second = stage(undefined, {}, sameDir(first, 'run2'));
  const result = init(second);
  assert.match(result.out, /Same todolist: none/);
  assert.equal(approve(second, hashOf(result)).status, 0);
});

test('an automatic start stops for a human when the todolist already has a started run, shown or not', () => {
  const first = stage();
  approve(first, hashOf(init(first)));
  const second = stage(undefined, { auto: 2 }, sameDir(first, 'run2'));
  const hash = hashOf(init(second));
  refused(approve(second, hash, scriptsDir, { kind: 'auto-invocation' }), /needs-human: .*already has a started run/, 'automatic start');
});

test('init fixes the --auto setting in the hashed plan and refuses anything but a count', () => {
  const automatic = stage(undefined, { auto: 2 });
  const result = init(automatic);
  assert.equal(result.status, 0, result.err);
  const row = state.readRecords(ledgerOf(automatic))[0].record;
  assert.equal(row.plan.auto, 2);
  assert.equal(state.planHash(row.plan), hashOf(result));
  assert.match(result.out, /Automatic: --auto=2/);
  const plain = stage();
  const plainResult = init(plain);
  assert.equal(state.readRecords(ledgerOf(plain))[0].record.plan.auto, null);
  assert.match(plainResult.out, /Automatic: none/);
  for (const bad of [-1, 1.5, '2', true]) assert.equal(init(stage(undefined, { auto: bad })).status, 64, `auto ${JSON.stringify(bad)}`);
});

test('init fixes the --decider setting in the hashed plan, human unless the launch says llm', () => {
  const llm = stage(undefined, { decider: 'llm' });
  const result = init(llm);
  assert.equal(result.status, 0, result.err);
  const row = state.readRecords(ledgerOf(llm))[0].record;
  assert.equal(row.plan.decider, 'llm');
  assert.equal(state.planHash(row.plan), hashOf(result));
  assert.match(result.out, /Decider: llm/);
  const plain = stage();
  const plainResult = init(plain);
  assert.equal(state.readRecords(ledgerOf(plain))[0].record.plan.decider, 'human');
  assert.match(plainResult.out, /Decider: human/);
  for (const bad of ['LLM', 'model', '', true, null]) assert.equal(init(stage(undefined, { decider: bad })).status, 64, `decider ${JSON.stringify(bad)}`);
});

test('an automatic start needs a plan launched with --auto', () => {
  const plain = stage();
  refused(approve(plain, hashOf(init(plain)), scriptsDir, { kind: 'auto-invocation' }), /not launched with --auto/, 'automatic start without --auto');
  assert.equal(state.readRecords(ledgerOf(plain)).length, 1);
  const zero = stage(undefined, { auto: 0 });
  assert.equal(approve(zero, hashOf(init(zero)), scriptsDir, { kind: 'auto-invocation' }).status, 0);
});

test('control: without the --auto check a plan launched without it starts automatically', () => {
  const dir = mutantScripts('plan_ops.js', 'if (kind === "auto-invocation" && found.plan.auto === null)', 'if (false)');
  const plain = stage();
  assert.equal(approve(plain, hashOf(init(plain)), dir, { kind: 'auto-invocation' }).status, 0);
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

test('control: without the after-presentation check a run started later does not stop the approval', () => {
  const dir = mutantScripts('plan_ops.js', 'if (late !== undefined)', 'if (false)');
  const first = stage();
  const firstHash = hashOf(init(first));
  const second = stage(undefined, {}, sameDir(first, 'run2'));
  const secondHash = hashOf(init(second));
  approve(first, firstHash);
  assert.equal(approve(second, secondHash, dir).status, 0);
});

test('control: without the automatic-start check a started run does not stop an automatic approval', () => {
  const dir = mutantScripts('plan_ops.js', 'if (kind === "auto-invocation" && started.length > 0)', 'if (false)');
  const first = stage();
  approve(first, hashOf(init(first)));
  const second = stage(undefined, { auto: 2 }, sameDir(first, 'run2'));
  const hash = hashOf(init(second));
  assert.equal(approve(second, hash, dir, { kind: 'auto-invocation' }).status, 0);
});

const parallelItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02', '04'] }, { mode: 'review-dev', turns: ['03'] }];
const parallelTurns = [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'], part: 'a' },
  { key: '04', mode: 'execute', inputs: ['01'], part: 'b' },
  { key: '03', mode: 'review-dev', inputs: ['02', '04'] },
];
const planOf = (staged) => state.readRecords(ledgerOf(staged))[0].record.plan;

test('without groups every turn runs alone, in plan order', () => {
  const staged = stage();
  init(staged);
  assert.deepEqual(planOf(staged).groups, [['01'], ['02'], ['03']]);
});

test('explicit groups put turns that may run together in one group and change the hash', () => {
  const grouped = stage(undefined, { items: parallelItems, turns: parallelTurns, groups: [['01'], ['02', '04'], ['03']] });
  const together = hashOf(init(grouped));
  assert.deepEqual(planOf(grouped).groups, [['01'], ['02', '04'], ['03']]);
  const alone = stage(undefined, { items: parallelItems, turns: parallelTurns });
  assert.notEqual(hashOf(init(alone)), together, 'the grouping is part of what was approved');
});

const badGroups = [
  ['a turn left out of the groups', [['01'], ['02', '04']], /turn 03 is in no group/],
  ['a turn in two groups', [['01'], ['02', '04'], ['03'], ['02']], /turn 02 is in two groups/],
  ['a group naming an unknown turn', [['01'], ['02', '04'], ['03'], ['09']], /a group names turn 09, which the plan does not define/],
  ['an empty group', [['01'], [], ['02', '04'], ['03']], /a group is empty/],
  ['an input in the same group', [['01', '02'], ['04'], ['03']], /turn 02 takes input 01 from the same or a later group/],
  ['an input in a later group', [['02', '04'], ['01'], ['03']], /turn 02 takes input 01 from the same or a later group/],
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

test('the table names the group of every turn', () => {
  const staged = stage(undefined, { items: parallelItems, turns: parallelTurns, groups: [['01'], ['02', '04'], ['03']] });
  const out = init(staged).out;
  assert.match(out, /\| 02 \| execute \|.*\| 2 \|\s*$/m);
  assert.match(out, /\| 04 \| execute \|.*\| 2 \|\s*$/m);
  assert.match(out, /\| 03 \| review-dev \|.*\| 3 \|\s*$/m);
});

test('control: without the same-group check an input inside its own group is accepted', () => {
  const dir = mutantScripts('plan_ops.js', 'if (groupOf.get(input) >= groupOf.get(turn.key))', 'if (false)');
  const staged = stage(undefined, { items: parallelItems, turns: parallelTurns, groups: [['01', '02'], ['04'], ['03']] });
  assert.equal(init(staged, dir).status, 0);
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

test('a project a turn names is resolved once and stored in the plan', () => {
  const ws = makeWorkspace(true);
  const staged = stage(undefined, withProject(slashed(ws)));
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const plan = planOf(staged);
  assert.deepEqual(Object.keys(plan.projects), ['proj']);
  assert.equal(plan.projects.proj.index, slashed(path.join(ws, '_projects', 'proj', 'index.md')));
  assert.equal(plan.projects.proj.rules, slashed(path.join(ws, '_projects', 'proj', 'rules.md')));
  assert.match(result.out, /\| proj \|/);
});

test('a project without a rules file resolves with rules null', () => {
  const staged = stage(undefined, withProject(slashed(makeWorkspace(false))));
  init(staged);
  assert.equal(planOf(staged).projects.proj.rules, null);
});

test('the name none means no project and resolves nothing', () => {
  const staged = stage(undefined, withProject(slashed(makeWorkspace()), 'none'));
  assert.equal(init(staged).status, 0);
  assert.deepEqual(planOf(staged).projects, {});
  assert.equal(planOf(staged).turns[1].project, null);
});

test('an unknown project and a project with no workspace are refused and leave no history', () => {
  const unknown = stage(undefined, withProject(slashed(makeWorkspace()), 'nope'));
  refused(init(unknown), /no-project nope/, 'unknown project');
  assert.equal(fs.existsSync(ledgerOf(unknown)), false);
  const noWs = stage(undefined, { turns: withProject('x').turns });
  assert.equal(init(noWs).status, 64);
  assert.equal(fs.existsSync(ledgerOf(noWs)), false);
});

test('control: without the resolution a named project is left out of the plan', () => {
  const dir = mutantScripts('plan_ops.js', 'if (resolved.failure !== undefined)', 'if (false)');
  const staged = stage(undefined, withProject(slashed(makeWorkspace()), 'nope'));
  assert.doesNotMatch(init(staged, dir).err, /no-project nope/, 'only the resolution check turns an unknown project into this refusal');
});

function mutantScripts(file, original, replacement) {
  const source = fs.readFileSync(path.join(scriptsDir, file), 'utf8');
  assert.equal(source.includes(original), true, `the mutation target is missing: ${original}`);
  const dir = path.join(root, `mutant${++counter}`);
  fs.mkdirSync(dir);
  for (const name of fs.readdirSync(scriptsDir)) {
    if (name.endsWith('.js') || name.endsWith('.json')) fs.copyFileSync(path.join(scriptsDir, name), path.join(dir, name));
  }
  fs.writeFileSync(path.join(dir, file), source.replace(original, () => replacement));
  return dir;
}

test('control: without the hash comparison a wrong hash starts the plan', () => {
  const dir = mutantScripts('plan_ops.js', 'if (hash !== found.hash)', 'if (false)');
  const staged = stage();
  init(staged);
  assert.equal(approve(staged, '0'.repeat(64), dir).status, 0);
});

test('control: without the source check an edited source is approved', () => {
  const dir = mutantScripts('plan_ops.js', 'if (currentSha256(found.plan.source) !== found.plan.source.sha256)', 'if (false)');
  const staged = stage();
  const hash = hashOf(init(staged));
  fs.appendFileSync(staged.file, '4. one more step\n');
  assert.equal(approve(staged, hash, dir).status, 0);
});

test('control: without the mode comparison a turn can take another item\'s mode', () => {
  const dir = mutantScripts('plan_ops.js', 'baseMode(turn.mode) !== baseMode(row.mode)', 'false');
  const staged = stage();
  staged.input.turns[2].mode = 'execute';
  assert.equal(init(staged, dir).status, 0);
});

test('control: without the mark check an unmarked auto item is accepted', () => {
  const dir = mutantScripts('plan_ops.js', '&& !carried(row)', '&& false');
  const staged = stage();
  staged.input.items[1].mode = 'auto-execute';
  staged.input.turns[1].mode = 'auto-execute';
  assert.equal(init(staged, dir).status, 0);
});

test('control: without the existing-start check the claim alone still refuses a repeat', () => {
  const dir = mutantScripts('plan_ops.js', 'if (holds(replay(entries), "start", planId))', 'if (false)');
  const staged = stage();
  const hash = hashOf(init(staged));
  approve(staged, hash, dir);
  refused(approve(staged, hash, dir), /another start of plan r0 was recorded first/, 'claim as the last line of defence');
});

test('control: a claim that does not replay lets a second approve start the plan again', () => {
  const dir = mutantScripts('run_state.js', 'const won = replayed.valid.has(id);', 'const won = true;');
  const staged = stage();
  const hash = hashOf(init(staged));
  const bypass = mutantScripts('plan_ops.js', 'if (holds(replay(entries), "start", planId))', 'if (false)');
  fs.copyFileSync(path.join(dir, 'run_state.js'), path.join(bypass, 'run_state.js'));
  approve(staged, hash, bypass);
  assert.equal(approve(staged, hash, bypass).status, 0);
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

test('a continuing init refused for a file already in its run directory claims nothing, so the run stays free to continue', () => {
  const prior = started({ auto: 2 });
  askToReplan(prior);
  for (const [name, text] of [['resolutions.jsonl', ''], ['policy.jsonl', ''], ['r1-task-sources.json', '{}\n']]) {
    const blocked = stageContinue(prior);
    fs.writeFileSync(path.join(blocked.dir, name), text);
    refused(init(blocked), /already exists/, `${name} left in the run directory`);
    assert.equal(continueClaims(prior).length, 0, `${name}: the refused init claimed the continuation`);
  }
  assert.equal(init(stageContinue(prior)).status, 0);
  assert.equal(continueClaims(prior).length, 1);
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

test('a run that did not re-plan, or whose ledger does not read, cannot be continued', () => {
  const prior = started();
  refused(init(stageContinue(prior)), /did not re-plan/, 'no replan');
  const broken = started();
  askToReplan(broken);
  fs.appendFileSync(ledgerOf(broken), 'not json\n');
  refused(init(stageContinue(broken)), /not valid JSON/, 'unreadable ledger');
});

test('a continuing plan takes --auto from the run it continues and its steps from the same document', () => {
  const prior = started();
  askToReplan(prior);
  assert.equal(init(stageContinue(prior, { extra: { auto: 2 } })).status, 64);
  const otherRoot = path.join(path.dirname(prior.dir), `other${++counter}.md`);
  fs.writeFileSync(otherRoot, lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'));
  refused(init(stageContinue(prior, { root: otherRoot })), /document of the run it continues/, 'another document');
});

test('a continuing plan takes --decider from the run it continues', () => {
  const prior = started({ decider: 'llm' });
  recorded(prior, { kind: 'interrupt', evidence: 'user message: add a step first' });
  assert.equal(nextOf(prior).action, 'replan');
  assert.equal(init(stageContinue(prior, { extra: { decider: 'human' } })).status, 64);
  const next = stageContinue(prior);
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(state.readRecords(ledgerOf(next))[0].record.plan.decider, 'llm');
  assert.match(result.out, /Decider: llm/);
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

test('a continuation of an unchanged document has no warning', () => {
  const prior = started({ auto: 2 });
  askToReplan(prior);
  const next = stageContinue(prior);
  assert.equal(init(next).status, 0);
  assert.deepEqual(state.readRecords(ledgerOf(next))[0].record.plan.continues.ambiguous, []);
});

test('after the document changed an unresolved gate is still to be carried, and its held work is named as unmatched', () => {
  const prior = started(HELD);
  askToReplan(prior);
  fs.appendFileSync(prior.file, '4. one more step\n');
  refused(init(stageContinue(prior)), /leaves the gate 02 unresolved/, 'gate dropped');
  refused(init(stageContinue(prior, { gates: [{ target: '02', holds: ['03'], carries: '09' }] })), /carries 09, which is no unresolved gate/, 'unknown gate');
  const carried = stageContinue(prior, { gates: [{ target: '02', holds: ['03'], carries: '02' }] });
  const result = init(carried);
  assert.equal(result.status, 0, result.err);
  const notes = state.readRecords(ledgerOf(carried))[0].record.plan.continues.ambiguous;
  assert.equal(notes.some((note) => CHANGED_NOTE.test(note)), true);
  assert.equal(notes.some((note) => /gate 02/.test(note) && /turn 03/.test(note)), true, 'the gate and the work it held are named');
});

test('after the document changed the held work is not compared by item number, so a gate that holds less is not refused', () => {
  const prior = started(HELD);
  askToReplan(prior);
  fs.appendFileSync(prior.file, '4. one more step\n');
  const four = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), ...SPLIT('4. write the notes', 3));
  const fourItems = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }];
  const fourTurns = [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['02'] }];
  const partial = stageContinue(prior, { steps: four, items: fourItems, turns: fourTurns, gates: [{ target: '02', holds: ['04'], carries: '02' }] });
  partial.input.groups = [['01'], ['02'], ['03', '04']];
  assert.equal(init(partial).status, 0);
});

test('a continuation of another file is still refused after the document changed', () => {
  const prior = started();
  askToReplan(prior);
  fs.appendFileSync(prior.file, '4. one more step\n');
  const otherRoot = path.join(path.dirname(prior.dir), `other${++counter}.md`);
  fs.writeFileSync(otherRoot, lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'));
  refused(init(stageContinue(prior, { root: otherRoot })), /document of the run it continues/, 'another document');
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

test('the runs a plan continues are not runs of the same todolist, and an automatic continuation needs the re-plan to grant it', () => {
  const granted = started({ auto: 2 }, 'auto-invocation');
  askToReplan(granted);
  const next = stageContinue(granted);
  const result = init(next);
  assert.match(result.out, /Same todolist: none/);
  assert.equal(approveAs(next, hashOf(result), 'r1', 'auto-invocation').status, 0);
  const spent = started({ auto: 0 }, 'auto-invocation');
  askToReplan(spent);
  const waiting = stageContinue(spent);
  const waitingHash = hashOf(init(waiting));
  refused(approveAs(waiting, waitingHash, 'r1', 'auto-invocation'), /re-plan .* was not granted/, 'no automatic re-plan left');
  assert.equal(approveAs(waiting, waitingHash, 'r1', 'user-plan').status, 0);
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

  test(`a run of another task is not the same todolist even with the same Next Steps (${mode})`, () => {
    const first = stageTask(taskFileOf(), { mode });
    approve(first, hashOf(init(first)));
    const second = stageTask(taskFileOf(), { mode, at: sameDir(first, 'run2') });
    assert.match(init(second).out, /Same todolist: none/);
  });

  test(`a fresh launch on a task whose earlier run re-planned and was not continued is refused after the Next Steps changed (${mode})`, () => {
    const task = taskFileOf();
    const prior = stageTask(task, { mode });
    const presented = init(prior);
    assert.equal(presented.status, 0, presented.err);
    assert.equal(approve(prior, hashOf(presented)).status, 0);
    askToReplan(prior);
    fs.writeFileSync(task, taskText(...THREE_STEPS, 'write the notes'));
    const fresh = stageTask(task, { mode, at: sameDir(prior, 'run2'), extra: true });
    refused(init(fresh), new RegExp(`re-planned and not continued: ${escaped(slashed(prior.dir))}`), 'fresh launch on the edited task');
  });
}

test('a run that read a task is continued through a steps.md of the same task, and the edited Next Steps is a changed document', () => {
  const task = taskFileOf();
  const prior = stageTask(task);
  const presented = init(prior);
  assert.equal(approve(prior, hashOf(presented)).status, 0);
  askToReplan(prior);
  fs.writeFileSync(task, taskText(...THREE_STEPS, 'write the notes'));
  const next = stageTask(task, { mode: 'steps', at: sameDir(prior, 'run2') });
  next.input.continues = slashed(prior.dir);
  next.input.plan = 'r1';
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const continues = state.readRecords(ledgerOf(next))[0].record.plan.continues;
  assert.equal(continues.run, slashed(prior.dir));
  assert.equal(continues.ambiguous.some((note) => CHANGED_NOTE.test(note)), true);
  assert.match(result.out, /Same todolist: none/);
});

test('a continuation of a task run that left the Next Steps as they were has no changed-document warning', () => {
  const task = taskFileOf();
  const prior = stageTask(task, { mode: 'steps' });
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  askToReplan(prior);
  const next = stageTask(task, { mode: 'steps', at: sameDir(prior, 'run2') });
  next.input.continues = slashed(prior.dir);
  next.input.plan = 'r1';
  assert.equal(init(next).status, 0);
  assert.deepEqual(state.readRecords(ledgerOf(next))[0].record.plan.continues.ambiguous, []);
});

test('a task whose Next Steps are bullets is continued: its steps.md names the bullets by number, and an unchanged task is no changed document', () => {
  const task = path.join(root, `task${++counter}.md`);
  fs.writeFileSync(task, lf('# Task', '', '## Next Steps', '', ...THREE_STEPS.map((text) => `- ${text}`), '', '<!-- @log:begin -->', '<!-- @log:end -->'));
  const prior = stageTask(task);
  assert.equal(approve(prior, hashOf(init(prior))).status, 0);
  askToReplan(prior);
  const next = stageTask(task, { mode: 'steps', at: sameDir(prior, 'run2') });
  next.input.continues = slashed(prior.dir);
  next.input.plan = 'r1';
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.deepEqual(state.readRecords(ledgerOf(next))[0].record.plan.continues.ambiguous, []);
  assert.equal(approveAs(next, hashOf(result), 'r1', 'user-plan').status, 0);
});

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

test('a gate with no target carries only a gate whose target was already finished', () => {
  const prior = started(HELD);
  askToReplan(prior);
  refused(init(stageContinue(prior, { gates: [{ target: null, holds: ['03'], carries: '02' }] })), /target was not finished/, 'targetless gate on unfinished work');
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

test('control: without the continuation claim a run is continued twice', () => {
  const bypass = mutantScripts('plan_ops.js', 'if (!continued.won)', 'if (false)');
  const file = path.join(bypass, 'plan_ops.js');
  fs.writeFileSync(file, fs.readFileSync(file, 'utf8').replace('if (holds(prior.replayed, "continue", prior.planId))', () => 'if (false)'));
  const prior = started();
  askToReplan(prior);
  assert.equal(init(stageContinue(prior), bypass).status, 0);
  assert.equal(init(stageContinue(prior), bypass).status, 0);
});

test('control: without the held-work check a carried gate may leave the held work outside it', () => {
  const dir = mutantScripts('plan_ops.js', 'if (!gate.holds.includes(turn.key)) refuse(', 'if (false) refuse(');
  const prior = started(HELD);
  askToReplan(prior);
  const four = lf('# Steps', '1. survey c instead (from: 1)', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3), ...SPLIT('4. write the notes', 3));
  const partial = stageContinue(prior, {
    steps: four,
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }, { mode: 'review-dev', turns: ['04'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'] }, { key: '03', mode: 'review-dev', inputs: ['02'] }, { key: '04', mode: 'review-dev', inputs: ['02'] }],
    gates: [{ target: '02', holds: ['04'], carries: '02' }],
  });
  partial.input.groups = [['01'], ['02'], ['03', '04']];
  assert.equal(init(partial, dir).status, 0);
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

test('a turn that names no document item is not matched against an unresolved gate and stops the automatic start', () => {
  const prior = started({ ...HELD, auto: 2 }, 'auto-invocation');
  askToReplan(prior);
  const next = stageContinue(prior, {
    steps: lf('# Steps', '1. survey c instead', ...SPLIT('2. implement the fix', 2), ...SPLIT('3. review the change', 3)),
    gates: [{ target: '02', holds: ['03'], carries: '02' }],
  });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /Warning: turn 01 names no document item/);
  refused(approveAs(next, hashOf(result), 'r1', 'auto-invocation'), /cannot be matched/, 'automatic start with an unmatched turn');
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

test('a step that keeps its origin and also names the answer is grounded in both', () => {
  const prior = started({ auto: 2 }, 'auto-invocation');
  askToReplan(prior);
  const next = stageAdded(prior, { first: ' (basis: decision:01#1)', mark: ' (from: 3)' });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  const plan = planOfRun(next);
  assert.deepEqual([plan.items[0].origins, plan.items[0].bases], [[1], ['decision:01#1']]);
  assert.deepEqual(plan.continues.grounds.map((entry) => entry.item), [1]);
  assert.deepEqual(plan.continues.ambiguous, []);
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

function workDirectory(withGit) {
  const dir = path.join(root, `ws${++counter}`);
  fs.mkdirSync(dir, { recursive: true });
  if (withGit) {
    const git = (...args) => assert.equal(spawnSync('git', ['-c', 'user.name=t', '-c', 'user.email=t@example.invalid', ...args], { cwd: dir, encoding: 'utf8' }).status, 0);
    git('init', '-q');
    fs.writeFileSync(path.join(dir, 'a.txt'), 'one\n');
    git('add', '.');
    git('commit', '-q', '-m', 'base');
  }
  return slashed(dir);
}

test('init fixes the work place in the hashed plan and the table names it', () => {
  const ws = workDirectory(false);
  const staged = stage(undefined, { ws });
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const plan = planOfRun(staged);
  assert.equal(plan.ws, slashed(path.resolve(ws)));
  assert.match(result.out, new RegExp(`Work place: ${escaped(slashed(path.resolve(ws)))}`));
  assert.notEqual(state.planHash(plan), state.planHash({ ...plan, ws: null }), 'the work place is part of the hashed plan');
  const bare = stage();
  const bareResult = init(bare);
  assert.equal(bareResult.status, 0, bareResult.err);
  assert.equal(planOfRun(bare).ws, null);
  assert.equal(/Work place:/.test(bareResult.out), false);
});

test('a work place that is not a directory is refused and leaves no history', () => {
  const staged = stage(undefined, { ws: slashed(path.join(root, `missing${++counter}`)) });
  refused(init(staged), /ws .* is not a directory/, 'a missing work place');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('the table says where the changed files of an editing step are observed, or warns that they cannot be', () => {
  const bare = init(stage());
  assert.match(bare.out, /Warning: the changed files of turn 02 cannot be observed \(the plan names no work place \(ws\)\)/);
  assert.equal(/Changed files:/.test(bare.out), false);
  const repo = workDirectory(true);
  const observed = init(stage(undefined, { ws: repo }));
  assert.equal(observed.status, 0, observed.err);
  assert.match(observed.out, /Changed files: observed in /);
  assert.equal(/cannot be observed/.test(observed.out), false);
  const ceiling = process.env.GIT_CEILING_DIRECTORIES;
  process.env.GIT_CEILING_DIRECTORIES = slashed(root);
  try {
    const outside = init(stage(undefined, { ws: workDirectory(false) }));
    assert.match(outside.out, /Warning: the changed files of turn 02 cannot be observed \(git rev-parse failed/);
  } finally {
    if (ceiling === undefined) delete process.env.GIT_CEILING_DIRECTORIES;
    else process.env.GIT_CEILING_DIRECTORIES = ceiling;
  }
  const readOnly = stage(lf('# Plan', '1. survey a'), { items: [{ mode: 'survey', turns: ['01'] }], turns: [{ key: '01', mode: 'survey', inputs: [] }] });
  const quiet = init(readOnly);
  assert.equal(/changed files|Changed files/.test(quiet.out), false, 'a plan with no editing step says nothing about changed files');
});

test('a continuing plan fixes the work place it names, not the one of the run it continues', () => {
  const prior = started({ ws: workDirectory(false) });
  askToReplan(prior);
  const ws = workDirectory(false);
  const next = stageContinue(prior, { extra: { ws } });
  const result = init(next);
  assert.equal(result.status, 0, result.err);
  assert.equal(planOfRun(next).ws, slashed(path.resolve(ws)));
  assert.notEqual(planOfRun(next).ws, planOfRun(prior).ws);
});

const forecastOf = (result) => {
  const line = result.out.split('\n').find((entry) => entry.startsWith('Cost forecast:'));
  assert.notEqual(line, undefined, 'the table has no cost forecast line');
  return line;
};

test('the table counts what the plan will launch before anything runs', () => {
  const result = init(stage());
  assert.equal(result.status, 0, result.err);
  assert.equal(forecastOf(result), 'Cost forecast: source items 3, plan steps 3, delegations 3, parent steps 0, conditional 0, groups 3, step-design launches used 0');
});

test('merged steps count fewer plan steps than source items, and the kept table holds the same line', () => {
  const staged = stageSteps(lf('# Plan', '1. survey a', '2. review b'), lf('# S', '1. do both (from: 1, 2)'), [{ mode: 'execute', turns: ['01'] }], [{ key: '01', mode: 'execute', inputs: [] }]);
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.equal(forecastOf(result), 'Cost forecast: source items 2, plan steps 1, delegations 1, parent steps 0, conditional 0, groups 1, step-design launches used 0');
  assert.equal(fs.readFileSync(path.join(staged.dir, 'r0-table.md'), 'utf8').includes(forecastOf(result)), true);
});

test('a parent step is counted apart from the delegations, and a group of two turns is one group', () => {
  const parent = stage(lf('# Plan', '1. survey a', '2. commit it'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: null, inputs: ['01'] }],
  });
  assert.equal(forecastOf(init(parent)), 'Cost forecast: source items 2, plan steps 2, delegations 1, parent steps 1, conditional 0, groups 2, step-design launches used 0');
  const grouped = stage(lf('# Plan', '1. survey a', '2. survey b', '3. review both'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'survey', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'survey', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['01', '02'] }],
    groups: [['01', '02'], ['03']],
  });
  assert.match(forecastOf(init(grouped)), /delegations 3, parent steps 0, conditional 0, groups 2,/);
});

test('a step split across turns is one plan step with several delegations, and an interactive step launches nothing', () => {
  const split = stage(lf('# Plan', '1. survey the layout'), {
    items: [{ mode: 'survey', turns: ['01', '02'] }],
    turns: [{ key: '01', mode: 'survey', part: 'north', inputs: [] }, { key: '02', mode: 'survey', part: 'south', inputs: [] }],
    groups: [['01', '02']],
  });
  assert.equal(forecastOf(init(split)), 'Cost forecast: source items 1, plan steps 1, delegations 2, parent steps 0, conditional 0, groups 1, step-design launches used 0');
  const interactive = stage(lf('# Plan', '1. survey the layout', '2. discuss the options', '3. review the change'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['01'] }],
  });
  assert.equal(forecastOf(init(interactive)), 'Cost forecast: source items 3, plan steps 3, delegations 2, parent steps 0, conditional 0, groups 2, step-design launches used 0');
});

test('the launches of the step-design child already made in the run directory are counted, and nothing else is', () => {
  const staged = stage();
  fs.writeFileSync(path.join(staged.dir, 'step-design-1.json'), `${JSON.stringify({ record: 'step-design-launch', attempt: 1 })}\n`);
  fs.writeFileSync(path.join(staged.dir, 'step-design-2.json'), `${JSON.stringify({ record: 'step-design-launch', attempt: 2 })}\n`);
  fs.writeFileSync(path.join(staged.dir, 'step-design-1-reply.md'), 'reply\n');
  fs.writeFileSync(path.join(staged.dir, 'step-design-3.json'), `${JSON.stringify({ record: 'something-else' })}\n`);
  fs.writeFileSync(path.join(staged.dir, 'step-design-4.json'), 'not json\n');
  fs.writeFileSync(path.join(staged.dir, 'step-design-copy.json'), `${JSON.stringify({ record: 'step-design-launch', attempt: 9 })}\n`);
  assert.match(forecastOf(init(staged)), /step-design launches used 2$/);
});

test('a parent step runs alone in its group', () => {
  const staged = stage(lf('# Plan', '1. survey a', '2. commit it'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: null, inputs: [] }],
    groups: [['01', '02']],
  });
  refused(init(staged), /turn 02 is a parent step and must be alone in its group/, 'a parent step beside another turn');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
  const alone = stage(lf('# Plan', '1. survey a', '2. commit it'), {
    items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: null, inputs: [] }],
    groups: [['01'], ['02']],
  });
  assert.equal(init(alone).status, 0);
});

test('a delegated turn cannot take the output of a parent step, which has no deliverable to read', () => {
  const staged = stage(lf('# Plan', '1. commit it', '2. review it'), {
    items: [{ mode: null, turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }],
    turns: [{ key: '01', mode: null, inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }],
  });
  refused(init(staged), /turn 02 takes input 01, a parent step with no deliverable to read/, 'an input from a parent step');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('a basis in a plan that continues no run is refused', () => {
  const staged = stageSteps(lf('# Plan', '1. survey', '2. review'), lf('# S', '1. survey (from: 1) (basis: interrupt)', '2. review (from: 2) (split: context)', '   split-reason: reads other files'), [{ mode: 'survey', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }], [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }]);
  refused(init(staged), /names a basis, but this plan continues no run/, 'basis without a continuation');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

const CC_HOST = { harness: 'cc', agent: 'orchestrator-turn', deadline: 1800 };
const CC_SELECTION = { source: 'skill', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'sonnet', thinking: { state: 'undisclosed' }, grounds: 'profile pro' };
const DEEP = { ...PI_SELECTION, source: 'runtime', request: '--model slot ultra', model: 'pi-claude-agent-sdk/opus', thinking: { state: 'fixed', value: 'xhigh' }, resolutionRef: 'host-ref-deep', grounds: 'profile ultra' };

test('init fixes the host, the default agent, the selections and each turn\'s deadline in the hashed plan', () => {
  const staged = stage();
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const plan = state.readRecords(ledgerOf(staged))[0].record.plan;
  assert.deepEqual(plan.host, { harness: 'pi', agent: 'general-purpose' });
  assert.deepEqual(Object.keys(plan.selections), ['pro']);
  assert.deepEqual(plan.selections.pro, PI_SELECTION);
  assert.deepEqual(plan.turns.map((turn) => [turn.selection, turn.deadline]), [['pro', 1800], ['pro', 1800], ['pro', 1800]]);
});

test('the plan hash follows the resolution reference, the model, the thinking, the match, a deadline and the default agent', () => {
  const base = stage();
  const a = hashOf(init(base));
  const changes = [
    ['the resolution reference', (i) => { i.selections = { pro: { ...PI_SELECTION, resolutionRef: 'host-ref-y' } }; }],
    ['the model', (i) => { i.selections = { pro: { ...PI_SELECTION, model: 'pi-claude-agent-sdk/opus' } }; }],
    ['the thinking', (i) => { i.selections = { pro: { ...PI_SELECTION, thinking: { state: 'fixed', value: 'low' } } }; }],
    ['the match', (i) => { i.selections = { pro: { ...PI_SELECTION, match: 'alias' } }; }],
    ['a deadline', (i) => { i.turns[1].deadline = 900; }],
    ['the default agent', (i) => { i.host = { harness: 'pi', agent: 'other', deadline: 1800 }; }],
  ];
  for (const [label, change] of changes) {
    const staged = stage();
    staged.input.source.file = base.input.source.file;
    change(staged.input);
    assert.notEqual(hashOf(init(staged)), a, `${label} must change the hash`);
  }
});

test('the plan table names the route, each selection, and the model and deadline of every turn', () => {
  const staged = stage();
  staged.input.selections = { pro: PI_SELECTION, deep: DEEP };
  staged.input.turns[1].selection = 'deep';
  staged.input.turns[1].deadline = 900;
  const table = init(staged).out;
  assert.match(table, /\| Agent \| Model \| Deadline \|/);
  assert.match(table, /\| 01 \| survey \| .* \| default \| pro: pi-claude-agent-sdk\/sonnet \(exact; thinking high\) \| 1800s \|/);
  assert.match(table, /\| 02 \| execute \| .* \| default \| deep: pi-claude-agent-sdk\/opus \(exact; thinking xhigh\) \| 900s \|/);
  assert.match(table, /Route: native subagent on Pi \(available\); default agent general-purpose/);
  assert.match(table, /Selection deep: pi-claude-agent-sdk\/opus \(exact; thinking xhigh\); runtime request "--model slot ultra"; harness-ref; resolution host-ref-deep/);
  assert.equal(table.includes('Not shown: model'), false);
  assert.equal(table.includes('Warning: selection'), false);
});

test('a Claude Code plan names the model alias and says its thinking is undisclosed', () => {
  const staged = stage(undefined, { host: CC_HOST, selections: { pro: CC_SELECTION } });
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /Route: native subagent on Claude Code \(available\); default agent orchestrator-turn/);
  assert.match(result.out, /\| 01 \| survey \| .* \| default \| pro: sonnet \(exact; thinking undisclosed\) \| 1800s \|/);
  assert.match(result.out, /Selection pro: sonnet \(exact; thinking undisclosed\); skill request "\(default profile\)"; harness-ref\n/);
});

test('init writes the evidence of each selection from the plan: one line each, with the turns that use it', () => {
  const staged = stage();
  staged.input.selections = { pro: PI_SELECTION, deep: DEEP };
  staged.input.turns[2].selection = 'deep';
  assert.equal(init(staged).status, 0);
  const lines = fs.readFileSync(path.join(staged.dir, 'resolutions.jsonl'), 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.deepEqual(lines.map((line) => [line.key, line.selection, line.turns]), [['r0-deep', 'deep', ['03']], ['r0-pro', 'pro', ['01', '02']]]);
  assert.deepEqual(lines[1], {
    record: 'resolution', key: 'r0-pro', plan: 'r0', selection: 'pro', turns: ['01', '02'], source: 'skill', request: '(default profile)', match: 'exact',
    granularity: 'harness-ref', resolved_model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolution_ref: 'host-ref-x', grounds: 'profile pro',
  });
});

test('init does not overwrite an earlier resolutions.jsonl and writes no ledger line then', () => {
  const staged = stage();
  const earlier = path.join(staged.dir, 'resolutions.jsonl');
  fs.writeFileSync(earlier, 'earlier\n');
  refused(init(staged), /resolutions\.jsonl already exists/, 'existing evidence');
  assert.equal(fs.readFileSync(earlier, 'utf8'), 'earlier\n');
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

const badBindings = [
  ['no host', (i) => { i.host = undefined; }, 64, /needs a host object/],
  ['another harness', (i) => { i.host = { ...i.host, harness: 'codex' }; }, 64, /host\.harness must be pi or cc/],
  ['a host field the plan does not know', (i) => { i.host = { harness: 'pi', agent: 'general-purpose', deadline: 1800, model: 'x' }; }, 64, /host has an unknown field "model"/],
  ['an empty default agent', (i) => { i.host = { harness: 'pi', agent: ' ', deadline: 1800 }; }, 64, /host\.agent must name the run's default agent/],
  ['a host deadline of zero', (i) => { i.host = { harness: 'pi', agent: 'general-purpose', deadline: 0 }; }, 64, /host\.deadline must be a whole number of seconds from 1 to 2147483/],
  ['a host deadline beyond the host limit', (i) => { i.host = { harness: 'pi', agent: 'general-purpose', deadline: 2147484 }; }, 64, /host\.deadline must be a whole number/],
  ['a turn deadline that is not whole', (i) => { i.turns[0].deadline = 1.5; }, 64, /turn 01 deadline must be a whole number of seconds/],
  ['no deadline on the turn or the host', (i) => { i.host = { harness: 'pi', agent: 'general-purpose' }; }, 64, /turn 01 needs a deadline, or host\.deadline for every turn/],
  ['a delegating turn with no selection', (i) => { i.turns[0].selection = null; }, 64, /turn 01 needs a selection/],
  ['a selection the input does not define', (i) => { i.turns[0].selection = 'ghost'; }, 64, /turn 01 names selection ghost, which the init input does not define/],
  ['a selection no turn uses', (i) => { i.selections = { pro: PI_SELECTION, spare: PI_SELECTION }; }, 64, /selection spare is used by no turn/],
  ['a selection name that is not a plain name', (i) => { i.selections = { 'a b': PI_SELECTION }; }, 64, /selection name "a b" must be a plain name/],
  ['a Pi selection without the reference the host returned', (i) => { i.selections = { pro: { ...PI_SELECTION, resolutionRef: undefined } }; }, 64, /selection pro needs the resolutionRef the host returned/],
  ['a selection field the plan does not know', (i) => { i.selections = { pro: { ...PI_SELECTION, effort: 'pro' } }; }, 64, /selection pro has an unknown field "effort"/],
  ['a match outside the vocabulary', (i) => { i.selections = { pro: { ...PI_SELECTION, match: 'close' } }; }, 64, /selection pro match must be exact, alias, prefix, series, nl-interpret/],
  ['a source outside the vocabulary', (i) => { i.selections = { pro: { ...PI_SELECTION, source: 'memory' } }; }, 64, /selection pro source must be runtime, environment, skill/],
  ['a granularity outside the vocabulary', (i) => { i.selections = { pro: { ...PI_SELECTION, granularity: 'physical' } }; }, 64, /selection pro granularity must be provider-model, harness-ref/],
  ['a selection with no grounds', (i) => { i.selections = { pro: { ...PI_SELECTION, grounds: ' ' } }; }, 64, /selection pro needs a non-empty grounds/],
  ['fixed thinking with no level', (i) => { i.selections = { pro: { ...PI_SELECTION, thinking: { state: 'fixed' } } }; }, 64, /selection pro thinking\.value must be one of off, minimal, low, medium, high, xhigh, max when the state is fixed/],
  ['a thinking level the vocabulary lacks', (i) => { i.selections = { pro: { ...PI_SELECTION, thinking: { state: 'fixed', value: 'extreme' } } }; }, 64, /thinking\.value must be one of/],
  ['a thinking level on a state that is not fixed', (i) => { i.selections = { pro: { ...PI_SELECTION, thinking: { state: 'host-inherited', value: 'high' } } }; }, 64, /thinking\.value is for a fixed state only/],
  ['a Claude Code selection with a resolution reference', (i) => { i.host = CC_HOST; i.selections = { pro: { ...CC_SELECTION, resolutionRef: 'host-ref-x' } }; }, 64, /has a resolutionRef, which Claude Code does not have/],
  ['a Claude Code model that is not an alias the host takes', (i) => { i.host = CC_HOST; i.selections = { pro: { ...CC_SELECTION, model: 'gpt-6' } }; }, 64, /model must be sonnet, opus, haiku, fable on Claude Code/],
  ['a Claude Code selection that asks for thinking', (i) => { i.host = CC_HOST; i.selections = { pro: { ...CC_SELECTION, thinking: { state: 'fixed', value: 'high' } } }; }, 1, /a Claude Code call publishes no per-call thinking/],
  ['a Claude Code turn with an agent scope', (i) => { i.host = CC_HOST; i.selections = { pro: CC_SELECTION }; i.turns[1].agentScope = 'user'; }, 1, /Claude Code has no agent scopes/],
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
    assert.equal(fs.existsSync(path.join(staged.dir, 'resolutions.jsonl')), false);
  });
}

test('a parent step has no selection and no deadline', () => {
  for (const given of [{ selection: 'pro' }, { deadline: 60 }]) {
    const staged = stage(lf('# Plan', '1. survey a', '2. commit it'), {
      items: [{ mode: 'survey', turns: ['01'] }, { mode: null, turns: ['02'] }],
      turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: null, inputs: [], ...given }],
      groups: [['01'], ['02']],
    });
    const result = init(staged);
    assert.equal(result.status, 64, result.out + result.err);
    assert.match(result.err, /turn 02 is a parent step: it has no selection and no deadline/);
  }
});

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

test('every inexact selection of the plan is named, and an exact one is not', () => {
  const staged = stage(undefined, { auto: 1, selections: { pro: { ...PI_SELECTION, match: 'prefix' }, deep: { ...DEEP, match: 'series' } } });
  staged.input.turns[1].selection = 'deep';
  const hash = hashOf(init(staged));
  const result = approve(staged, hash, scriptsDir, { kind: 'auto-invocation' });
  assert.equal(result.status, 1);
  assert.match(result.err, /selection deep matched its request as series; selection pro matched its request as prefix/);
  const exact = stage(undefined, { auto: 1, selections: { pro: { ...PI_SELECTION, match: 'prefix' }, deep: DEEP } });
  exact.input.turns[1].selection = 'deep';
  const second = approve(exact, hashOf(init(exact)), scriptsDir, { kind: 'auto-invocation' });
  assert.match(second.err, /selection pro matched its request as prefix/);
  assert.equal(second.err.includes('selection deep'), false);
});
const BUILDER = { name: 'builder', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/builder.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned builder' };
const CC_BUILDER = { name: 'builder', state: 'found', tools: ['Read', 'Write', 'Bash'], disallowedTools: ['Agent'], grounds: 'the listing shows builder' };
const withBuilder = (staged, agent = BUILDER) => {
  staged.input.turns[1].agent = 'builder';
  staged.input.agents = [agent];
  return staged;
};

test('init fixes the route and the agent records in the hashed plan', () => {
  const staged = withBuilder(stage());
  const result = init(staged);
  assert.equal(result.status, 0, result.err);
  const plan = state.readRecords(ledgerOf(staged))[0].record.plan;
  assert.deepEqual(plan.route, { state: 'available', constraints: null, grounds: 'the native route is listed' });
  assert.deepEqual(plan.agents, [{ ...BUILDER, description: null }]);
});

test('the plan hash follows the route and each field of an agent record', () => {
  const base = withBuilder(stage());
  const a = hashOf(init(base));
  const changes = [
    ['the route grounds', (i) => { i.route = { ...ROUTE, grounds: 'another listing' }; }],
    ['the route constraints', (i) => { i.route = { ...ROUTE, constraints: 'no nesting' }; }],
    ['the tools of an agent', (i) => { i.agents = [{ ...BUILDER, tools: ['read', 'write'] }]; }],
    ['the source of an agent', (i) => { i.agents = [{ ...BUILDER, source: 'project', file: 'agents/b.md' }]; }],
    ['the file of an agent', (i) => { i.agents = [{ ...BUILDER, file: 'agents/other.md' }]; }],
    ['the grounds of an agent', (i) => { i.agents = [{ ...BUILDER, grounds: 'read again' }]; }],
  ];
  for (const [label, change] of changes) {
    const staged = withBuilder(stage());
    staged.input.source.file = base.input.source.file;
    change(staged.input);
    assert.notEqual(hashOf(init(staged)), a, `${label} must change the hash`);
  }
});

test('init writes the route and the agent records to policy.jsonl from the plan, the route first', () => {
  const staged = withBuilder(stage());
  assert.equal(init(staged).status, 0);
  const lines = fs.readFileSync(path.join(staged.dir, 'policy.jsonl'), 'utf8').trim().split('\n').map((line) => JSON.parse(line));
  assert.deepEqual(lines[0], { record: 'route-policy', key: 'r0-route', route: 'native-subagent', state: 'available', constraints: null, grounds: 'the native route is listed' });
  assert.deepEqual(lines[1], {
    record: 'agent', key: 'r0-agent-builder', name: 'builder', scope: null, effective_scope: null, project_trusted: null, source: 'user', file: 'agents/builder.md',
    tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, description: null, state: 'found', grounds: 'resolve returned builder',
  });
  assert.equal(lines.length, 2);
});

test('init does not overwrite an earlier policy.jsonl, and then writes neither evidence file nor a ledger line', () => {
  const staged = stage();
  fs.writeFileSync(path.join(staged.dir, 'policy.jsonl'), 'earlier\n');
  refused(init(staged), /policy\.jsonl already exists/, 'existing policy evidence');
  assert.equal(fs.readFileSync(path.join(staged.dir, 'policy.jsonl'), 'utf8'), 'earlier\n');
  assert.equal(fs.existsSync(path.join(staged.dir, 'resolutions.jsonl')), false);
  assert.equal(fs.existsSync(ledgerOf(staged)), false);
});

test('the plan table lists each agent record and the route', () => {
  const staged = withBuilder(stage());
  staged.input.agents = [{ ...BUILDER, source: 'project', effective_scope: 'project', file: 'agents/builder.md', disallowedTools: ['Bash(rm:*)'] }];
  const table = init(staged).out;
  assert.match(table, /Route: native subagent on Pi \(available\); default agent general-purpose/);
  assert.match(table, /Agent builder: found, project, tools read, write, bash, without Bash\(rm:\*\)/);
  assert.equal(table.includes('Warning: agent'), false);
});

test('a scope that resolved elsewhere, and unknown tools, are warnings that do not stop an automatic start', () => {
  const scoped = stage(undefined, { auto: 1 });
  scoped.input.turns[1].agent = 'builder';
  scoped.input.turns[1].agentScope = 'both';
  scoped.input.agents = [{ ...BUILDER, scope: 'both', effective_scope: 'user', project_trusted: false }];
  const result = init(scoped);
  assert.match(result.out, /Warning: agent builder \(scope both\) resolved in scope user, not the scope both that was asked for\n/);
  assert.equal(approve(scoped, hashOf(result), scriptsDir, { kind: 'auto-invocation' }).status, 0);
  const unknown = stage(undefined, { auto: 1 });
  unknown.input.turns[1].agent = 'builder';
  unknown.input.agents = [{ name: 'builder', state: 'tools-unknown', source: 'user', grounds: 'the result carried no agent record' }];
  const second = init(unknown);
  assert.match(second.out, /Warning: agent builder has unknown tools, so whether it can write its deliverable is not checked\n/);
  assert.match(second.out, /Agent builder: tools-unknown, user, tools unknown/);
  assert.equal(approve(unknown, hashOf(second), scriptsDir, { kind: 'auto-invocation' }).status, 0);
});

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
  ['no route', (i) => { i.route = undefined; }, 64, /needs a route object/],
  ['a route state outside the vocabulary', (i) => { i.route = { state: 'maybe', grounds: 'x' }; }, 64, /route\.state must be available or unavailable/],
  ['a route with no grounds', (i) => { i.route = { state: 'available', grounds: ' ' }; }, 64, /route needs a non-empty grounds/],
  ['route constraints that are not text', (i) => { i.route = { ...ROUTE, constraints: 42 }; }, 64, /route\.constraints must be text or null/],
  ['a route field the plan does not know', (i) => { i.route = { state: 'available', grounds: 'x', reason: 'y' }; }, 64, /route has an unknown field \"reason\"/],
  ['an unavailable native route', (i) => { i.route = { state: 'unavailable', grounds: 'delegation is off in this profile' }; }, 1, /blocked: the native subagent route is unavailable: delegation is off in this profile/],
  ['agents that are not a list', (i) => { i.agents = { name: 'builder' }; }, 64, /agents must be a list/],
  ['a turn\'s agent with no record', (i) => { i.agents = []; }, 64, /has no record for agent builder, which the plan uses/],
  ['a record no turn uses', (i) => { i.agents = [BUILDER, { ...BUILDER, name: 'spare' }]; }, 64, /agent spare has a record, but the plan uses no such agent/],
  ['two records for one agent', (i) => { i.agents = [BUILDER, BUILDER]; }, 64, /agent builder has two records/],
  ['a record for the scope the turn did not ask for', (i) => { i.turns[1].agentScope = 'both'; }, 64, /has no record for agent builder \(scope both\)/],
  ['an agent record field the plan does not know', (i) => { i.agents = [{ ...BUILDER, description: 'x' }]; }, 64, /agents\[0\] has an unknown field \"description\"/],
  ['an agent record with no name', (i) => { i.agents = [{ ...BUILDER, name: '' }]; }, 64, /agents\[0\] needs the agent's name/],
  ['an agent scope outside the vocabulary', (i) => { i.agents = [{ ...BUILDER, scope: 'galaxy' }]; }, 64, /scope must be user, project, both, or null/],
  ['an agent state outside the vocabulary', (i) => { i.agents = [{ ...BUILDER, state: 'present' }]; }, 64, /state must be found, not-found, tools-unknown/],
  ['an agent record with no grounds', (i) => { i.agents = [{ ...BUILDER, grounds: '' }]; }, 64, /needs a non-empty grounds/],
  ['an agent source outside the vocabulary', (i) => { i.agents = [{ ...BUILDER, source: 'cloud' }]; }, 64, /source must be user, project, built-in, plugin, or null/],
  ['a Pi agent record with no source', (i) => { i.agents = [{ ...BUILDER, source: null }]; }, 64, /needs the source the host published/],
  ['tools that are not a list of names', (i) => { i.agents = [{ ...BUILDER, tools: 'write' }]; }, 64, /tools must be a list of names, or null/],
  ['an agent that was not found', (i) => { i.agents = [{ name: 'builder', state: 'not-found', grounds: 'Unknown agent: builder' }]; }, 1, /agent builder was not found: the plan cannot be approved/],
  ['a not-found record that still shows tools', (i) => { i.agents = [{ name: 'builder', state: 'not-found', tools: ['read'], grounds: 'x' }]; }, 64, /is not-found, so tools must be null/],
  ['an agent whose tools hold no write tool and no shell', (i) => { i.agents = [{ ...BUILDER, tools: ['read', 'grep', 'find'] }]; }, 1, /agent builder cannot write the deliverable: its tools hold no write tool and no shell/],
  ['tools-unknown with a tool list', (i) => { i.agents = [{ name: 'builder', state: 'tools-unknown', source: 'user', tools: ['read'], grounds: 'x' }]; }, 64, /tools-unknown, so tools and disallowedTools must be null/],
  ['a Claude Code agent that can start a subagent', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'found', tools: null, disallowedTools: null, grounds: 'the listing shows it' }]), 1, /agent orchestrator-turn can start a subagent: its record does not show Agent withheld/],
  ['a Claude Code agent whose tool list grants Task', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'found', tools: ['Read', 'Write', 'Task'], grounds: 'x' }]), 1, /can start a subagent/],
  ['a Claude Code agent that withholds one agent type only', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'found', tools: null, disallowedTools: ['Agent(reviewer)'], grounds: 'x' }]), 1, /can start a subagent/],
  ['the built-in general-purpose on Claude Code, which has no record to show Agent withheld', (i) => onCc(i, [], 'general-purpose'), 1, /agent general-purpose can start a subagent: the built-in shows no Agent withheld/],
  ['a Claude Code agent record with a scope', (i) => onCc(i, [{ name: 'orchestrator-turn', scope: 'user', state: 'found', tools: null, disallowedTools: ['Agent'], grounds: 'x' }]), 64, /has a scope: Claude Code has no agent scopes/],
  ['a Claude Code agent record with a source the listing does not show', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'found', source: 'user', tools: null, disallowedTools: ['Agent'], grounds: 'x' }]), 64, /has source: the Claude Code listing shows none, so it must be null/],
  ['a Claude Code agent record that is tools-unknown', (i) => onCc(i, [{ name: 'orchestrator-turn', state: 'tools-unknown', grounds: 'x' }]), 64, /Claude Code lists its agents' tools/],
];
for (const [label, mutate, status, pattern] of badAgents) {
  test(`init refuses ${label} and writes no ledger and no evidence`, () => {
    const staged = withBuilder(stage());
    mutate(staged.input);
    const result = init(staged);
    assert.equal(result.status, status, `${result.out}${result.err}`);
    assert.match(result.err, pattern, label);
    assert.equal(fs.existsSync(ledgerOf(staged)), false);
    for (const name of ['resolutions.jsonl', 'policy.jsonl']) assert.equal(fs.existsSync(path.join(staged.dir, name)), false, name);
  });
}

test('the tools that count as writing are the contract\'s names in any case, with a specifier ignored, and * means all', () => {
  for (const tools of [['Read', 'Bash(git:*)'], ['read', 'WRITE'], ['grep', 'NotebookEdit'], ['read', 'powershell'], ['*'], null]) {
    const staged = withBuilder(stage());
    staged.input.agents = [{ ...BUILDER, tools }];
    const result = init(staged);
    assert.equal(result.status, 0, `${JSON.stringify(tools)}: ${result.err}`);
  }
});

test('on Claude Code an agent withholds Agent when its disallowed tools hold Agent whole or its tool list holds none of Agent, Task and *', () => {
  for (const given of [{ tools: null, disallowedTools: ['Agent'] }, { tools: ['Read', 'Write'], disallowedTools: null }, { tools: ['Read', 'Write', 'Agent(reviewer)'], disallowedTools: null }]) {
    const staged = stage(undefined, { host: CC_HOST, selections: { pro: CC_SELECTION } });
    staged.input.agents = [{ name: 'orchestrator-turn', state: 'found', grounds: 'the listing shows it', ...given }];
    const result = init(staged);
    assert.equal(result.status, 0, `${JSON.stringify(given)}: ${result.err}`);
  }
});

test('on Pi the built-in general-purpose needs no record, and a user\'s own definition of it is checked like any agent', () => {
  const none = stage();
  assert.equal(init(none).status, 0);
  const own = stage();
  own.input.agents = [{ ...BUILDER, name: 'general-purpose', tools: ['read'] }];
  refused(init(own), /agent general-purpose cannot write the deliverable/, 'a user\'s general-purpose with no write tool');
});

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
NODE
