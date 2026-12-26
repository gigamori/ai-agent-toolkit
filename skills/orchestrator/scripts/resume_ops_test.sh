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
const { deliverablePath } = require(path.join(scriptsDir, 'turn_call.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'resume-ops-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const pause = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

const SID = '0123456789ab';
const SESSION_A = { PI_SESSION_ID: 'session-a' };
const SESSION_B = { PI_SESSION_ID: 'session-b' };
const CC_SESSION = { CLAUDE_CODE_SESSION_ID: 'cc-session-a' };

function envOf(given = {}) {
  const env = { ...process.env, ...given };
  for (const name of ['PI_SESSION_ID', 'CLAUDE_CODE_SESSION_ID']) if (given[name] === undefined) delete env[name];
  return env;
}

function cli(args, given) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: envOf(given) });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const PI_SELECTION = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' };
const ROUTE = { state: 'available', constraints: null, grounds: 'the native route is listed' };
const AGENT = { name: 'general-purpose', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/general-purpose.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'the listing shows general-purpose' };

function bound(input, selection) {
  return {
    host: { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT },
    selections: { pro: selection ?? PI_SELECTION },
    route: ROUTE,
    agents: [AGENT],
    ...input,
    turns: input.turns.map((turn) => (turn.mode === null ? turn : { ...turn, selection: 'pro', effort: 'pro' })),
  };
}

const DONE = lf('# Report', 'done', '', '## Verification', 'ran it');
const THREE_STEPS = ['survey the layout', 'implement the fix', 'review the change'];
const taskText = (link, ...steps) => lf('# Task', '', '## Next Steps', '', ...steps.map((text, index) => `${index + 1}. ${text}`), '', '<!-- @log:begin -->', ...(link ? [`- 2026-12-24T01:00:00+09:00 [s:${SID}]: linked`] : []), '<!-- @log:end -->');

function workspace() {
  const ws = path.join(root, `w${++counter}`, 'ws');
  const projects = path.join(ws, '_projects');
  fs.mkdirSync(path.join(projects, '_state'), { recursive: true });
  fs.mkdirSync(path.join(ws, 'tmp', 'runs'), { recursive: true });
  const project = path.join(projects, 'proj');
  fs.mkdirSync(project);
  fs.writeFileSync(path.join(project, 'index.md'), '# proj\n');
  for (const folder of ['0_todo', '1_in_progress', '2_done']) fs.mkdirSync(path.join(project, 'tasks', folder), { recursive: true });
  return { ws, runs: path.join(ws, 'tmp', 'runs'), projects, project };
}

function taskIn(w, folder, name, steps = THREE_STEPS, project = 'proj', link = true) {
  const dir = path.join(w.projects, project, 'tasks', folder);
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, name);
  fs.writeFileSync(file, taskText(link, ...steps));
  return file;
}

const DOC = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change');

function docIn(w, name = 'todolist.md') {
  const file = path.join(w.ws, name);
  fs.writeFileSync(file, DOC);
  return file;
}

const ITEMS = [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }];
const TURNS = [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'] },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];

function planned(w, source, shape = {}) {
  const dir = path.join(w.runs, shape.name ?? `run${++counter}`);
  fs.mkdirSync(dir, { recursive: true });
  const input = { plan: shape.plan ?? 'r0', approvalRef: 'ap1', source, items: ITEMS, turns: TURNS, ws: slashed(w.ws), ...(shape.input ?? {}) };
  if (shape.steps !== undefined) {
    const stepsFile = path.join(dir, 'steps.md');
    fs.writeFileSync(stepsFile, lf('# Steps', ...shape.steps));
    input.source = { kind: 'document', file: slashed(stepsFile), heading_line: 1, from: { file: slashed(shape.from.file), heading_line: shape.from.heading_line, ...(shape.from.taskflow ? { taskflow: true } : {}) } };
  }
  if ((shape.flags ?? []).length > 0) {
    fs.writeFileSync(path.join(dir, 'request.md'), lf(`launch ${shape.flags.join(' ')}`));
    input.flags = shape.flags;
  }
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(bound(input, shape.selection)));
  const made = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(made.status, 0, `init failed: ${made.err}`);
  pause(3);
  return { dir, plan: input.plan, hash: /hash=([0-9a-f]{64})/.exec(made.out)[1], source, input };
}

const taskSource = (task) => ({ kind: 'taskflow-next-steps', file: slashed(task) });
const docSource = (file) => ({ kind: 'document', file: slashed(file), heading_line: 1 });

function approve(run, session) {
  fs.writeFileSync(path.join(run.dir, 'approval.md'), 'user message: go on');
  const done = cli(['approve', '--run', run.dir, '--plan', run.plan, '--hash', run.hash, '--kind', 'user-plan'], session);
  assert.equal(done.status, 0, `approve failed: ${done.err}`);
  return run;
}

function started(w, source, shape = {}, session = SESSION_A) {
  return approve(planned(w, source, shape), session);
}

const ledgerOf = (run) => path.join(run.dir, 'ledger.jsonl');

const handedActions = new Map();

function handedAction(out) {
  const lines = out.trimEnd().split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at === -1 ? undefined : JSON.parse(lines[at + 1]);
}

function unread(run, session, action) {
  assert.notEqual(action == null ? null : action.action, 'read', `next returned a read: ${JSON.stringify(action)}`);
  return action;
}

function nextOf(run, session = SESSION_A) {
  const key = `${run.dir}\u0000${JSON.stringify(session)}`;
  if (handedActions.has(key)) {
    const action = handedActions.get(key);
    handedActions.delete(key);
    return unread(run, session, action);
  }
  const result = cli(['next', '--run', run.dir], session);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return unread(run, session, JSON.parse(result.out.trim().split('\n')[1]));
}

let recordCount = 0;
function recorded(run, body, session = SESSION_A) {
  const file = path.join(run.dir, `rec-${++recordCount}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  const result = cli(['record', '--run', run.dir, '--input', file], session);
  const label = Array.isArray(body) ? body.map((row) => row.kind).join('+') : body.kind;
  assert.equal(result.status, 0, `record ${label} failed: ${result.err}`);
  const key = `${run.dir}\u0000${JSON.stringify(session)}`;
  const handed = handedAction(result.out);
  if (handed === undefined) handedActions.delete(key);
  else handedActions.set(key, handed);
  return result;
}

function appendedRow(run, row) {
  for (const key of [...handedActions.keys()]) if (key.startsWith(`${run.dir}\u0000`)) handedActions.delete(key);
  fs.appendFileSync(ledgerOf(run), `${JSON.stringify({ ...row, at: Date.now() })}\n`);
}

function accept(run, entry) {
  const file = deliverablePath(run.dir, { key: entry.turn, mode: entry.mode.replace(/^auto-/, '') });
  fs.writeFileSync(file, DONE);
  recorded(run, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}-${++recordCount}` });
  recorded(run, { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: ok; file: ${slashed(file)}`) });
  appendedRow(run, { record: 'judgement', attempt: entry.attempt, accept: true, by: 'parent', reason: 'meets the item' });
}

function acceptNext(run) {
  const action = nextOf(run);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  for (const entry of action.calls) accept(run, entry);
}

function acceptAll(run) {
  let action = nextOf(run);
  while (action.action === 'dispatch') {
    for (const entry of action.calls) accept(run, entry);
    action = nextOf(run);
  }
  assert.equal(action.action, 'done', JSON.stringify(action));
}

function halt(run) {
  recorded(run, { kind: 'halt', evidence: 'the person stopped the run' });
  assert.equal(nextOf(run).action, 'stop');
}

function stoppedAfterAttempt(run) {
  const action = nextOf(run);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  const [entry] = action.calls;
  const file = deliverablePath(run.dir, { key: entry.turn, mode: entry.mode.replace(/^auto-/, '') });
  fs.writeFileSync(file, DONE);
  recorded(run, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}-${++recordCount}` });
  recorded(run, { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: blocked; file: ${slashed(file)}`) });
  halt(run);
}

function reserved(run) {
  const action = nextOf(run);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  return action.calls;
}

function interrupted(run) {
  recorded(run, { kind: 'interrupt', evidence: 'user message: stop here' });
  assert.equal(nextOf(run).action, 'replan');
}

function parseOut(out) {
  const [head, ...rest] = out.split('\n');
  assert.match(head, /^OK resume /, `not an OK line: ${out}`);
  const fields = {};
  for (const token of head.slice('OK resume '.length).split(' ')) {
    const at = token.indexOf('=');
    const value = token.slice(at + 1);
    fields[token.slice(0, at)] = value.startsWith('[') ? JSON.parse(value) : value;
  }
  return { fields, lines: rest.filter((line) => line !== '') };
}

function resume(w, args, session, flags = []) {
  return cli(['resume', '--ws', w.ws, ...args, ...flags.flatMap((token) => ['--flag', token])], session);
}

function resumed(w, args, session, flags) {
  const result = resume(w, args, session, flags);
  assert.equal(result.status, 0, `resume ${args.join(' ')} failed: ${result.err}`);
  return parseOut(result.out);
}

function refusedResume(w, args, pattern, label, status = 1) {
  const result = resume(w, args);
  assert.equal(result.status, status, `${label}: got ${result.status}: ${result.out}${result.err}`);
  assert.equal(result.out, '', `${label}: a refusal prints nothing on stdout`);
  assert.match(result.err, pattern, label);
}

function snapshot(w) {
  const found = new Map();
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const file = path.join(dir, entry.name);
      if (entry.isSymbolicLink()) continue;
      if (entry.isDirectory()) walk(file);
      else found.set(file, fs.readFileSync(file, 'utf8'));
    }
  };
  walk(w.ws);
  return found;
}

function untouched(w, work, label = 'resume') {
  const before = snapshot(w);
  const found = work();
  const after = snapshot(w);
  assert.deepEqual([...after.keys()].sort(), [...before.keys()].sort(), `${label} creates or removes no file`);
  for (const [file, text] of before) assert.equal(after.get(file), text, `${label} left ${file} as it was`);
  return found;
}

function linkDir(target, link) {
  fs.symlinkSync(target, link, 'junction');
}

function applyBody(task, body) {
  const text = fs.readFileSync(task, 'utf8');
  const heading = '## Next Steps\n';
  const start = text.indexOf(heading) + heading.length;
  const end = text.indexOf('<!-- @log:begin -->');
  fs.writeFileSync(task, text.slice(0, start) + body + text.slice(end));
}

const CASES_NAMING_A_RUN = [
  ['the run directory', (run) => run.dir],
  ['its plan table', (run) => path.join(run.dir, 'r0-table.md')],
  ['its request', (run) => path.join(run.dir, 'request.md')],
  ['its approval', (run) => path.join(run.dir, 'approval.md')],
  ['its steps', (run) => path.join(run.dir, 'steps.md')],
  ['its init input', (run) => path.join(run.dir, 'init-input.json')],
  ['its ledger', (run) => path.join(run.dir, 'ledger.jsonl')],
  ['its remaining work', (run) => path.join(run.dir, 'remaining.md')],
];

test('naming a run directory or any record file of it is naming the run, and reads and writes nothing', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const run = planned(w, taskSource(task));
  for (const name of ['request.md', 'approval.md', 'steps.md', 'remaining.md']) fs.writeFileSync(path.join(run.dir, name), 'x\n');
  for (const [label, pick] of CASES_NAMING_A_RUN) {
    const found = untouched(w, () => resumed(w, ['--path', pick(run)]), label);
    assert.equal(found.fields.action, 'start', label);
    assert.equal(found.fields.run, slashed(run.dir), label);
    assert.equal(found.fields.plan, 'r0', label);
    assert.equal(found.fields.hash, run.hash, label);
    assert.equal(found.fields.table, slashed(path.join(run.dir, 'r0-table.md')), label);
    assert.equal(found.fields.kind, 'user-plan', label);
  }
});

test('a relative path is read from the workspace, and --run names the same run as --path', () => {
  const w = workspace();
  const run = planned(w, taskSource(taskIn(w, '1_in_progress', 't.md')), { name: 'rel' });
  const relative = resumed(w, ['--path', path.join('tmp', 'runs', 'rel')]);
  assert.equal(relative.fields.run, slashed(run.dir));
  assert.deepEqual(resumed(w, ['--run', run.dir]), relative);
});

const CASES_DOCUMENTS = [
  ['a deliverable of the run', (w, run) => { const file = path.join(run.dir, '01-survey.md'); fs.writeFileSync(file, 'x'); return file; }],
  ['a document of the workspace', (w) => docIn(w, 'plan.md')],
  ['a file named like a record outside any run', (w) => { const file = path.join(w.ws, 'steps.md'); fs.writeFileSync(file, 'x'); return file; }],
  ['a request.md outside any run', (w) => { const file = path.join(w.ws, 'request.md'); fs.writeFileSync(file, 'x'); return file; }],
  ['a file deeper in a run directory', (w, run) => { fs.mkdirSync(path.join(run.dir, 'sub')); const file = path.join(run.dir, 'sub', 'steps.md'); fs.writeFileSync(file, 'x'); return file; }],
  ['a directory that holds no ledger', (w) => { const dir = path.join(w.ws, 'docs'); fs.mkdirSync(dir); return dir; }],
];

for (const [label, make] of CASES_DOCUMENTS) {
  test(`${label} is an input document, not a run`, () => {
    const w = workspace();
    const run = planned(w, taskSource(taskIn(w, '1_in_progress', 't.md')));
    const file = make(w, run);
    const found = untouched(w, () => resumed(w, ['--path', file]));
    assert.deepEqual(found.fields, { action: 'document', path: slashed(file) });
  });
}

test('a path that does not exist is refused, and so is a flag without its source or two sources', () => {
  const w = workspace();
  refusedResume(w, ['--path', path.join(w.ws, 'missing.md')], /does not exist/, 'missing path');
  refusedResume(w, ['--path', 'a', '--run', 'b'], /exactly one of/, 'two sources', 64);
  refusedResume(w, [], /exactly one of/, 'no source', 64);
  refusedResume(w, ['--project', 'proj'], /needs --sid/, 'project without sid', 64);
  refusedResume(w, ['--project', 'proj', '--sid', 'XYZ'], /12 lowercase hex/, 'bad sid', 64);
  refusedResume(w, ['--run', 'a', '--sid', SID], /go with --project/, 'sid without project', 64);
  assert.equal(cli(['resume', '--run', 'a']).status, 64);
});

function plain(w, name, folder = path.join(w.ws, 'tmp', 'other')) {
  const task = taskIn(w, '1_in_progress', `${name}.md`);
  return planned({ ...w, runs: folder }, taskSource(task), { name });
}

const CASES_PLACE = [
  ['a run directory outside tmp/runs', (w) => plain(w, 'o1').dir, /not a direct entry/],
  ['a run directory nested under tmp/runs', (w) => { const outer = path.join(w.runs, 'outer'); fs.mkdirSync(outer); return plain(w, 'o2', outer).dir; }, /not a direct entry/],
  ['a run directory of another workspace', (w) => { const other = workspace(); return planned(other, taskSource(taskIn(other, '1_in_progress', 'x.md')), { name: 'foreign' }).dir; }, /not a direct entry/],
  ['a link inside tmp/runs to a run elsewhere', (w) => { const real = plain(w, 'o3'); const link = path.join(w.runs, 'linked'); linkDir(real.dir, link); return link; }, /is a link/],
  ['a run under a tmp/runs that is a link', (w) => {
    const elsewhere = workspace();
    const real = planned(elsewhere, taskSource(taskIn(elsewhere, '1_in_progress', 'y.md')), { name: 'viaruns' });
    fs.rmSync(w.runs, { recursive: true });
    linkDir(elsewhere.runs, w.runs);
    return path.join(w.runs, path.basename(real.dir));
  }, /is not inside/],
  ['a run under a tmp that is a link', (w) => {
    const elsewhere = workspace();
    const real = planned(elsewhere, taskSource(taskIn(elsewhere, '1_in_progress', 'z.md')), { name: 'viatmp' });
    fs.rmSync(path.join(w.ws, 'tmp'), { recursive: true });
    linkDir(path.join(elsewhere.ws, 'tmp'), path.join(w.ws, 'tmp'));
    return path.join(w.runs, path.basename(real.dir));
  }, /is not inside/],
  ['a directory of tmp/runs that holds no ledger', (w) => { const dir = path.join(w.runs, 'empty'); fs.mkdirSync(dir); return dir; }, /no-plan/],
];

for (const [label, make, pattern] of CASES_PLACE) {
  for (const flag of ['--run', '--path']) {
    test(`${flag} refuses ${label}`, () => {
      const w = workspace();
      const dir = make(w);
      assert.ok(fs.existsSync(dir), 'the fixture directory exists');
      const found = untouched(w, () => resume(w, [flag, dir]));
      assert.equal(found.status, 1, `${found.out}${found.err}`);
      assert.equal(found.out, '');
      assert.match(found.err, pattern);
    });
  }
}

test('a record file that is a link is no record of a run', () => {
  const w = workspace();
  const run = planned(w, taskSource(taskIn(w, '1_in_progress', 't.md')));
  const target = path.join(w.ws, 'real-steps.md');
  fs.writeFileSync(target, 'x');
  try {
    fs.symlinkSync(target, path.join(run.dir, 'steps.md'), 'file');
  } catch {
    return;
  }
  refusedResume(w, ['--path', path.join(run.dir, 'steps.md')], /is a link/, 'link record');
});

function continuing(w, task, prior, name) {
  const second = planned(w, taskSource(task), {
    name, plan: 'r1', steps: ['1. implement the fix again (from: 2)', '2. review the change (from: 3) (split: capacity)', '   split-reason: reads other files'], from: { file: task, heading_line: 3, taskflow: true },
    input: { items: [{ mode: 'execute', turns: ['01'] }, { mode: 'review-dev', turns: ['02'] }], turns: [{ key: '01', mode: 'execute', inputs: [] }, { key: '02', mode: 'review-dev', inputs: ['01'] }], continues: slashed(prior.dir) },
  });
  return second;
}

test('naming an earlier run of a chain is naming the latest, and the answer says which run was named', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const first = started(w, taskSource(task), { name: 'first' });
  acceptNext(first);
  interrupted(first);
  const second = continuing(w, task, first, 'second');
  const named = untouched(w, () => resumed(w, ['--run', first.dir]));
  assert.equal(named.fields.action, 'start');
  assert.equal(named.fields.run, slashed(second.dir));
  assert.equal(named.fields.named, slashed(first.dir));
  const latest = resumed(w, ['--run', second.dir]);
  assert.equal(latest.fields.run, slashed(second.dir));
  assert.equal(latest.fields.named, undefined);
});

test('a plan with a newer plan of the same todolist is superseded and names it; the newer one starts', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const older = planned(w, taskSource(task), { name: 'older' });
  const newer = planned(w, taskSource(task), { name: 'newer' });
  const old = untouched(w, () => resumed(w, ['--run', older.dir]));
  assert.equal(old.fields.action, 'needs-human');
  assert.equal(old.fields.reason, 'superseded');
  assert.equal(old.fields.newer, slashed(newer.dir));
  assert.equal(resumed(w, ['--run', newer.dir]).fields.action, 'start');
  const other = planned(w, docSource(docIn(w)), { name: 'other' });
  assert.equal(resumed(w, ['--run', other.dir]).fields.action, 'start');
  assert.equal(resumed(w, ['--run', older.dir]).fields.newer, slashed(newer.dir));
});

const CASES_FLAGS_A = [
  { label: 'a plan flag is taken by the start and named in no field', tokens: ['--auto'], planned: [], expect: { 'settings-flags': undefined, 'ignored-flags': undefined, 'start-flags': undefined } },
  { label: 'every plan flag family is taken by the start and named in no field', tokens: ['--replans=1', '--decider=llm'], planned: [], expect: { 'settings-flags': undefined, 'ignored-flags': undefined } },
  { label: 'a range is taken at the start', tokens: ['--until=2'], planned: [], expect: { 'start-flags': ['--until=2'], 'ignored-flags': undefined } },
  { label: 'a gate release is taken at the start', tokens: ['--release-gates=01,02'], planned: [], expect: { 'start-flags': ['--release-gates=01,02'], 'ignored-flags': undefined } },
  { label: 'a bare gate release is taken at the start', tokens: ['--release-gates'], planned: [], expect: { 'start-flags': ['--release-gates'] } },
  { label: 'both families at once split by use', tokens: ['--auto', '--until=2'], planned: [], expect: { 'start-flags': ['--until=2'], 'settings-flags': undefined, 'ignored-flags': undefined } },
  { label: 'a plan made with --auto starts with another plan flag, not as a new plan', tokens: ['--replans=1'], planned: ['--auto'], expect: { 'settings-flags': undefined, 'ignored-flags': undefined } },
  { label: 'a flag the code does not use is named as ignored', tokens: ['--workflow=x'], planned: [], expect: { 'ignored-flags': ['--workflow=x'] } },
];

for (const { label, tokens, planned: fixed, expect } of CASES_FLAGS_A) {
  test(`resume --run, an unstarted plan: ${label}`, () => {
    const w = workspace();
    const run = planned(w, taskSource(taskIn(w, '1_in_progress', 't.md')), { flags: fixed });
    const found = untouched(w, () => resumed(w, ['--run', run.dir], undefined, tokens));
    assert.equal(found.fields.action, 'start');
    for (const [name, value] of Object.entries(expect)) assert.deepEqual(found.fields[name], value, name);
  });
}

test('a range or release that is not written as a step number or turn keys is refused, and a token that is no flag of the five is let by', () => {
  const w = workspace();
  const run = planned(w, taskSource(taskIn(w, '1_in_progress', 't.md')));
  for (const token of ['--until=x', '--until', '--until=1,2', '--release-gates=a', '--release-gates=1', '--release-gates=01,', '--release-gatesx=01']) {
    const found = resume(w, ['--run', run.dir], undefined, [token]);
    const expected = token === '--release-gatesx=01' ? 0 : 1;
    assert.equal(found.status, expected, `${token}: ${found.out}${found.err}`);
  }
});

test('a run whose range was not released and which re-planned is continued with the range named', () => {
  const w = workspace();
  const run = planned(w, docSource(docIn(w)));
  fs.writeFileSync(path.join(run.dir, 'approval.md'), 'user message: go');
  const done = cli(['approve', '--run', run.dir, '--plan', run.plan, '--hash', run.hash, '--kind', 'user-plan', '--until=1'], SESSION_A);
  assert.equal(done.status, 0, done.err);
  acceptNext(run);
  interrupted(run);
  const found = resumed(w, ['--run', run.dir]);
  assert.equal(found.fields.action, 'continue');
  assert.equal(found.fields.until, '1');
});

test('a run whose interruption no next has taken up yet goes on with next, which records the re-plan', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  acceptNext(run);
  appendedRow(run, { record: 'interrupt', evidence: 'user message: stop here' });
  const found = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_A));
  assert.equal(found.fields.action, 'next');
});

test('a plan whose source changed since init is not offered to start: it needs a person', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const run = planned(w, taskSource(task));
  fs.writeFileSync(task, taskText(true, ...THREE_STEPS, 'write the notes'));
  const fields = untouched(w, () => resumed(w, ['--run', run.dir])).fields;
  assert.equal(fields.action, 'needs-human');
  assert.equal(fields.reason, 'source-changed');
});

const ENDED_ROWS = [
  {
    label: 'a run that finished, whose document source holds no task, is over',
    build: (w) => { const run = started(w, docSource(docIn(w))); acceptAll(run); return run; },
    expect: { action: 'over', state: 'done' },
  },
  {
    label: 'a stopped run of a document is continued, and its remaining work is asked for from next',
    build: (w) => { const run = started(w, docSource(docIn(w))); halt(run); fs.rmSync(path.join(run.dir, 'remaining.md')); return run; },
    expect: { action: 'continue', state: 'stopped', 'needs-next': 'yes' },
  },
  {
    label: 'a run that re-planned and was not continued is continued',
    build: (w) => { const run = started(w, docSource(docIn(w))); acceptNext(run); interrupted(run); return run; },
    expect: { action: 'continue', state: 'replanned' },
  },
  {
    label: 'a finished run of a task whose Next Steps are as planned is written back',
    build: (w) => { const run = started(w, taskSource(taskIn(w, '1_in_progress', 't.md'))); acceptAll(run); return run; },
    expect: { action: 'writeback', step: 'next-steps', kept: '0', removed: '3', settles: 'yes' },
  },
  {
    label: 'a stopped run of a task that finished nothing is settled before it is continued',
    build: (w) => { const run = started(w, taskSource(taskIn(w, '1_in_progress', 't.md'))); halt(run); return run; },
    expect: { action: 'writeback', step: 'settle', kept: '3', removed: '0' },
  },
  {
    label: 'a stopped run of a task with an item finished is written back before it is continued',
    build: (w) => { const run = started(w, taskSource(taskIn(w, '1_in_progress', 't.md'))); acceptNext(run); halt(run); return run; },
    expect: { action: 'writeback', step: 'next-steps', removed: '1' },
  },
  {
    label: 'a stopped run of a task that tried an item and finished none, with its Next Steps as planned, is continued',
    build: (w) => { const run = started(w, taskSource(taskIn(w, '1_in_progress', 't.md'))); stoppedAfterAttempt(run); return run; },
    expect: { action: 'continue', state: 'stopped' },
  },
  {
    label: 'a stopped run of a task whose Next Steps changed is over: its work is the task\'s now',
    build: (w) => {
      const task = taskIn(w, '1_in_progress', 't.md');
      const run = started(w, taskSource(task));
      stoppedAfterAttempt(run);
      fs.writeFileSync(task, taskText(true, ...THREE_STEPS, 'write the notes'));
      return run;
    },
    expect: { action: 'over', state: 'stopped' },
  },
];

for (const { label, build, expect } of ENDED_ROWS) {
  test(`resume --run, ${label}`, () => {
    const w = workspace();
    const run = build(w);
    const found = untouched(w, () => resumed(w, ['--run', run.dir]));
    assert.equal(found.fields.run, slashed(run.dir));
    for (const [name, value] of Object.entries(expect)) assert.equal(found.fields[name], value, name);
  });
}

test('a continued run asks for its remaining work by path, and names it present once next wrote it', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  halt(run);
  const file = path.join(run.dir, 'remaining.md');
  fs.rmSync(file);
  assert.equal(resumed(w, ['--run', run.dir]).fields['needs-next'], 'yes');
  fs.writeFileSync(file, '# Remaining\n');
  const found = resumed(w, ['--run', run.dir]).fields;
  assert.equal(found.remaining, slashed(file));
  assert.equal(found['needs-next'], undefined);
});

test('a task run written back by hand, with the body printed by next-steps, then settled, goes from settle to over', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const run = started(w, taskSource(task));
  acceptAll(run);
  const printed = cli(['next-steps', '--run', run.dir]);
  assert.equal(printed.status, 0, printed.err);
  applyBody(task, printed.out.split('\n').slice(1).join('\n'));
  assert.equal(resumed(w, ['--run', run.dir]).fields.step, 'settle');
  assert.equal(cli(['settle', '--run', run.dir]).status, 0);
  const after = resumed(w, ['--run', run.dir]);
  assert.equal(after.fields.action, 'over');
  assert.equal(after.fields.state, 'done');
});

test('a stopped task run that was settled is over, not continued', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const run = started(w, taskSource(task));
  halt(run);
  assert.equal(cli(['settle', '--run', run.dir]).status, 0);
  const found = resumed(w, ['--run', run.dir]);
  assert.equal(found.fields.action, 'over');
  assert.equal(found.fields.state, 'stopped');
});

test('start-time and other flags do not change a run that already started and are named as ignored, and a plan flag for it is refused before anything is written', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  acceptNext(run);
  const found = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_A, ['--until=2', '--workflow=x']));
  assert.equal(found.fields.action, 'next');
  assert.deepEqual(found.fields['ignored-flags'], ['--until=2', '--workflow=x']);
  assert.equal(found.fields['start-flags'], undefined);
  for (const token of ['--auto', '--decider=human', '--replans=0']) {
    const refusedRun = untouched(w, () => resume(w, ['--run', run.dir], SESSION_B, [token, '--until=2']));
    assert.equal(refusedRun.status, 1, `${token}: ${refusedRun.out}${refusedRun.err}`);
    assert.match(refusedRun.err, new RegExp(`${token}: the run .* already started, and plan settings apply only where a run starts or a stopped run is continued: nothing was done\\. The user names the run again without them`));
  }
});

test('a plan flag given for a stopped run is taken by its continuation and named in no field', () => {
  const w = workspace();
  const stopped = started(w, docSource(docIn(w)));
  halt(stopped);
  const found = untouched(w, () => resumed(w, ['--run', stopped.dir], SESSION_A, ['--decider=llm']));
  assert.equal(found.fields.action, 'continue');
  assert.equal(found.fields['settings-flags'], undefined);
  assert.equal(found.fields['ignored-flags'], undefined);
});

test('a running run with no attempt open goes on with next, and its driver session stays', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  acceptNext(run);
  const found = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_A));
  assert.equal(found.fields.action, 'next');
  assert.equal(found.fields.drove, undefined);
});

test('a run whose driver cannot be identified goes on with next and says its session was not checked', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  acceptNext(run);
  const found = untouched(w, () => resumed(w, ['--run', run.dir]));
  assert.equal(found.fields.action, 'next');
  assert.equal(found.fields.session, 'unknown');
  assert.match(found.lines.join('\n'), /cannot be identified/);
});

test('another session takes a running run over with one record, and only that session can then go on', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  acceptNext(run);
  const before = fs.readFileSync(ledgerOf(run), 'utf8').split('\n').length;
  const found = resumed(w, ['--run', run.dir], SESSION_B);
  assert.equal(found.fields.action, 'next');
  assert.equal(found.fields.drove, 'yes');
  assert.equal(found.fields.from, 'session-a');
  assert.equal(fs.readFileSync(ledgerOf(run), 'utf8').split('\n').length, before + 1, 'one record was appended');
  assert.equal(cli(['next', '--run', run.dir], SESSION_B).status, 0);
  const old = cli(['next', '--run', run.dir], SESSION_A);
  assert.equal(old.status, 1);
  assert.match(old.err, /session-b/);
  const again = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_B));
  assert.equal(again.fields.drove, undefined);
});

test('a run with a reservation or a sent call that has no end is not taken over, and its attempts are named', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  const [call] = reserved(run);
  const found = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_B));
  assert.equal(found.fields.action, 'needs-human');
  assert.equal(found.fields.reason, 'unfinished-attempts');
  assert.ok(found.lines.some((line) => line.startsWith(`attempt ${call.attempt}`) && /reservation-expires=/.test(line)), found.lines.join('\n'));
  recorded(run, { kind: 'sent', attempt: call.attempt, call_id: 'call-1' });
  const sent = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_B));
  assert.equal(sent.fields.action, 'needs-human');
  assert.ok(sent.lines.some((line) => line.includes(`attempt ${call.attempt} call_id=call-1`)), sent.lines.join('\n'));
  assert.equal(cli(['next', '--run', run.dir], SESSION_A).status, 0, 'its own session can still go on');
});

test('a dispatch that record handed on and nobody sent holds the run like any reservation: it is not taken over and its attempt is named', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  const [first] = reserved(run);
  const file = deliverablePath(run.dir, { key: first.turn, mode: first.mode.replace(/^auto-/, '') });
  fs.writeFileSync(file, DONE);
  recorded(run, { kind: 'sent', attempt: first.attempt, call_id: 'call-1' });
  recorded(run, { kind: 'response', attempt: first.attempt, reply: lf('did it', `status: ok; file: ${slashed(file)}`) });
  const judged = recorded(run, { kind: 'judgement', attempt: first.attempt, accept: true, reason: 'meets the item' });
  assert.match(judged.out, /^OK next action=dispatch$/m);
  const handed = nextOf(run);
  assert.equal(handed.action, 'dispatch');
  const found = untouched(w, () => resumed(w, ['--run', run.dir], SESSION_B));
  assert.equal(found.fields.action, 'needs-human');
  assert.equal(found.fields.reason, 'unfinished-attempts');
  assert.ok(found.lines.some((line) => line.startsWith(`attempt ${handed.calls[0].attempt}`)), found.lines.join('\n'));
});

test('a run planned for Pi, resumed from Claude Code, is bound to the new host before anything else, and nothing is written', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  acceptNext(run);
  const found = untouched(w, () => resumed(w, ['--run', run.dir], CC_SESSION));
  assert.equal(found.fields.action, 'rebind');
  assert.equal(found.fields.input, slashed(path.join(run.dir, 'rebind-input.json')));
  assert.equal(JSON.parse(found.lines[0]).action, 'rebind');
  assert.equal(resumed(w, ['--run', run.dir], SESSION_A).fields.action, 'next');
});

test('a plan flag for an unstarted plan of another host is neither ignored nor used at the rebind, and is used at the start that follows it', () => {
  const w = workspace();
  const fresh = planned(w, docSource(docIn(w, 'a.md')));
  const moved = untouched(w, () => resumed(w, ['--run', fresh.dir], CC_SESSION, ['--decider=llm']));
  assert.equal(moved.fields.action, 'rebind');
  assert.equal(moved.fields['ignored-flags'], undefined);
  assert.equal(moved.fields['settings-flags'], undefined);
  const begun = untouched(w, () => resumed(w, ['--run', fresh.dir], SESSION_A, ['--decider=llm']));
  assert.equal(begun.fields.action, 'start');
  assert.equal(begun.fields['settings-flags'], undefined);
  assert.equal(begun.fields['ignored-flags'], undefined);
});

test('a task\'s unstarted continuing plan that cannot be matched to the run it continues is presented, not started, by a bare project launch', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const first = started(w, taskSource(task), { name: 'first' });
  const reserved = nextOf(first);
  assert.equal(reserved.action, 'dispatch', JSON.stringify(reserved));
  recorded(first, { kind: 'abandon', attempt: reserved.calls[0].attempt });
  assert.equal(nextOf(first).action, 'stop');
  const second = continuing(w, task, first, 'second');
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'present');
  assert.equal(found.fields.run, slashed(second.dir));
  assert.match(found.lines.join('\n'), /guard: the plan cannot be matched to .*may still be running/);
  assert.equal(resumed(w, ['--run', second.dir]).fields.action, 'start');
});

test('an unstarted plan of another host is bound to this host before it starts, and a stopped run needs no rebind', () => {
  const w = workspace();
  const fresh = planned(w, docSource(docIn(w, 'a.md')));
  assert.equal(untouched(w, () => resumed(w, ['--run', fresh.dir], CC_SESSION)).fields.action, 'rebind');
  const stopped = started(w, docSource(docIn(w, 'b.md')));
  halt(stopped);
  assert.equal(untouched(w, () => resumed(w, ['--run', stopped.dir], CC_SESSION)).fields.action, 'continue');
});

test('an unfinished attempt is named before a rebind is offered', () => {
  const w = workspace();
  const run = started(w, docSource(docIn(w)));
  reserved(run);
  assert.equal(untouched(w, () => resumed(w, ['--run', run.dir], CC_SESSION)).fields.action, 'needs-human');
});

function taskRunWith(w, folder, name, shape = {}, steps = THREE_STEPS, project = 'proj', link = false) {
  const task = taskIn(w, folder, name, steps, project, link);
  return { task, run: planned(w, taskSource(task), shape) };
}

test('a project with a linked task and no run offers a new plan from its Next Steps, and writes nothing', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'new');
  assert.equal(found.fields.task, slashed(task));
  assert.equal(found.fields.items, '3');
  assert.match(found.fields.sha256, /^[0-9a-f]{64}$/);
});

const CASES_NO_CANDIDATE = [
  ['a session that no task holds', (w) => taskIn(w, '1_in_progress', 't.md'), 'aaaaaaaaaaaa', /no-linked-task/],
  ['a task of the session that is not in progress', (w) => taskIn(w, '0_todo', 't.md'), SID, /linked-task-not-in-progress/],
  ['a project that does not exist', () => undefined, SID, /no-project/, 'nope'],
];

for (const [label, make, sid, pattern, project = 'proj'] of CASES_NO_CANDIDATE) {
  test(`a project with nothing to resume and ${label} is refused with the reason`, () => {
    const w = workspace();
    make(w);
    const found = untouched(w, () => resume(w, ['--project', project, '--sid', sid]));
    assert.equal(found.status, 1, `${found.out}${found.err}`);
    assert.equal(found.out, '');
    assert.match(found.err, pattern);
  });
}

test('one unstarted plan of the project\'s task starts, with the table and the hash, and takes a range at its start only', () => {
  const w = workspace();
  const { task, run } = taskRunWith(w, '1_in_progress', 't.md', {}, THREE_STEPS, 'proj', true);
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID], undefined, ['--until=2']));
  assert.equal(found.fields.action, 'start');
  assert.equal(found.fields.run, slashed(run.dir));
  assert.equal(found.fields.hash, run.hash);
  assert.deepEqual(found.fields['start-flags'], ['--until=2']);
  assert.equal(task.length > 0, true);
});

const CASES_GUARDS = [
  ['an inexact selection', { selection: { ...PI_SELECTION, match: 'closest' } }, /selection pro matched its request as closest/],
  ['an agent that declares another model', { input: { agents: [{ ...AGENT, model: ['pi-claude-agent-sdk/other'] }] } }, /declares model/],
];

for (const [label, shape, pattern] of CASES_GUARDS) {
  test(`a bare invocation of a task's unstarted plan with ${label} presents the table and does not start`, () => {
    const w = workspace();
    const { run } = taskRunWith(w, '1_in_progress', 't.md', shape, THREE_STEPS, 'proj', true);
    const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
    assert.equal(found.fields.action, 'present');
    assert.equal(found.fields.run, slashed(run.dir));
    assert.equal(found.fields.table, slashed(path.join(run.dir, 'r0-table.md')));
    assert.match(found.lines.join('\n'), pattern);
    const named = resumed(w, ['--run', run.dir]);
    assert.equal(named.fields.action, 'start', 'a named run is started by the person naming it');
  });
}

test('a task\'s unstarted plan starts whatever plan flags this launch has, and names them in no field', () => {
  const w = workspace();
  const { run } = taskRunWith(w, '1_in_progress', 't.md', { flags: ['--auto'] }, THREE_STEPS, 'proj', true);
  const same = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID], undefined, ['--auto']));
  assert.equal(same.fields.action, 'start');
  assert.equal(same.fields['settings-flags'], undefined);
  assert.equal(same.fields['ignored-flags'], undefined);
  const withRange = resumed(w, ['--project', 'proj', '--sid', SID], undefined, ['--auto', '--until=2']);
  assert.equal(withRange.fields.action, 'start');
  assert.deepEqual(withRange.fields['start-flags'], ['--until=2']);
  const none = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(none.fields.action, 'start');
  assert.equal(none.fields.run, slashed(run.dir));
  assert.equal(none.fields['settings-flags'], undefined);
  const other = resumed(w, ['--project', 'proj', '--sid', SID], undefined, ['--replans=1']);
  assert.equal(other.fields.action, 'start');
  assert.equal(other.fields['settings-flags'], undefined);
  assert.equal(other.fields['ignored-flags'], undefined);
});

test('a plan replaced by a new one is superseded once the new plan exists, and the new one starts', () => {
  const w = workspace();
  const { task, run } = taskRunWith(w, '1_in_progress', 't.md', { flags: ['--auto'], name: 'old' }, THREE_STEPS, 'proj', true);
  const fresh = planned(w, taskSource(task), { name: 'fresh' });
  const found = resumed(w, ['--project', 'proj', '--sid', SID]);
  assert.equal(found.fields.action, 'start');
  assert.equal(found.fields.run, slashed(fresh.dir));
  assert.equal(resumed(w, ['--run', run.dir]).fields.reason, 'superseded');
});

test('a plan whose source changed is replaced by a new plan in a project invocation', () => {
  const w = workspace();
  const { task, run } = taskRunWith(w, '1_in_progress', 't.md', {}, THREE_STEPS, 'proj', true);
  fs.writeFileSync(task, taskText(true, ...THREE_STEPS, 'write the notes'));
  const found = resumed(w, ['--project', 'proj', '--sid', SID]);
  assert.equal(found.fields.action, 'new');
  assert.equal(found.fields.reason, 'source-changed');
  assert.equal(found.fields.supersedes, slashed(run.dir));
});

test('only runs of tasks in 1_in_progress of the named project count, and a superseded or ended run is not a candidate', () => {
  const w = workspace();
  const wanted = taskRunWith(w, '1_in_progress', 'wanted.md', { name: 'wanted' });
  taskRunWith(w, '0_todo', 'todo.md', { name: 'todo' });
  taskRunWith(w, '2_done', 'done.md', { name: 'done' });
  const other = path.join(w.projects, 'other');
  fs.mkdirSync(path.join(other, 'tasks', '1_in_progress'), { recursive: true });
  fs.writeFileSync(path.join(other, 'index.md'), '# other\n');
  taskRunWith(w, '1_in_progress', 'o.md', { name: 'foreign' }, THREE_STEPS, 'other');
  planned(w, docSource(docIn(w)), { name: 'document' });
  const stale = taskRunWith(w, '1_in_progress', 'stale.md', { name: 'stale' });
  planned(w, taskSource(stale.task), { name: 'later' });
  const ended = taskIn(w, '1_in_progress', 'ended.md');
  const finished = started(w, taskSource(ended), { name: 'ended' });
  halt(finished);
  assert.equal(cli(['settle', '--run', finished.dir]).status, 0);
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'choose', JSON.stringify(found));
  const names = found.lines.map((line) => path.basename(/run=(\S+)/.exec(line)?.[1] ?? '-')).sort();
  assert.deepEqual(names, ['-', 'later', 'wanted']);
  assert.ok(found.lines.some((line) => !line.includes('run=') && line.includes('action=new')), 'the linked task with no run of its own is the new candidate');
  assert.equal(wanted.run.dir.length > 0, true);
});

function candidateField(found, index, name) {
  const line = found.lines[index];
  return new RegExp(`(?:^| )${name}=(\\S+)`).exec(line)?.[1];
}

test('two candidates are listed with how to pick each, and nothing is written until one is picked', () => {
  const w = workspace();
  const first = taskRunWith(w, '1_in_progress', 'a.md', { name: 'ra' });
  const second = taskRunWith(w, '1_in_progress', 'b.md', { name: 'rb' });
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID], SESSION_B));
  assert.equal(found.fields.action, 'choose');
  assert.equal(found.fields.candidates, '2');
  assert.equal(candidateField(found, 0, 'action'), 'start');
  const dirs = [0, 1].map((index) => candidateField(found, index, 'run')).sort();
  assert.deepEqual(dirs, [slashed(first.run.dir), slashed(second.run.dir)].sort());
  assert.equal(found.lines.length, 2);
  for (const [index, dir] of [[0, candidateField(found, 0, 'run')], [1, candidateField(found, 1, 'run')]]) {
    assert.ok(found.lines[index].includes(`--pick ${dir}`), `the line carries the way to pick ${dir}`);
  }
  const picked = resumed(w, ['--project', 'proj', '--sid', SID, '--pick', second.run.dir]);
  assert.equal(picked.fields.action, 'start');
  assert.equal(picked.fields.run, slashed(second.run.dir));
  refusedResume(w, ['--project', 'proj', '--sid', SID, '--pick', path.join(w.runs, 'nowhere')], /is not a candidate/, 'a pick that is none');
  refusedResume(w, ['--project', 'proj', '--sid', SID, '--pick', 'new'], /is not a candidate/, 'new is not offered');
});

test('picking a running run is where it is taken over, and a listing never takes one over', () => {
  const w = workspace();
  const { run } = (() => {
    const task = taskIn(w, '1_in_progress', 'a.md');
    return { run: started(w, taskSource(task), { name: 'running' }) };
  })();
  acceptNext(run);
  taskRunWith(w, '1_in_progress', 'b.md', { name: 'second' });
  const before = fs.readFileSync(ledgerOf(run), 'utf8');
  const listed = resumed(w, ['--project', 'proj', '--sid', SID], SESSION_B);
  assert.equal(listed.fields.action, 'choose');
  assert.equal(fs.readFileSync(ledgerOf(run), 'utf8'), before, 'listing leaves the driver');
  const picked = resumed(w, ['--project', 'proj', '--sid', SID, '--pick', run.dir], SESSION_B);
  assert.equal(picked.fields.action, 'next');
  assert.equal(picked.fields.drove, 'yes');
});

test('the linked task with no run of its own is a candidate beside the runs of other tasks, and picks as new', () => {
  const w = workspace();
  taskRunWith(w, '1_in_progress', 'other.md', { name: 'ro' });
  const linked = taskIn(w, '1_in_progress', 'linked.md');
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'choose');
  const actions = found.lines.map((line) => /action=(\S+)/.exec(line)[1]).sort();
  assert.deepEqual(actions, ['new', 'start']);
  const fresh = resumed(w, ['--project', 'proj', '--sid', SID, '--pick', 'new']);
  assert.equal(fresh.fields.action, 'new');
  assert.equal(fresh.fields.task, slashed(linked));
});

const CHAIN_STATES = [
  ['a plan that is not started', (w, task) => planned(w, taskSource(task)), 'start'],
  ['a run going on', (w, task) => { const run = started(w, taskSource(task)); acceptNext(run); return run; }, 'next'],
  ['a run with a call open', (w, task) => { const run = started(w, taskSource(task)); reserved(run); return run; }, 'needs-human'],
  ['a run that re-planned', (w, task) => { const run = started(w, taskSource(task)); acceptNext(run); interrupted(run); return run; }, 'continue'],
  ['a finished run that is not written back', (w, task) => { const run = started(w, taskSource(task)); acceptAll(run); return run; }, 'writeback'],
  ['a stopped run that is not written back', (w, task) => { const run = started(w, taskSource(task)); stoppedAfterAttempt(run); return run; }, 'continue'],
];

for (const [label, build, action] of CHAIN_STATES) {
  test(`a project invocation counts ${label} as the one candidate and answers ${action}`, () => {
    const w = workspace();
    const task = taskIn(w, '1_in_progress', 't.md');
    const run = build(w, task);
    const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID], SESSION_A));
    assert.equal(found.fields.action, action);
    assert.equal(found.fields.run, slashed(run.dir));
  });
}

test('a run that is over is no candidate: the linked task gets a new plan instead', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const run = started(w, taskSource(task));
  halt(run);
  assert.equal(cli(['settle', '--run', run.dir]).status, 0);
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'new');
  assert.equal(found.fields.task, slashed(task));
});

test('a new plan names the remaining work of the unsettled stopped runs of the same todolist, and only those that exist', () => {
  const w = workspace();
  const task = taskIn(w, '1_in_progress', 't.md');
  const stopped = started(w, taskSource(task), { name: 'stopped' });
  stoppedAfterAttempt(stopped);
  fs.writeFileSync(path.join(stopped.dir, 'remaining.md'), '# Remaining\n');
  const quiet = started(w, taskSource(task), { name: 'quiet' });
  halt(quiet);
  fs.rmSync(path.join(quiet.dir, 'remaining.md'));
  fs.writeFileSync(task, taskText(true, ...THREE_STEPS, 'write the notes'));
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'new');
  assert.deepEqual(found.fields.context, [slashed(path.join(stopped.dir, 'remaining.md'))]);
});

test('a ledger that does not read, and a link in tmp/runs, are counted and never fail the others', () => {
  const w = workspace();
  const { run } = taskRunWith(w, '1_in_progress', 't.md', { name: 'good' }, THREE_STEPS, 'proj', true);
  const bad = path.join(w.runs, 'bad');
  fs.mkdirSync(bad);
  fs.writeFileSync(path.join(bad, 'ledger.jsonl'), 'not json\n');
  const away = path.join(w.ws, 'away');
  fs.mkdirSync(away);
  linkDir(away, path.join(w.runs, 'linked'));
  const found = untouched(w, () => resumed(w, ['--project', 'proj', '--sid', SID]));
  assert.equal(found.fields.action, 'start');
  assert.equal(found.fields.run, slashed(run.dir));
  assert.equal(found.fields.unreadable, '2');
});
NODE
