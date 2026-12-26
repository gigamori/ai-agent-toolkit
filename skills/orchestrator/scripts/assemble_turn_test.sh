#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && (pwd -W 2>/dev/null || pwd))
MSYS_NO_PATHCONV=1 node - "$scripts" <<'NODE'
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const {test, after} = require('node:test');
const os = require('node:os');
const scripts = process.argv[2];
const generator = path.join(scripts, 'assemble_turn.js');
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'mo-assemble-'));
after(() => fs.rmSync(scratch, {recursive:true, force:true}));
const ws = path.join(scratch, 'ws');
const projectDir = path.join(ws, '_projects', 'local');
const other = path.join(scratch, 'other', '_projects', 'foreign');
for (const dir of [projectDir, other]) {
  fs.mkdirSync(path.join(dir, '..', '_state'), {recursive:true});
  fs.mkdirSync(dir, {recursive:true});
  fs.writeFileSync(path.join(dir, 'index.md'), '# Project\n');
  fs.writeFileSync(path.join(dir, 'rules.md'), 'Material only.\n');
}
function run(script, args) {
  const r = spawnSync(process.execPath, [script, ...args], {encoding:'utf8'});
  assert.ifError(r.error);
  return r;
}
function resolve(name) { return run(path.join(scripts, 'taskflow_pj.js'), ['--ws', ws, name]); }
const p = resolve('local');
assert.equal(p.status, 0, p.stderr);
const project = JSON.parse(p.stdout);
const binding = 'host-ref:approved;$*';
const runDir = path.join(ws, 'tmp', 'runs', 'run');
fs.mkdirSync(runDir, {recursive:true});
const documentPath = path.join(ws, 'design $&.md');
const common = 'Keep the public API unchanged.\nRun the whole suite before you report.';
const tableSource = {kind:'document', file:path.join(runDir, 'input-todolist.md'), heading_line:0, sha256:'d'.repeat(64)};
const stepsSource = {kind:'document', file:path.join(runDir, 'steps.md'), heading_line:0, sha256:'e'.repeat(64),
  from:{file:documentPath, heading_line:0, sha256:'d'.repeat(64), items:2, marks:[]}};
const rows = [{item:1, text:'a', mode:'execute', turns:['01'], source:'user', evidence:{approvalRef:'ap1'}}];
function table(name, content) {
  const file = path.join(runDir, name);
  fs.writeFileSync(file, typeof content === 'string' ? content : JSON.stringify(content));
  return file;
}
const plainTable = table('r0-task-sources.json', {plan:'r0', source:tableSource, items:rows});
const commonTable = table('r1-task-sources.json', {plan:'r1', source:tableSource, items:rows, common});
const stepsTable = table('r2-task-sources.json', {plan:'r2', source:stepsSource, items:rows, common});
const bareStepsTable = table('r3-task-sources.json', {plan:'r3', source:stepsSource, items:rows});
const base = {harness:'pi', kind:'planned', mode:'execute', taskSource:'user', approval:'user-plan', startBasis:'the user launched this run with `--auto`', sources:plainTable, role:null, task:'検査資料を読み、結果を報告する。', part:null,
  inputs:[path.join(other, 'rules.md')], project, deliverable:path.join(ws,'01-execute.md'),
  agent:'general-purpose', expectedResolution:binding, timeout:1800};
function build(script, input) {
  const dir = path.dirname(script);
  for (const key of Object.keys(require.cache)) if (path.dirname(key) === dir) delete require.cache[key];
  const {UsageError, Refusal} = require(path.join(dir, 'gate_util.js'));
  const oneLine = (text) => String(text).replace(/[\r\n]+/g, ' ');
  try {
    return {status:0, stdout:JSON.stringify(require(script).buildCall(input)) + '\n', stderr:''};
  } catch (error) {
    if (error instanceof UsageError) return {status:64, stdout:'', stderr:`assemble_turn: ${oneLine(error.message)}\n`};
    if (error instanceof Refusal) return {status:1, stdout:'', stderr:`assemble_turn: ${oneLine(error.message)}\n`};
    return {status:70, stdout:'', stderr:`assemble_turn: internal error: ${oneLine(error && error.stack ? error.stack : error)}\n`};
  }
}
function generate(overrides, script = generator) {
  return build(script, {...base, ...overrides});
}
function args(overrides) {
  const r = generate(overrides);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stderr, '');
  return JSON.parse(r.stdout);
}
function checkRefused(r, diagnostic) {
  assert.equal(r.status, 1, `expected preflight refusal; got ${r.status}; emitted ${r.stdout.slice(0, 80)}; stderr ${r.stderr}`);
  assert.equal(r.stdout, '');
  assert.match(r.stderr, diagnostic);
}
function checkRejected(r, diagnostic) {
  assert.equal(r.status, 64, `expected input rejection; got ${r.status}; emitted ${r.stdout.slice(0, 80)}; stderr ${r.stderr}`);
  assert.equal(r.stdout, '');
  assert.match(r.stderr, /^assemble_turn: [^\n]+\n$/);
  assert.match(r.stderr, diagnostic);
}
const naked = {task:'pj:foreign\nInspect the source.', inputs:[]};
test('refuses original bare-tag shape and emits no launch arguments', () => checkRefused(generate(naked), /task:1: bare project tag/));
test('refuses discovery in a split share', () => checkRefused(generate({part:'Read.\npj:?'}), /part:2: bare project tag/));
test('refuses a second project rules block', () => checkRefused(generate({task:'Inspect.\nProject rules: this task belongs to a different project.'}), /task:2: project rules block/));
test('the fixed turn project is independent of external rules passed as input material', () => {
  const o = args({});
  assert.deepEqual(Object.keys(o).sort(), ['agent','expectedResolution','nested','task','timeout']);
  assert.equal(o.expectedResolution, binding);
  assert.equal(o.nested,false);
  assert.equal(o.timeout,1800);
  assert.equal((o.task.match(/^Project rules:/gm) || []).length,1);
  assert.match(o.task,/^Project rules: this task belongs to the taskflow project local\.$/m);
  assert.ok(o.task.includes(project.rules));
  assert.ok(o.task.indexOf(base.inputs[0]) < o.task.indexOf('Project rules:'));
  assert.ok(o.task.indexOf('Project rules:') < o.task.indexOf(`Write your deliverable to: ${base.deliverable}`));
  assert.ok(!o.task.includes(binding));
});
test('Claude Code gets one background Agent object with the approved model', () => {
  const o = args({harness:'cc', description:'Inspect example source', model:'sonnet'});
  assert.deepEqual(o,{description:'Inspect example source',prompt:args({}).task,subagent_type:'general-purpose',model:'sonnet',run_in_background:true});
});
test('Claude Code names the approved agent as subagent_type and takes no default of its own', () => {
  const cc = {harness:'cc', description:'Inspect example source', model:'sonnet'};
  assert.equal(args({...cc, agent:'reviewer'}).subagent_type, 'reviewer');
  assert.equal(args({...cc, agent:'llm-wiki:wiki-lint'}).subagent_type, 'llm-wiki:wiki-lint');
  checkRejected(generate({...cc, agent:undefined}), /agent: expected non-empty string/);
  checkRejected(generate({...cc, agent:null}), /agent: expected non-empty string/);
  assert.equal(args({...cc, agent:'orchestrator-turn'}).subagent_type, 'orchestrator-turn');
  assert.deepEqual(Object.keys(args({...cc, agent:'reviewer'})).sort(), ['description','model','prompt','run_in_background','subagent_type']);
});
test('a decision-rerun gives the previous attempt record by path: Pi in handoff, Claude Code as its own paragraph', () => {
  const record = path.join(ws, '02-review-dev-$&-last-reply.md');
  const sentence = JSON.parse(fs.readFileSync(path.join(scripts, 'prompt_fragments.json'), 'utf8')).lastReply.replace('<last reply path>', () => record);
  const rerun = {kind:'decision-rerun', mode:'review-dev', taskSource:undefined, lastReply:record};
  const pi = args(rerun);
  assert.deepEqual(Object.keys(pi).sort(), ['agent','contextMode','expectedResolution','handoff','nested','task','timeout']);
  assert.equal(pi.contextMode, 'handoff');
  assert.equal(pi.handoff, sentence);
  assert.ok(!pi.task.includes(record), 'the Pi task repeats the record path');
  assert.deepEqual(pi.task, args({...rerun, lastReply:undefined}).task);
  const cc = args({...rerun, harness:'cc', description:'d', model:'sonnet'});
  assert.deepEqual(Object.keys(cc).sort(), ['description','model','prompt','run_in_background','subagent_type']);
  assert.ok(cc.prompt.includes(`\n\n${sentence}\n\n`), 'the sentence is not its own paragraph');
  assert.ok(cc.prompt.indexOf(`Context to read: ${base.inputs[0]}`) < cc.prompt.indexOf(sentence));
  assert.ok(cc.prompt.indexOf(sentence) < cc.prompt.indexOf('Project rules:'));
  assert.deepEqual(Object.keys(args({kind:'decision-rerun', mode:'review-dev', taskSource:undefined})).sort(), ['agent','expectedResolution','nested','task','timeout']);
});
test('planned split, amendment, recovery, decision and rerun preserve their contracts', () => {
  const cases = [['planned','execute','ok|failed|blocked|needs-human|needs-decision'],['planned','review-doc','ok|blocked|needs-human|needs-decision'],
    ['recovery-debug','debug','ok|blocked|needs-human|needs-decision'],['recovery-reexecute','execute','ok|failed|blocked|needs-human|needs-decision'],
    ['decision-turn','review-dev','ok|blocked|needs-human'],['decision-rerun','review-dev','ok|blocked|needs-human|needs-decision']];
  const remaining = path.join(ws,'$&-remaining.md');
  for (const [kind,mode,status] of cases) {
    const decision = kind === 'decision-turn';
    const o = args({kind,mode,role:'reviewer', task:'Amended instructions.', part:'Own this split.', ...decision && {remaining}});
    assert.match(o.task,/^role: reviewer$/m);
    assert.ok(o.task.includes('Task: Amended instructions.'));
    assert.ok(o.task.includes('Part: Own this split.'));
    assert.match(o.task,/^Project rules: this task belongs to the taskflow project local\.$/m);
    const tail = o.task.split('Reply contract — the FINAL line of your reply must be exactly:\n')[1];
    assert.equal(tail.split('\n')[0],`status: <${status}>; file: <path>`);
    assert.match(tail,/wrap it in backticks\.$/);
    assert.equal(tail.includes('Use `needs-decision` only'),!decision);
    assert.equal(tail.includes('Use `failed` only'),mode === 'execute');
    assert.equal(o.task.includes(remaining),decision);
  }
});
const fragmentText = JSON.parse(fs.readFileSync(path.join(scripts, 'prompt_fragments.json'), 'utf8'));
const autoSteps = fragmentText.autoStepsTask.replaceAll('<document path>', () => documentPath).replaceAll('<start basis>', () => base.startBasis);
const approvalParagraphs = (prompt) => prompt.split('\n\n').filter((paragraph) => paragraph.startsWith('Approval in this run:') || paragraph.startsWith('Start basis:'));
test('steps a model wrote for a run started with --auto get the auto-steps approval naming their document', () => {
  for (const mode of ['execute', 'auto-plan', 'survey']) {
    assert.deepEqual(approvalParagraphs(args({mode, sources:stepsTable, approval:'auto-invocation'}).task), [autoSteps]);
    assert.deepEqual(approvalParagraphs(args({mode, sources:bareStepsTable, approval:'auto-invocation'}).task), [autoSteps]);
  }
  assert.ok(autoSteps.includes(documentPath), 'the document path is not substituted verbatim');
});
test('an asking mode needs a known approval kind', () => {
  checkRejected(generate({approval:undefined}), /approval: expected user-plan, auto-invocation or continue-request/);
  checkRejected(generate({approval:'derived'}), /approval: expected user-plan, auto-invocation or continue-request/);
});
test('a request to continue starts model-written steps on the auto-steps approval with the start basis it was given', () => {
  const basis = 'the user\'s request to continue the earlier run: "carry on"';
  const prompt = args({sources:stepsTable, approval:'continue-request', startBasis:basis}).task;
  assert.deepEqual(approvalParagraphs(prompt), [fragmentText.autoStepsTask.replaceAll('<document path>', () => documentPath).replaceAll('<start basis>', () => basis)]);
  assert.ok(prompt.includes(`Start basis: ${basis}. `));
  assert.deepEqual(approvalParagraphs(args({sources:plainTable, approval:'continue-request', startBasis:basis}).task), [fragmentText.approvedTask]);
});
test('model-written steps started without a user plan need the basis they started on', () => {
  for (const approval of ['auto-invocation', 'continue-request']) {
    checkRejected(generate({sources:stepsTable, approval, startBasis:undefined}), /startBasis: expected non-empty string/);
    checkRejected(generate({sources:stepsTable, approval, startBasis:'  '}), /startBasis: expected non-empty string/);
  }
  assert.ok(args({sources:plainTable, approval:'auto-invocation', startBasis:undefined}).task.includes(fragmentText.approvedTask));
});
const commonParagraph = `Common to every step:\n${common}`;
test('the block common to every step reaches every turn kind after its Task and Part lines and before its approval and inputs', () => {
  const cases = [{}, {mode:'review-doc', taskSource:undefined}, {kind:'recovery-debug', mode:'debug', taskSource:undefined},
    {kind:'recovery-reexecute'}, {kind:'decision-turn', mode:'review-dev', taskSource:undefined, remaining:path.join(ws,'02a-remaining.md')},
    {kind:'decision-rerun', mode:'review-dev', taskSource:undefined}];
  for (const overrides of cases) {
    for (const sources of [commonTable, stepsTable]) {
      const prompt = args({...overrides, sources, part:'Own this split.', approval:'auto-invocation'}).task;
      const paragraphs = prompt.split('\n\n');
      const at = paragraphs.indexOf(commonParagraph);
      assert.notEqual(at, -1, `no common block for ${JSON.stringify(overrides)}`);
      assert.equal(paragraphs.filter((paragraph) => paragraph.startsWith('Common to every step:')).length, 1);
      assert.equal(paragraphs[at - 1], 'Part: Own this split.');
      assert.ok(['Approval in this run:', 'Start basis:', 'Your Task line is the work of an earlier turn', 'Context to read:'].some((head) => paragraphs[at + 1].startsWith(head)));
    }
  }
});
test('the common block is held to the task\'s project-tag rules', () => {
  const tagged = table('r4-task-sources.json', {plan:'r4', source:tableSource, items:rows, common:'Keep it small.\npj:foreign'});
  checkRefused(generate({sources:tagged}), /common:2: bare project tag/);
  const quoted = table('r5-task-sources.json', {plan:'r5', source:tableSource, items:rows, common:'Quote `pj:foreign` as written.'});
  assert.ok(args({sources:quoted}).task.includes('Common to every step:\nQuote `pj:foreign` as written.'));
});
test('retry changes only deliverable and approved attempt deadline on Pi', () => {
  const first = args({});
  const deliverable = path.join(ws,'01-execute-attempt2.md');
  assert.deepEqual(args({deliverable,timeout:5000}),{...first,timeout:5000,task:first.task.replace(base.deliverable,deliverable)});
});
const decisionInput = {kind:'decision-turn', mode:'review-dev', taskSource:undefined, remaining:path.join(ws,'02a-remaining.md')};
test('a decision turn reads the remaining steps, writes no steps and answers whether they change', () => {
  const prompt = args(decisionInput).task;
  assert.ok(prompt.includes(`${decisionInput.remaining} lists the steps of this run not yet executed.`));
  assert.match(prompt, /^adjudication: work-state=<complete\|stopped>; option=<listed\|unlisted>; plan=<unchanged\|changed>$/m);
  assert.ok(!prompt.includes('-tail.md'), 'the decision turn is told to write a tail');
});
const shapeCases = [
  ['a multiline role', {role:'a\nb'}, /role: expected single line/],
  ['a missing Pi agent', {agent:undefined}, /agent: expected non-empty string/],
  ['a missing Pi binding', {expectedResolution:undefined}, /expectedResolution: expected non-empty string/],
  ['a missing Claude Code model', {harness:'cc', description:'d'}, /model: invalid Claude Code binding/],
];
for (const [name, overrides, diagnostic] of shapeCases) {
  test(`rejects ${name} as a usage error with no launch arguments`, () => checkRejected(generate(overrides), diagnostic));
}
const paragraphsOf = (prompt) => prompt.split('\n\n');
const contextAt = (paragraphs) => paragraphs.findIndex((paragraph) => paragraph.startsWith('Context to read:'));
test('a recovery turn is told what it does, right before the files it reads', () => {
  const cases = [[{kind:'recovery-debug', mode:'debug', taskSource:undefined}, fragmentText.recoveryDebug], [{kind:'recovery-reexecute'}, fragmentText.recoveryReexecute]];
  for (const [overrides, sentence] of cases) {
    const paragraphs = paragraphsOf(args(overrides).task);
    assert.equal(paragraphs.indexOf(sentence), contextAt(paragraphs) - 1, `${overrides.kind}: sentence not right before Context to read`);
    checkRejected(generate({...overrides, inputs:[]}), new RegExp(`inputs: a ${overrides.kind} turn reads the earlier turn's file first`));
  }
  for (const overrides of [{}, {mode:'debug', taskSource:undefined}, {kind:'decision-rerun', mode:'review-dev', taskSource:undefined}]) {
    const prompt = args(overrides).task;
    assert.ok(!prompt.includes(fragmentText.recoveryDebug) && !prompt.includes(fragmentText.recoveryReexecute));
  }
});
test('a decision-rerun that comes from a recovery turn is told what that recovery turn was told, right before the files it reads', () => {
  const cases = [[{kind:'decision-rerun', mode:'debug', taskSource:undefined, recovery:'recovery-debug'}, fragmentText.recoveryDebug], [{kind:'decision-rerun', recovery:'recovery-reexecute'}, fragmentText.recoveryReexecute]];
  for (const [overrides, sentence] of cases) {
    const paragraphs = paragraphsOf(args(overrides).task);
    assert.equal(paragraphs.indexOf(sentence), contextAt(paragraphs) - 1, `${overrides.recovery}: sentence not right before Context to read`);
    checkRejected(generate({...overrides, inputs:[]}), new RegExp(`inputs: a ${overrides.recovery} turn reads the earlier turn's file first`));
  }
  const plain = args({kind:'decision-rerun', mode:'review-dev', taskSource:undefined}).task;
  assert.ok(!plain.includes(fragmentText.recoveryDebug) && !plain.includes(fragmentText.recoveryReexecute), 'a rerun of a planned turn carries a recovery sentence');
});
test('the previous-attempt sentence of a re-execution rerun points to this prompt, not to a Task line that says to do the work again', () => {
  const record = path.join(ws, '01b-execute-last-reply.md');
  const rerun = {kind:'decision-rerun', recovery:'recovery-reexecute', taskSource:undefined, lastReply:record};
  const onPi = args(rerun);
  const onCc = args({...rerun, harness:'cc', description:'d', model:'sonnet'});
  for (const text of [`${onPi.task}\n\n${onPi.handoff}`, onCc.prompt]) {
    assert.ok(text.includes('what to do now comes from this prompt and the decision among your inputs'), 'the sentence does not point to the prompt');
    assert.ok(!text.includes('what to do now comes from your Task line'), 'the sentence points to the Task line the recovery turn must not redo');
  }
});
test('a turn a human gate held says a person approved the gate\'s work, by path or as carried', () => {
  const target = path.join(ws, '01-plan $&.md');
  const held = paragraphsOf(args({approvals:[target, null]}).task);
  const sentence = fragmentText.gateApproved.replace('<deliverable path>', () => target);
  assert.ok(sentence.includes(target));
  assert.equal(held.indexOf(sentence), contextAt(held) - 2);
  assert.equal(held.indexOf(fragmentText.gateApprovedCarried), contextAt(held) - 1);
  assert.ok(held.indexOf(fragmentText.approvedTask) < held.indexOf(sentence));
  const plain = args({}).task;
  assert.ok(!plain.includes('A person approved'));
  assert.deepEqual(args({approvals:[]}).task, plain);
  checkRejected(generate({approvals:['01-plan.md']}), /approvals\[0\]: expected absolute path/);
  checkRejected(generate({approvals:target}), /approvals: expected an array/);
});
test('a gate\'s target is asked, right after its deliverable path, for what the person who approves it should decide', () => {
  const asked = paragraphsOf(args({approver:true}).task);
  const at = asked.findIndex((paragraph) => paragraph.startsWith('Write your deliverable to: '));
  assert.equal(asked[at + 1], fragmentText.approverSection);
  assert.ok(fragmentText.approverSection.includes('`## For the approver`'));
  assert.ok(fragmentText.approverSection.includes('Put no question there'), 'the section lists what the person approves, and a choice still open is a Decision request');
  assert.ok(!args({}).task.includes(fragmentText.approverSection));
  assert.deepEqual(args({approver:false}).task, args({}).task);
  checkRejected(generate({approver:'yes'}), /approver: expected a boolean/);
});
test('a turn whose gate the user released ahead of its target is told that, which is not an approval of the work', () => {
  const target = path.join(ws, '01-plan $&.md');
  const held = paragraphsOf(args({approvals:[{early:true}, target]}).task);
  assert.equal(held.indexOf(fragmentText.gateReleasedEarly), contextAt(held) - 2);
  assert.ok(!fragmentText.gateReleasedEarly.includes('A person approved'));
  assert.ok(held.indexOf(fragmentText.approvedTask) < held.indexOf(fragmentText.gateReleasedEarly));
  checkRejected(generate({approvals:[{early:false}]}), /approvals\[0\]: expected absolute path/);
});
test('every turn reads the plan\'s document last: the source file, or the document its steps.md was written from', () => {
  const slashed = (p) => p.split(path.sep).join('/');
  assert.ok(args({}).task.includes(`\n\nContext to read: ${base.inputs[0]}, ${slashed(tableSource.file)}\n\n`), 'planned turn');
  assert.ok(args({inputs:[]}).task.includes(`\n\nContext to read: ${slashed(tableSource.file)}\n\n`), 'a turn with no input');
  assert.ok(args({sources:stepsTable}).task.includes(`\n\nContext to read: ${base.inputs[0]}, ${slashed(documentPath)}\n\n`), 'steps.md source');
  const debug = args({kind:'recovery-debug', mode:'debug', taskSource:undefined}).task;
  assert.ok(debug.includes(`\n\nContext to read: ${base.inputs[0]}, ${slashed(tableSource.file)}\n\n`), 'the earlier turn\'s file stays first');
});

const clauseOf = (prompt) => prompt.slice(prompt.indexOf('Use `needs-decision` only'));
test('the Decision request clause fixes its heading and four labels as literal line starts, with no numbering or subheadings', () => {
  const cases = [{}, {mode:'review-doc', taskSource:undefined}, {mode:'debug', kind:'recovery-debug', taskSource:undefined}, {kind:'recovery-reexecute'}, {kind:'decision-rerun', mode:'review-dev', taskSource:undefined}];
  for (const overrides of cases) {
    const prompt = args(overrides).task;
    assert.ok(prompt.includes('Use `needs-decision` only'), `${JSON.stringify(overrides)}: no clause`);
    assert.match(prompt, /^## Decision request$/m, `${JSON.stringify(overrides)}: the heading is not a line of its own`);
    for (const label of ['Question', 'Options', 'Impact on remaining steps', 'Work state']) {
      assert.match(prompt, new RegExp(`^${label}: `, 'm'), `${JSON.stringify(overrides)}: ${label} is not a line start`);
    }
    assert.match(clauseOf(prompt), /numbering/i);
    assert.match(clauseOf(prompt), /subheading/i);
  }
});
test('a decision turn is not offered the Decision request clause', () => {
  const prompt = args(decisionInput).task;
  assert.ok(!prompt.includes('Use `needs-decision` only'));
  assert.doesNotMatch(prompt, /^## Decision request$/m);
});
test('every reply contract tells a needs-human or blocked reply to end its gist with a Work state line after Reason and Human request', () => {
  const cases = [{}, {mode:'review-doc', taskSource:undefined}, {kind:'recovery-debug', mode:'debug', taskSource:undefined}, {kind:'recovery-reexecute'}, decisionInput, {kind:'decision-rerun', mode:'review-dev', taskSource:undefined}];
  const line = 'Work state: <complete|stopped>';
  for (const overrides of cases) {
    const prompt = args(overrides).task;
    const placement = prompt.indexOf('Human request: <');
    assert.notEqual(placement, -1, `${JSON.stringify(overrides)}: no Human request line`);
    assert.ok(prompt.indexOf(line, placement) > placement, `${JSON.stringify(overrides)}: no Work state line after the Human request line`);
  }
});

const taskFile = path.join(runDir, '01-task.md').split(path.sep).join('/');
const viaFile = {taskFile, deadline:900};
function assembled(overrides) {
  const dir = path.dirname(generator);
  for (const key of Object.keys(require.cache)) if (path.dirname(key) === dir) delete require.cache[key];
  return require(generator).buildTurn({...base, ...viaFile, ...overrides});
}
const modeText = (name) => fs.readFileSync(path.join(scripts, '..', 'modes', `${name}.md`), 'utf8').replace(/\r\n/g, '\n').replace(/\n$/, '');
const pointerSentence = () => fragmentText.taskPointer.replaceAll('<task path>', () => taskFile);
const deadlineSentence = (seconds = 900) => fragmentText.turnDeadline.replaceAll('<seconds>', () => String(seconds));
const STATUS_SHAPE = 'Reply contract \u2014 the FINAL line of your reply must be exactly:\nstatus: <ok|failed|blocked|needs-human|needs-decision>; file: <path>';
test('a turn given a task file keeps in its arguments the mode and role header, the mode rules, one pointer sentence and the status line shape', () => {
  const {call, task} = assembled({role:'reviewer'});
  assert.deepEqual(Object.keys(call).sort(), ['agent','expectedResolution','nested','task','timeout']);
  const paragraphs = call.task.split('\n\n');
  assert.equal(paragraphs.at(-2), pointerSentence());
  assert.equal(paragraphs.at(-1), STATUS_SHAPE);
  assert.match(call.task, /^role: reviewer$/m);
  assert.match(call.task, /^mode: execute$/m);
  assert.ok(call.task.includes(modeText('execute')) && call.task.includes(modeText('_common')) && call.task.startsWith(modeText('_meta_role')));
  for (const left of [`Task: ${base.task}`, 'Context to read:', 'Project rules:', 'Write your deliverable to:', base.deliverable, fragmentText.approvedTask, 'Use `needs-decision` only', 'Use `failed` only', fragmentText.turnDeadline.split('<seconds>')[0]]) {
    assert.ok(!call.task.includes(left), `the arguments still carry: ${left}`);
  }
  assert.equal(typeof task, 'string');
});
test('the task file holds, in the order of an inline prompt, what the arguments no longer carry, with the deadline sentence before the reply contract', () => {
  const inline = args({}).task;
  const {task} = assembled({});
  const deadline = deadlineSentence();
  assert.equal(task, `${inline.slice(inline.indexOf('Task: ')).replace('\n\nReply contract', `\n\n${deadline}\n\nReply contract`)}\n`);
  assert.ok(!task.includes('mode: execute\n'), 'the mode header is repeated in the file');
  assert.ok(task.indexOf(deadline) < task.indexOf('Reply contract'));
  assert.ok(task.endsWith('wrap it in backticks.\n'));
});
test('the deadline sentence carries the seconds it was given and no clock time', () => {
  assert.ok(assembled({deadline:1234}).task.includes(deadlineSentence(1234)));
  assert.ok(!assembled({deadline:1234}).task.includes(deadlineSentence(900)));
});
test('the arguments of a turn given a task file do not change with its deadline, and are far shorter than the inline prompt', () => {
  assert.deepEqual(assembled({deadline:60}).call, assembled({deadline:7200}).call);
  assert.ok(assembled({}).call.task.length < args({}).task.length - 1500);
});
test('every reply contract keeps its status line shape as the last paragraph of the arguments and its whole text in the file', () => {
  const cases = [{mode:'review-doc', taskSource:undefined}, {kind:'recovery-debug', mode:'debug', taskSource:undefined}, {kind:'recovery-reexecute'}, {...decisionInput}, {kind:'decision-rerun', mode:'review-dev', taskSource:undefined}];
  for (const overrides of cases) {
    const {call, task} = assembled(overrides);
    const inline = args(overrides).task;
    const contract = inline.slice(inline.indexOf('Reply contract'));
    assert.equal(call.task.split('\n\n').at(-1), contract.split('\n').slice(0, 2).join('\n'), JSON.stringify(overrides));
    assert.ok(call.task.split('\n\n').at(-1).split('\n')[1].startsWith('status: <'));
    assert.ok(task.endsWith(`${contract}\n`), JSON.stringify(overrides));
  }
});
test('a task file turn is rejected without an absolute task path or a positive number of seconds, and a bare project tag in its text is still refused', () => {
  checkRejected(build(generator, {...base, taskFile:'01-task.md', deadline:900}), /taskFile: expected absolute path/);
  for (const deadline of [undefined, null, 0, -5, '900', Number.NaN, Infinity]) {
    checkRejected(build(generator, {...base, taskFile, deadline}), /deadline: expected a positive number of seconds/);
  }
  checkRefused(build(generator, {...base, ...viaFile, ...naked}), /task:1: bare project tag/);
  checkRefused(build(generator, {...base, ...viaFile, part:'Read.\npj:?'}), /part:2: bare project tag/);
});
test('Claude Code keeps the previous-attempt sentence in its arguments, Pi in its handoff, and neither in the task file', () => {
  const record = path.join(ws, '02-review-dev-last-reply.md');
  const sentence = fragmentText.lastReply.replace('<last reply path>', () => record);
  const rerun = {kind:'decision-rerun', mode:'review-dev', taskSource:undefined, lastReply:record};
  const onPi = assembled(rerun);
  assert.equal(onPi.call.handoff, sentence);
  assert.equal(onPi.call.contextMode, 'handoff');
  assert.ok(!onPi.call.task.includes(record) && !onPi.task.includes(record));
  const onCc = assembled({...rerun, harness:'cc', description:'d', model:'sonnet'});
  assert.deepEqual(Object.keys(onCc.call).sort(), ['description','model','prompt','run_in_background','subagent_type']);
  const paragraphs = onCc.call.prompt.split('\n\n');
  assert.equal(paragraphs.indexOf(sentence), paragraphs.length - 2);
  assert.ok(!onCc.task.includes(record));
});
test('Claude Code gets its pointer and shape in prompt and no handoff paragraph when it has no previous attempt', () => {
  const {call} = assembled({harness:'cc', description:'d', model:'sonnet'});
  const paragraphs = call.prompt.split('\n\n');
  assert.equal(paragraphs.at(-2), pointerSentence());
  assert.equal(paragraphs.at(-1), STATUS_SHAPE);
});
test('a start basis quoted as code may hold a project tag, inline or in a task file, and a bare one is still refused', () => {
  const quoted = 'the user\'s request to continue the earlier run: `pj:ai-workflow  carry on`';
  const sentence = fragmentText.autoStepsTask.replaceAll('<document path>', () => documentPath).replaceAll('<start basis>', () => quoted);
  for (const overrides of [{}, viaFile]) {
    const built = {...base, ...overrides, sources:stepsTable, approval:'continue-request', startBasis:quoted};
    const done = build(generator, built);
    assert.equal(done.status, 0, done.stderr);
  }
  assert.ok(assembled({sources:stepsTable, approval:'continue-request', startBasis:quoted}).task.includes(sentence));
  checkRefused(build(generator, {...base, sources:stepsTable, approval:'continue-request', startBasis:'the user\'s request: pj:ai-workflow carry on'}), /sources:1: bare project tag/);
  checkRefused(build(generator, {...base, sources:stepsTable, approval:'continue-request', startBasis:'a request: `pj:ai-workflow` and then pj:other'}), /sources:1: bare project tag/);
});

NODE
