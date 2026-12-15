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
const fragments = require(path.join(scriptsDir, 'prompt_fragments.json'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'turn-call-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const cc = { harness: 'cc', agent: 'general-purpose', model: 'sonnet' };
const pi = { harness: 'pi', agent: 'general-purpose', expectedResolution: 'host-ref-x', timeout: 1800 };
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
    selections: { pro: selection, ...(input.selections ?? {}) },
    route: ROUTE,
    agents: input.agents ?? agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro' })),
  };
}

function cli(args, scripts = scriptsDir) {
  const done = spawnSync(process.execPath, [path.join(scripts, 'delegation_plan.js'), ...args], { encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

function stage({ doc = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'), items, turns, started = true, kind = 'user-plan', host = cc, selections } = {}) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const input = bound({
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: items ?? [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: turns ?? [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'] },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
    ...(selections === undefined ? {} : { selections }),
  }, host);
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  if (started) {
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', kind, '--evidence', 'user message: run r0']);
    assert.equal(approved.status, 0, approved.err);
  }
  return { dir, file, hash, ledger: path.join(dir, 'ledger.jsonl') };
}

const derive = (module, staged, turn) => module.deriveCall({ run: staged.dir, plan: 'r0', turn, description: 'run the step' });
const real = require(path.join(scriptsDir, 'turn_call.js'));

function refuses(fn, pattern, label) {
  assert.throws(fn, (error) => error instanceof state.Refusal && pattern.test(error.message), label);
}

test('a Claude Code call carries the item text, the earlier deliverable, the own deliverable and the approved sentence', () => {
  const staged = stage();
  const call = derive(real, staged, '02', cc);
  assert.equal(call.subagent_type, 'general-purpose');
  assert.equal(call.model, 'sonnet');
  assert.equal(call.run_in_background, true);
  const dir = slashed(staged.dir);
  for (const piece of ['mode: execute', 'Task: implement the fix', `Context to read: ${dir}/01-survey.md`, `Write your deliverable to: ${dir}/02-execute.md`, fragments.approvedTask]) {
    assert.equal(call.prompt.includes(piece), true, `the prompt lacks: ${piece}`);
  }
});

test('a Pi call carries the plan\'s resolution and deadline and never nests', () => {
  const staged = stage({ host: pi });
  const call = derive(real, staged, '03');
  assert.equal(call.nested, false);
  assert.equal(call.timeout, 1800);
  assert.equal(call.expectedResolution, 'host-ref-x');
  assert.equal(call.task.includes('Task: review the change'), true);
});

test('the derived call equals what assemble_turn.js makes from the same facts written by hand', () => {
  const staged = stage();
  const dir = slashed(staged.dir);
  const handwritten = path.join(staged.dir, 'by-hand.json');
  fs.writeFileSync(handwritten, JSON.stringify({
    harness: 'cc', kind: 'planned', mode: 'execute', taskSource: 'user', approval: 'user-plan', sources: `${dir}/r0-task-sources.json`,
    role: null, task: 'implement the fix', part: null, inputs: [`${dir}/01-survey.md`], project: null,
    deliverable: `${dir}/02-execute.md`, agent: 'general-purpose', description: 'run the step', model: 'sonnet',
  }));
  const byHand = spawnSync(process.execPath, [path.join(scriptsDir, 'assemble_turn.js'), handwritten], { encoding: 'utf8' });
  assert.equal(byHand.status, 0, byHand.stderr);
  assert.deepEqual(derive(real, staged, '02', cc), JSON.parse(byHand.stdout));
});

test('no call is derived before the plan is started', () => {
  const staged = stage({ started: false });
  refuses(() => derive(real, staged, '02', cc), /plan r0 has not been started/, 'unstarted plan');
});

test('an unknown plan, an unknown turn and a parent step get no call', () => {
  const staged = stage();
  refuses(() => real.deriveCall({ run: staged.dir, plan: 'r9', turn: '02', description: 'x' }), /holds no plan r9/, 'unknown plan');
  refuses(() => derive(real, staged, '09', cc), /plan r0 has no turn 09/, 'unknown turn');
  const parent = stage({
    items: [{ mode: null, turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [{ key: '01', mode: null, inputs: [] }, { key: '02', mode: 'execute', inputs: [] }, { key: '03', mode: 'review-dev', inputs: ['02'] }],
    host: cc,
  });
  refuses(() => derive(real, parent, '01', cc), /turn 01 is a parent step/, 'parent step');
});

test('a plan record altered after init gets no call', () => {
  const staged = stage();
  const records = state.readRecords(staged.ledger).map((entry) => entry.record);
  records[0].plan.turns[1].mode = 'survey';
  fs.writeFileSync(staged.ledger, records.map((record) => JSON.stringify(record)).join('\n') + '\n');
  refuses(() => derive(real, staged, '02', cc), /altered after init/, 'altered plan');
});

test('a source table that no longer matches the plan gets no call', () => {
  const staged = stage();
  const table = path.join(staged.dir, 'r0-task-sources.json');
  const edited = JSON.parse(fs.readFileSync(table, 'utf8'));
  edited.items[1].text = 'delete the repository';
  fs.writeFileSync(table, JSON.stringify(edited) + '\n');
  refuses(() => derive(real, staged, '02', cc), /source table .* no longer matches plan r0/, 'edited table');
});

test('the agent of a call is the turn\'s own agent, or the plan\'s default agent', () => {
  const staged = stage({ turns: [
    { key: '01', mode: 'survey', inputs: [] },
    { key: '02', mode: 'execute', inputs: ['01'], agent: 'reviewer' },
    { key: '03', mode: 'review-dev', inputs: ['02'] },
  ] });
  assert.equal(derive(real, staged, '02').subagent_type, 'reviewer');
  assert.equal(derive(real, staged, '01').subagent_type, 'general-purpose');
});

test('each turn carries the model of the selection it names and the deadline it names', () => {
  const deep = { ...SELECTION.pi, model: 'pi-claude-agent-sdk/opus', thinking: { state: 'fixed', value: 'xhigh' }, resolutionRef: 'host-ref-deep', grounds: 'profile ultra' };
  const staged = stage({
    host: pi,
    selections: { deep },
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'], selection: 'deep', deadline: 900 },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
  });
  const plain = derive(real, staged, '01');
  const heavy = derive(real, staged, '02');
  assert.deepEqual([plain.expectedResolution, plain.timeout], ['host-ref-x', 1800]);
  assert.deepEqual([heavy.expectedResolution, heavy.timeout], ['host-ref-deep', 900]);
});

test('an inserted call keeps the binding, the deadline and the agent of the turn it follows, and a diagnosis runs as the default agent', () => {
  const deep = { ...SELECTION.cc, model: 'opus', grounds: 'profile ultra' };
  const staged = stage({
    selections: { deep },
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'], agent: 'builder', selection: 'deep', deadline: 900 },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
  });
  const inputs = [`${slashed(staged.dir)}/01-survey.md`];
  const rerun = real.deriveInsertedCall({ run: staged.dir, plan: 'r0', insert: { key: '02c', kind: 'recovery-reexecute', origin: '02', mode: 'execute', inputs }, description: 'again' });
  assert.deepEqual([rerun.subagent_type, rerun.model], ['builder', 'opus']);
  const debug = real.deriveInsertedCall({ run: staged.dir, plan: 'r0', insert: { key: '02a', kind: 'recovery-debug', origin: '02', mode: 'debug', inputs }, description: 'why' });
  assert.deepEqual([debug.subagent_type, debug.model], ['general-purpose', 'opus']);
});

test('a Pi call names the agent scope of its turn, an inserted re-run the scope of the turn it re-runs, and a diagnosis none', () => {
  const staged = stage({ host: pi, turns: [
    { key: '01', mode: 'survey', inputs: [] },
    { key: '02', mode: 'execute', inputs: ['01'], agent: 'builder', agentScope: 'both' },
    { key: '03', mode: 'review-dev', inputs: ['02'] },
  ] });
  assert.equal(derive(real, staged, '02').agentScope, 'both');
  assert.equal(derive(real, staged, '01').agentScope, undefined);
  const inputs = [`${slashed(staged.dir)}/01-survey.md`];
  const rerun = real.deriveInsertedCall({ run: staged.dir, plan: 'r0', insert: { key: '02c', kind: 'recovery-reexecute', origin: '02', mode: 'execute', inputs }, description: 'again' });
  assert.deepEqual([rerun.agent, rerun.agentScope, rerun.timeout, rerun.expectedResolution], ['builder', 'both', 1800, 'host-ref-x']);
  const debug = real.deriveInsertedCall({ run: staged.dir, plan: 'r0', insert: { key: '02a', kind: 'recovery-debug', origin: '02', mode: 'debug', inputs }, description: 'why' });
  assert.deepEqual([debug.agent, debug.agentScope, debug.timeout], ['general-purpose', undefined, 1800]);
});

test('split turns of one item share the text and differ in their part', () => {
  const staged = stage({
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02', '04'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'], part: 'the parser' },
      { key: '04', mode: 'execute', inputs: ['01'], part: 'the printer' },
      { key: '03', mode: 'review-dev', inputs: ['02', '04'] },
    ],
  });
  const first = derive(real, staged, '02', cc).prompt;
  const second = derive(real, staged, '04', cc).prompt;
  assert.equal(first.includes('Task: implement the fix') && second.includes('Task: implement the fix'), true);
  assert.equal(first.includes('Part: the parser') && !first.includes('the printer'), true);
  assert.equal(second.includes('Part: the printer') && !second.includes('the parser'), true);
});

test('an auto mode reaches only the turn of the item that carries it', () => {
  const staged = stage({
    doc: lf('# Plan', '1. survey the layout', '2. auto-execute the fix', '3. review the change'),
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'auto-execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'auto-execute', inputs: ['01'] },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
  });
  assert.equal(derive(real, staged, '02', cc).prompt.includes('mode: auto-execute'), true);
  assert.equal(derive(real, staged, '03', cc).prompt.includes('auto-execute'), false, 'the review turn must not inherit the neighbour\'s auto mode');
});

test('a turn that names a project carries the files of that project and other turns do not', () => {
  const ws = path.join(root, `ws${++counter}`);
  fs.mkdirSync(path.join(ws, '_projects', '_state'), { recursive: true });
  fs.mkdirSync(path.join(ws, '_projects', 'proj'), { recursive: true });
  fs.writeFileSync(path.join(ws, '_projects', 'proj', 'index.md'), '# proj\n');
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, lf('# Plan', '1. survey the layout', '2. implement the fix'));
  const input = {
    plan: 'r0', approvalRef: 'ap1', ws: slashed(ws),
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'], project: 'proj' }],
  };
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(bound(input, cc)));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  assert.equal(cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan', '--evidence', 'user message: go']).status, 0);
  const staged = { dir };
  const withProject = derive(real, staged, '02', cc).prompt;
  assert.equal(withProject.includes('Project rules: this task belongs to the taskflow project proj.'), true);
  assert.equal(withProject.includes(slashed(path.join(ws, '_projects', 'proj', 'index.md'))), true);
  assert.equal(derive(real, staged, '01', cc).prompt.includes('Project rules:'), false);
  const mutant = mutantModule('turn_call.js', 'turn.project === null ? null : { name: turn.project, ...found.plan.projects[turn.project] }', 'null');
  assert.equal(derive(mutant, staged, '02', cc).prompt.includes('Project rules:'), false, 'without the project the prompt carries no project block');
});

function mutantModule(file, original, replacement) {
  const source = fs.readFileSync(path.join(scriptsDir, file), 'utf8');
  assert.equal(source.includes(original), true, `the mutation target is missing: ${original}`);
  const top = path.join(root, `mutant${++counter}`);
  const dir = path.join(top, 'scripts');
  fs.mkdirSync(dir, { recursive: true });
  fs.cpSync(path.join(scriptsDir, '..', 'modes'), path.join(top, 'modes'), { recursive: true });
  for (const name of fs.readdirSync(scriptsDir)) {
    if (name.endsWith('.js') || name.endsWith('.json')) fs.copyFileSync(path.join(scriptsDir, name), path.join(dir, name));
  }
  fs.writeFileSync(path.join(dir, file), source.replace(original, () => replacement));
  return require(path.join(dir, 'turn_call.js'));
}

test('control: without the hash check an altered plan gets a call', () => {
  const mutant = mutantModule('turn_call.js', 'if (planHash(found.plan) !== found.hash)', 'if (false)');
  const staged = stage();
  const records = state.readRecords(staged.ledger).map((entry) => entry.record);
  records[0].plan.turns[1].mode = 'survey';
  fs.writeFileSync(staged.ledger, records.map((record) => JSON.stringify(record)).join('\n') + '\n');
  assert.equal(typeof derive(mutant, staged, '02', cc).prompt, 'string');
});

test('control: without the start check an unstarted plan gets a call', () => {
  const mutant = mutantModule('turn_call.js', 'if (!holds(replayed, "start", plan))', 'if (false)');
  const staged = stage({ started: false });
  assert.throws(() => derive(mutant, staged, '02', cc), TypeError, 'only the start check turns a missing start into a refusal');
});

test('control: without the table comparison an edited table gets a call', () => {
  const mutant = mutantModule('turn_call.js', 'if (canonical(tableItems) !== canonical(found.plan.items.map(itemView)))', 'if (false)');
  const staged = stage();
  const table = path.join(staged.dir, 'r0-task-sources.json');
  const edited = JSON.parse(fs.readFileSync(table, 'utf8'));
  edited.items[1].text = 'delete the repository';
  fs.writeFileSync(table, JSON.stringify(edited) + '\n');
  assert.equal(typeof derive(mutant, staged, '02', cc).prompt, 'string');
});

NODE
