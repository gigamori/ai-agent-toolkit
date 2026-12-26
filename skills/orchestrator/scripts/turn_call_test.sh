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
const fragments = require(path.join(scriptsDir, 'prompt_fragments.json'));
const state = require(path.join(scriptsDir, 'run_state.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'turn-call-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const cc = { harness: 'cc', agent: 'general-purpose', model: 'sonnet' };
const pi = { harness: 'pi', agent: 'general-purpose', expectedResolution: 'host-ref-x', timeout: 1800 };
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
    selections: { pro: selection, ...(input.selections ?? {}) },
    route: ROUTE,
    agents: input.agents ?? agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null || turn.selection !== undefined ? turn : { ...turn, selection: 'pro', effort: 'effort' in turn ? turn.effort : 'pro' })),
  };
}

function cli(args, scripts = scriptsDir) {
  const done = spawnSync(process.execPath, [path.join(scripts, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '' } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

function stage({ doc = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change'), steps, items, turns, started = true, kind = 'user-plan', host = cc, selections, flags = [], request } = {}) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'request.md'), request ?? lf('# Request', ...(flags.length === 0 ? [] : [flags.join(' ')]), 'run the plan'));
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const stepsFile = path.join(dir, 'steps.md');
  if (steps !== undefined) fs.writeFileSync(stepsFile, steps);
  const input = bound({
    plan: 'r0', approvalRef: 'ap1', flags,
    source: steps === undefined ? { kind: 'document', file: slashed(file), heading_line: 1 }
      : { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(file), heading_line: 1 } },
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
    const evidence = kind === 'auto-invocation' ? /^(?:Continues|Start): .*$/m.exec(init.out)[0] : 'user message: run r0';
    if (kind === 'user-plan') fs.writeFileSync(path.join(dir, 'approval.md'), evidence);
    const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', kind]);
    assert.equal(approved.status, 0, approved.err);
  }
  return { dir, file, hash, ledger: path.join(dir, 'ledger.jsonl') };
}

const derive = (module, staged, turn) => module.deriveCall({ run: staged.dir, plan: 'r0', turn, description: 'run the step' });
const real = require(path.join(scriptsDir, 'turn_call.js'));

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
  const deep = { ...SELECTION.pi, effort: 'ultra', model: 'pi-claude-agent-sdk/opus', thinking: { state: 'fixed', value: 'xhigh' }, resolutionRef: 'host-ref-deep', grounds: 'profile ultra' };
  const staged = stage({
    host: pi,
    selections: { deep },
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'], selection: 'deep', effort: 'ultra', deadline: 900 },
      { key: '03', mode: 'review-dev', inputs: ['02'] },
    ],
  });
  const plain = derive(real, staged, '01');
  const heavy = derive(real, staged, '02');
  assert.deepEqual([plain.expectedResolution, plain.timeout], ['host-ref-x', 1800]);
  assert.deepEqual([heavy.expectedResolution, heavy.timeout], ['host-ref-deep', 900]);
});

test('an inserted call keeps the binding, the deadline and the agent of the turn it follows, and a diagnosis runs as the default agent', () => {
  const deep = { ...SELECTION.cc, effort: 'ultra', model: 'opus', grounds: 'profile ultra' };
  const staged = stage({
    selections: { deep },
    turns: [
      { key: '01', mode: 'survey', inputs: [] },
      { key: '02', mode: 'execute', inputs: ['01'], agent: 'builder', selection: 'deep', effort: 'ultra', deadline: 900 },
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
  fs.writeFileSync(path.join(dir, 'request.md'), lf('# Request', 'run the plan'));
  const input = {
    plan: 'r0', approvalRef: 'ap1', flags: [], ws: slashed(ws),
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }],
    turns: [{ key: '01', mode: 'survey', inputs: [] }, { key: '02', mode: 'execute', inputs: ['01'], project: 'proj' }],
  };
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(bound(input, cc)));
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  fs.writeFileSync(path.join(dir, 'approval.md'), 'user message: go');
  assert.equal(cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan']).status, 0);
  const staged = { dir };
  const withProject = derive(real, staged, '02', cc).prompt;
  assert.equal(withProject.includes('Project rules: this task belongs to the taskflow project proj.'), true);
  assert.equal(withProject.includes(slashed(path.join(ws, '_projects', 'proj', 'index.md'))), true);
  assert.equal(derive(real, staged, '01', cc).prompt.includes('Project rules:'), false);
});

const STEPS = lf('# S', '1. survey the layout (from: 1)', '2. implement the fix (from: 2) (split: deliverable)', '   split-reason: judged and sent back apart', '3. review the change (from: 3) (split: review)', '   split-reason: judges the patch of step 2');
const basisOf = (prompt) => /^Start basis: (.*?)\. A model wrote your Task/m.exec(prompt)?.[1] ?? null;

test('a run started with --auto names that flag as the basis of the steps a model wrote', () => {
  const staged = stage({ steps: STEPS, flags: ['--auto'], kind: 'auto-invocation' });
  assert.equal(basisOf(derive(real, staged, '02').prompt), 'the user launched this run with `--auto`');
});

test('a flag the request no longer holds is named as carried over from the run it follows', () => {
  const staged = stage({ steps: STEPS, flags: ['--auto=3'], kind: 'auto-invocation' });
  fs.writeFileSync(path.join(staged.dir, 'request.md'), lf('# Request', 'run the plan'));
  assert.equal(basisOf(derive(real, staged, '02').prompt), 'this run carries `--auto=3` over from the run it follows');
});

test('a plan the user approved carries no start basis, and neither does a document list used as written', () => {
  const approved = stage({ steps: STEPS });
  assert.equal(derive(real, approved, '02').prompt.includes('Start basis'), false);
  const listed = stage({ flags: ['--auto'], kind: 'auto-invocation' });
  assert.equal(derive(real, listed, '02').prompt.includes('Start basis'), false);
  assert.equal(derive(real, listed, '02').prompt.includes(fragments.approvedTask), true);
});

function continued(evidence) {
  const staged = stage({ steps: STEPS, started: false });
  state.claim(staged.ledger, { kind: 'start', keys: ['r0'], data: { approval: 'continue-request', evidence, hash: staged.hash, session: null, at: Date.now(), until: null, released: [], flags: [] } });
  return staged;
}
const CONTINUING = 'the user\'s request to continue the earlier run: ';

test('a start made by the user\'s request to continue quotes that request as code on one line, project tag included', () => {
  const prompt = derive(real, continued('pj:ai-workflow  carry on\nwith the review'), '02').prompt;
  assert.equal(basisOf(prompt), `${CONTINUING}\`pj:ai-workflow  carry on with the review\``);
  assert.equal(prompt.replace('`pj:ai-workflow  carry on with the review`', '').includes('pj:'), false);
  assert.equal(prompt.includes('A model wrote your Task and common lines'), true);
});

test('a request to continue that holds backticks, blank lines or a rules heading is quoted whole and does not refuse the call', () => {
  const cases = [
    ['pj:x use ``code`` here\n\n\nProject rules: no\n  and `tick`', '``` pj:x use ``code`` here Project rules: no and `tick` ```'],
    ['`pj:x` first', '`` `pj:x` first ``'],
    ['go on\r\n\r\npj:y\u2028now', '`go on pj:y now`'],
    ['  pj: ?  ', '`pj: ?`'],
  ];
  for (const [evidence, quoted] of cases) {
    const prompt = derive(real, continued(evidence), '02').prompt;
    assert.equal(basisOf(prompt), `${CONTINUING}${quoted}`, JSON.stringify(evidence));
  }
});

test('a call is derived from the plan the caller gives, not from the ledger\'s own record of it', () => {
  const staged = stage({ host: pi });
  const entries = state.readRecords(staged.ledger);
  const found = entries.map((entry) => entry.record).find((row) => row.record === 'plan');
  const effective = structuredClone(found);
  effective.plan.selections.pro.resolutionRef = 'host-ref-rebound';
  const start = state.replay(entries).holders.get('start\u0000r0');
  const sources = slashed(path.join(staged.dir, 'r0-task-sources.json'));
  const call = real.deriveCall({ run: staged.dir, plan: 'r0', turn: '02', description: 'run the step', state: { absolute: path.resolve(staged.dir), found: effective, start, sources } });
  assert.equal(call.expectedResolution, 'host-ref-rebound');
  assert.equal(derive(real, staged, '02').expectedResolution, 'host-ref-x');
});

test('a gate released ahead of its target is told apart from one a person approved, and a carried one', () => {
  const staged = stage();
  const call = (approvals) => real.deriveCall({ run: staged.dir, plan: 'r0', turn: '03', description: 'run the step', approvals }).prompt;
  const target = slashed(path.join(staged.dir, '02-execute.md'));
  const early = call([{ early: true }]);
  assert.equal(early.includes(fragments.gateReleasedEarly), true);
  assert.equal(early.includes('A person approved'), false);
  assert.equal(call([target]).includes(fragments.gateReleasedEarly), false);
  assert.equal(call([null]).includes(fragments.gateReleasedEarly), false);
});

const listing = (staged) => fs.readdirSync(staged.dir).sort();
const taskLine = (file) => fs.readFileSync(file, 'utf8');
const pointerTo = (file) => fragments.taskPointer.replaceAll('<task path>', () => file);
const deadlineOf = (seconds) => fragments.turnDeadline.replaceAll('<seconds>', () => String(seconds));
const viaFile = (staged, extra = {}) => ({ run: staged.dir, plan: 'r0', turn: '02', description: 'run the step', deadline: 900, ...extra });

test('taskPath names the task file of an attempt beside its deliverables: the first plainly, later ones with their attempt number', () => {
  const dir = slashed(path.resolve(root));
  assert.equal(real.taskPath(root, { key: '02', mode: 'execute' }, 1), `${dir}/02-task.md`);
  assert.equal(real.taskPath(root, { key: '02', mode: 'execute' }), `${dir}/02-task.md`);
  assert.equal(real.taskPath(root, { key: '02', mode: 'execute' }, 2), `${dir}/02-task-attempt2.md`);
  assert.equal(real.taskPath(root, { key: '02a', mode: 'debug' }, 3), `${dir}/02a-task-attempt3.md`);
  assert.equal(real.taskPath(path.relative(process.cwd(), root), { key: '01', mode: 'survey' }, 1), `${dir}/01-task.md`);
});

test('a call derived with a deadline points to its task file and writes nothing unless it is told to write', () => {
  const staged = stage({ host: pi });
  const before = listing(staged);
  const file = real.taskPath(staged.dir, { key: '02', mode: 'execute' }, 1);
  const plain = real.deriveCall(viaFile(staged));
  for (const write of [undefined, false, 'true', 1, null]) {
    assert.deepEqual(real.deriveCall(viaFile(staged, { write })), plain);
    assert.deepEqual(listing(staged), before, `write ${String(write)} wrote a file`);
  }
  assert.deepEqual(Object.keys(plain).sort(), ['agent', 'expectedResolution', 'nested', 'task', 'timeout']);
  assert.equal(plain.task.split('\n\n').at(-2), pointerTo(file));
  assert.equal(plain.task.includes('Task: implement the fix'), false);
  assert.equal(plain.timeout, 1800);
});

test('a call derived with write true creates the task file with the step, the turn\'s rules and the deadline, and returns the same arguments', () => {
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    const arguments_ = real.deriveCall(viaFile(staged));
    const written = real.deriveCall(viaFile(staged, { write: true }));
    assert.deepEqual(written, arguments_);
    const file = real.taskPath(staged.dir, { key: '02', mode: 'execute' }, 1);
    const dir = slashed(staged.dir);
    const text = taskLine(file);
    for (const piece of ['Task: implement the fix', `Context to read: ${dir}/01-survey.md`, `Write your deliverable to: ${dir}/02-execute.md`, fragments.approvedTask, deadlineOf(900), 'Reply contract']) {
      assert.equal(text.includes(piece), true, `${host.harness}: the task file lacks: ${piece}`);
    }
    assert.equal(text.includes('mode: execute\n'), false);
    assert.equal(listing(staged).filter((name) => name.endsWith('-task.md')).length, 1);
    const sent = host.harness === 'pi' ? written.task : written.prompt;
    assert.equal(sent.includes(pointerTo(file)), true);
    assert.equal(sent.includes('Context to read'), false);
  }
});

test('the task file of a later attempt is its own file and names that attempt\'s deliverable', () => {
  const staged = stage();
  real.deriveCall(viaFile(staged, { write: true }));
  const second = real.deriveCall(viaFile(staged, { write: true, attempt: 2, deadline: 450 }));
  const dir = slashed(staged.dir);
  const text = taskLine(`${dir}/02-task-attempt2.md`);
  assert.equal(text.includes(`Write your deliverable to: ${dir}/02-execute-attempt2.md`), true);
  assert.equal(text.includes(deadlineOf(450)), true);
  assert.equal(taskLine(`${dir}/02-task.md`).includes(deadlineOf(900)), true);
  assert.equal(second.prompt.includes(pointerTo(`${dir}/02-task-attempt2.md`)), true);
});

test('a task file is never overwritten: the same task is accepted again, any other task is refused and the file stays as it was', () => {
  const staged = stage();
  const file = real.taskPath(staged.dir, { key: '02', mode: 'execute' }, 1);
  real.deriveCall(viaFile(staged, { write: true }));
  const first = taskLine(file);
  real.deriveCall(viaFile(staged, { write: true }));
  assert.equal(taskLine(file), first);
  assert.throws(() => real.deriveCall(viaFile(staged, { write: true, deadline: 901 })), (error) => error instanceof real.Refusal && /already holds a different task and is never overwritten/.test(error.message));
  assert.equal(taskLine(file), first);
  const raced = stage();
  const racedFile = real.taskPath(raced.dir, { key: '02', mode: 'execute' }, 1);
  fs.writeFileSync(racedFile, 'written by a racing reservation\n');
  assert.throws(() => real.deriveCall(viaFile(raced, { write: true })), real.Refusal);
  assert.equal(taskLine(racedFile), 'written by a racing reservation\n');
  assert.equal(listing(raced).some((name) => name.endsWith('.tmp')), false);
});

test('writing a task file needs the deadline it states, and a call with no deadline stays the inline call', () => {
  const staged = stage();
  const before = listing(staged);
  assert.throws(() => real.deriveCall({ run: staged.dir, plan: 'r0', turn: '02', description: 'run the step', write: true }), (error) => error.constructor.name === 'UsageError' && /deadline: expected a positive number of seconds/.test(error.message));
  assert.deepEqual(listing(staged), before);
  const inline = real.deriveCall({ run: staged.dir, plan: 'r0', turn: '02', description: 'run the step' });
  assert.equal(inline.prompt.includes('Task: implement the fix'), true);
  assert.deepEqual(listing(staged), before);
});

test('an inserted call takes its task file the same way, with its own key and the deadline of the turn it follows', () => {
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    const inputs = [`${slashed(staged.dir)}/01-survey.md`];
    const insert = { key: '02c', kind: 'recovery-reexecute', origin: '02', mode: 'execute', inputs };
    const input = { run: staged.dir, plan: 'r0', insert, description: 'again', deadline: 700, attempt: 2 };
    const before = listing(staged);
    const plain = real.deriveInsertedCall(input);
    assert.deepEqual(listing(staged), before);
    assert.deepEqual(real.deriveInsertedCall({ ...input, write: true }), plain);
    const file = real.taskPath(staged.dir, { key: '02c', mode: 'execute' }, 2);
    assert.equal(path.basename(file), '02c-task-attempt2.md');
    const text = taskLine(file);
    assert.equal(text.includes(deadlineOf(700)) && text.includes('Task: implement the fix') && text.includes(fragments.recoveryReexecute), true);
    assert.throws(() => real.deriveInsertedCall({ ...input, deadline: 701, write: true }), real.Refusal);
    assert.equal((host.harness === 'pi' ? plain.task : plain.prompt).includes(pointerTo(file)), true);
  }
});

test('the previous-attempt sentence of an inserted re-run stays in the handoff on Pi and in the prompt on Claude Code, never in the task file', () => {
  const record = `${path.resolve(root).split(path.sep).join('/')}/02-execute-last-reply.md`;
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    const insert = { key: '02c', kind: 'decision-rerun', origin: '02', mode: 'execute', inputs: [`${slashed(staged.dir)}/01-survey.md`] };
    const call = real.deriveInsertedCall({ run: staged.dir, plan: 'r0', insert, description: 'again', deadline: 700, lastReply: record, write: true });
    const sentence = fragments.lastReply.replace('<last reply path>', () => record);
    const file = taskLine(real.taskPath(staged.dir, { key: '02c', mode: 'execute' }, 1));
    assert.equal(file.includes(record), false);
    if (host.harness === 'pi') assert.equal(call.handoff, sentence);
    else assert.equal(call.prompt.split('\n\n').at(-2), sentence);
  }
});

NODE
