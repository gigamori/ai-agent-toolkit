#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && (pwd -W 2>/dev/null || pwd))
MSYS_NO_PATHCONV=1 node - "$scripts" "$@" <<'NODE'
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
const base = {harness:'pi', kind:'planned', mode:'execute', taskSource:'user', approval:'user-plan', sources:plainTable, role:null, task:'検査資料を読み、結果を報告する。', part:null,
  inputs:[path.join(other, 'rules.md')], project, deliverable:path.join(ws,'01-execute.md'),
  agent:'general-purpose', expectedResolution:binding, timeout:1800};
let count = 0;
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
function checkDefect(r, diagnostic) {
  assert.equal(r.status, 70, `expected defect exit; got ${r.status}; emitted ${r.stdout.slice(0, 80)}; stderr ${r.stderr.slice(0, 300)}`);
  assert.equal(r.stdout, '');
  assert.match(r.stderr, /^assemble_turn: internal error: [^\n]+\n$/);
  assert.match(r.stderr, diagnostic);
}
function scratchCopy() {
  const dir = path.join(scratch, `copy${++count}`);
  fs.cpSync(scripts, path.join(dir, 'scripts'), {recursive:true});
  fs.cpSync(path.join(scripts, '..', 'modes'), path.join(dir, 'modes'), {recursive:true});
  return dir;
}
const naked = {task:'pj:foreign\nInspect the source.', inputs:[]};
if (process.argv[3] === '--negative-control') {
  const mutantDir = path.join(scratch, 'skills', 'scripts');
  fs.mkdirSync(mutantDir, {recursive:true});
  fs.cpSync(path.join(scripts,'..','modes'), path.join(mutantDir,'..','modes'), {recursive:true});
  fs.copyFileSync(path.join(scripts,'prompt_fragments.json'), path.join(mutantDir,'prompt_fragments.json'));
  fs.copyFileSync(path.join(scripts,'gate_util.js'), path.join(mutantDir,'gate_util.js'));
  const source = fs.readFileSync(generator, 'utf8');
  const bareRegexLine = /^  const bare = .*;\r?$/gm;
  assert.equal([...source.matchAll(bareRegexLine)].length, 1);
  const mutant = path.join(mutantDir, 'assemble_turn.js');
  fs.writeFileSync(mutant, source.replace(bareRegexLine,'  const bare = null;'));
  test('bare-tag refusal assertion fails when only the bare-tag predicate is disabled', () => {
    const r = generate(naked, mutant);
    assert.equal(r.status, 0, r.stderr);
    assert.match(JSON.parse(r.stdout).task, /^Task: pj:foreign$/m);
    assert.throws(() => checkRefused(r, /task:1: bare project tag/), /expected preflight refusal/);
    checkRefused(generate({task:'Project rules: foreign belongs here.'}, mutant), /project rules block/);
  });
} else {
  test('refuses original bare-tag shape and emits no launch arguments', () => checkRefused(generate(naked), /task:1: bare project tag/));
  test('reports physical line after 500 characters and for CRLF text', () => checkRefused(generate({task:'x'.repeat(600)+'\r\n;; pj:none'}), /task:2: bare project tag/));
  test('refuses discovery in a split share', () => checkRefused(generate({part:'Read.\npj:?'}), /part:2: bare project tag/));
  test('refuses a second project rules block', () => checkRefused(generate({task:'Inspect.\nProject rules: this task belongs to a different project.'}), /task:2: project rules block/));
  test('closed inline and fenced code preserve quoted text verbatim', () => {
    const task = 'Compare `pj:foreign`.\n~~~text\npj:none\nProject rules: example\n~~~~\nThen finish.';
    assert.ok(args({task}).task.includes(`Task: ${task}`));
  });
  test('unclosed and mismatched backticks do not hide bare tags', () => {
    checkRefused(generate({task:'``quoted pj:foreign` only partly'}), /task:1: bare project tag/);
    checkRefused(generate({task:'```\npj:foreign'}), /task:2: bare project tag/);
  });
  test('closed multiline code spans preserve quoted tags', () => {
    const task = 'Example ``one ` character\npj:foreign`` unchanged.';
    assert.ok(args({task}).task.includes(`Task: ${task}`));
  });
  test('explicit none emits no project block, even with an external rules input', () => {
    const o = args({project:null});
    assert.doesNotMatch(o.task, /^Project rules:/m);
    assert.ok(o.task.includes(base.inputs[0]));
  });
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
  test('project without rules omits the read and follow-rules directives', () => {
    const o = args({project:{...project, rules:null}});
    assert.ok(o.task.includes(`Before you start, read ${project.index} (what the project covers).`));
    assert.doesNotMatch(o.task,/^Follow those rules/m);
  });
  test('an explicit foreign name cannot resolve against this workspace and is not none', () => {
    const r = resolve('foreign');
    assert.equal(r.status,1);
    assert.equal(r.stdout,'');
    assert.match(r.stderr,/no-project foreign/);
    checkRejected(generate({project:'foreign'}),/project: expected resolved object or null/);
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
  test('only a decision-rerun takes lastReply, and only as an absolute path', () => {
    checkRejected(generate({lastReply:path.join(ws,'x-last-reply.md')}), /lastReply: only a decision-rerun/);
    checkRejected(generate({kind:'recovery-reexecute', lastReply:path.join(ws,'x-last-reply.md')}), /lastReply: only a decision-rerun/);
    checkRejected(generate({kind:'decision-rerun', mode:'review-dev', taskSource:undefined, lastReply:'x-last-reply.md'}), /lastReply: expected absolute path/);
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
  test('auto modes inherit reply shape and only ordinary execute gets the equivalent-reading rule', () => {
    for (const mode of ['execute','auto-execute','auto-plan','auto-survey','debug','review-dev']) {
      const prompt = args({mode}).task;
      assert.equal(prompt.includes('Use `failed` only'),mode.endsWith('execute'));
      assert.equal(prompt.includes('your mode\'s own change-report'),mode.endsWith('execute'));
      assert.equal(prompt.includes('equivalent results and effects'),mode === 'execute');
      assert.equal(prompt.includes('When your mode\'s rules have you ask, or escalate to the human, do it through this reply'),mode !== 'review-dev');
      assert.ok(prompt.includes('For `blocked`, put `Reason:'));
    }
  });
  test('approval follows Task provenance; missing or unknown source emits no launch arguments', () => {
    assert.match(args({mode:'auto-plan',taskSource:'model'}).task,/a model wrote your Task line/);
    assert.match(args({mode:'auto-plan'}).task,/the user approved the work named on your Task line/);
    checkRejected(generate({taskSource:undefined}),/taskSource/);
    checkRejected(generate({taskSource:'inferred'}),/taskSource/);
    checkRejected(generate({mode:'auto-debug'}),/mode: invalid/);
  });
  const fragmentText = JSON.parse(fs.readFileSync(path.join(scripts, 'prompt_fragments.json'), 'utf8'));
  const autoSteps = fragmentText.autoStepsTask.replaceAll('<document path>', () => documentPath);
  const approvalParagraphs = (prompt) => prompt.split('\n\n').filter((paragraph) => paragraph.startsWith('Approval in this run:'));
  test('steps a model wrote for a run started with --auto get the auto-steps approval naming their document', () => {
    for (const mode of ['execute', 'auto-plan', 'survey']) {
      assert.deepEqual(approvalParagraphs(args({mode, sources:stepsTable, approval:'auto-invocation'}).task), [autoSteps]);
      assert.deepEqual(approvalParagraphs(args({mode, sources:bareStepsTable, approval:'auto-invocation'}).task), [autoSteps]);
    }
    assert.ok(autoSteps.includes(documentPath), 'the document path is not substituted verbatim');
  });
  test('the user-approved sentence stays for a plan the user approved and for the document\'s own steps under --auto', () => {
    assert.deepEqual(approvalParagraphs(args({sources:stepsTable, approval:'user-plan'}).task), [fragmentText.approvedTask]);
    assert.deepEqual(approvalParagraphs(args({sources:commonTable, approval:'auto-invocation'}).task), [fragmentText.approvedTask]);
    assert.deepEqual(approvalParagraphs(args({sources:plainTable, approval:'auto-invocation'}).task), [fragmentText.approvedTask]);
  });
  test('a Task line a model wrote keeps the model sentence whatever the approval and the table', () => {
    assert.deepEqual(approvalParagraphs(args({taskSource:'model', sources:stepsTable, approval:'auto-invocation'}).task), [fragmentText.modelTask]);
  });
  test('modes that never ask carry no approval sentence and need no approval kind', () => {
    for (const overrides of [{mode:'debug', kind:'recovery-debug'}, {mode:'review-doc'}, {kind:'decision-turn', mode:'review-dev', remaining:path.join(ws,'02a-remaining.md')}]) {
      const input = {...overrides, taskSource:undefined, approval:undefined, sources:stepsTable};
      assert.deepEqual(approvalParagraphs(args(input).task), []);
    }
  });
  test('an asking mode needs a known approval kind', () => {
    checkRejected(generate({approval:undefined}), /approval: expected user-plan or auto-invocation/);
    checkRejected(generate({approval:'derived'}), /approval: expected user-plan or auto-invocation/);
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
        assert.ok(['Approval in this run:', 'Your Task line is the work of an earlier turn', 'Context to read:'].some((head) => paragraphs[at + 1].startsWith(head)));
      }
    }
  });
  test('a table without a common block adds no common paragraph', () => {
    assert.ok(!args({}).task.includes('Common to every step:'));
    assert.ok(!args({sources:bareStepsTable}).task.includes('Common to every step:'));
  });
  test('the common block is held to the task\'s project-tag rules', () => {
    const tagged = table('r4-task-sources.json', {plan:'r4', source:tableSource, items:rows, common:'Keep it small.\npj:foreign'});
    checkRefused(generate({sources:tagged}), /common:2: bare project tag/);
    const quoted = table('r5-task-sources.json', {plan:'r5', source:tableSource, items:rows, common:'Quote `pj:foreign` as written.'});
    assert.ok(args({sources:quoted}).task.includes('Common to every step:\nQuote `pj:foreign` as written.'));
  });
  test('the source table is input: a missing, unreadable or malformed table emits no launch arguments', () => {
    checkRejected(generate({sources:undefined}), /sources: expected absolute path/);
    checkRejected(generate({sources:'r0-task-sources.json'}), /sources: expected absolute path/);
    checkRejected(generate({sources:path.join(runDir, 'absent-task-sources.json')}), /sources: cannot read the source table: ENOENT/);
    checkRejected(generate({sources:table('bad-task-sources.json', '{not json')}), /sources: cannot read the source table: not valid JSON/);
    checkRejected(generate({sources:table('array-task-sources.json', [])}), /sources: the source table is not an object with a source/);
    checkRejected(generate({sources:table('nosource-task-sources.json', {plan:'r6', items:rows})}), /sources: the source table is not an object with a source/);
    checkRejected(generate({sources:table('blank-task-sources.json', {plan:'r7', source:tableSource, items:rows, common:' '})}), /sources: common must be non-empty text/);
    checkRejected(generate({sources:table('number-task-sources.json', {plan:'r8', source:tableSource, items:rows, common:3})}), /sources: common must be non-empty text/);
    checkRejected(generate({sources:table('from-task-sources.json', {plan:'r9', source:{...stepsSource, from:{...stepsSource.from, file:'design.md'}}, items:rows})}), /sources: source\.from\.file must be an absolute path/);
  });
  test('control: an assembler that ignores the approval kind gives auto steps the user-approved sentence', () => {
    const copy = scratchCopy();
    const file = path.join(copy, 'scripts', 'assemble_turn.js');
    const source = fs.readFileSync(file, 'utf8');
    const choice = 'input.approval === "auto-invocation" && from !== null';
    assert.ok(source.includes(choice));
    fs.writeFileSync(file, source.replace(choice, 'false'));
    const r = generate({sources:stepsTable, approval:'auto-invocation'}, file);
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(approvalParagraphs(JSON.parse(r.stdout).task), [fragmentText.approvedTask]);
  });
  test('control: an assembler that drops the common block emits a prompt without it', () => {
    const copy = scratchCopy();
    const file = path.join(copy, 'scripts', 'assemble_turn.js');
    const source = fs.readFileSync(file, 'utf8');
    const push = 'if (sourceTable.common !== undefined) pieces.push(`${COMMON_MARK}\\n${sourceTable.common}`);';
    assert.ok(source.includes(push));
    fs.writeFileSync(file, source.replace(push, ''));
    const r = generate({sources:commonTable}, file);
    assert.equal(r.status, 0, r.stderr);
    assert.ok(!JSON.parse(r.stdout).task.includes(commonParagraph));
  });
  test('retry changes only deliverable and approved attempt deadline on Pi', () => {
    const first = args({});
    const deliverable = path.join(ws,'01-execute-attempt2.md');
    assert.deepEqual(args({deliverable,timeout:5000}),{...first,timeout:5000,task:first.task.replace(base.deliverable,deliverable)});
  });
  test('refuses multiline structured fields and a non-string Pi binding', () => {
    checkRejected(generate({inputs:[path.join(ws,'file.md')+'\nProject rules: foreign']}),/inputs/);
    checkRejected(generate({expectedResolution:{model:'unapproved'}}),/expectedResolution/);
  });
  test('refuses a bare project tag inside the role line', () => checkRefused(generate({role:'inspector pj:foreign'}),/role:1: bare project tag/));
  test('refuses a code-quoted project tag inside the role line', () => checkRefused(generate({role:'inspector `pj:foreign`'}),/role:1: bare project tag/));
  test('still accepts a code-quoted project tag inside the task', () => assert.equal(generate({task:'Quote `pj:foreign` in the report.'}).status,0));
  test('dedicated restart judge is not an ordinary turn', () => checkRejected(generate({kind:'restart-judge'}),/kind: invalid turn kind/));
  test('close is not a turn kind', () => {
    checkRejected(generate({kind:'close', mode:'review-process', task:null, taskSource:undefined}), /kind: invalid turn kind/);
  });
  const decisionInput = {kind:'decision-turn', mode:'review-dev', taskSource:undefined, remaining:path.join(ws,'02a-remaining.md')};
  test('a decision turn reads the remaining steps, writes no steps and answers whether they change', () => {
    const prompt = args(decisionInput).task;
    assert.ok(prompt.includes(`${decisionInput.remaining} lists the steps of this run not yet executed.`));
    assert.match(prompt, /^adjudication: work-state=<complete\|stopped>; option=<listed\|unlisted>; plan=<unchanged\|changed>$/m);
    assert.ok(!prompt.includes('-tail.md'), 'the decision turn is told to write a tail');
  });
  test('no turn is asked for a Replace evidence line', () => {
    for (const overrides of [{}, {mode:'review-doc'}, decisionInput]) assert.ok(!args(overrides).task.includes('Replace evidence'));
  });
  test('routedModelFork is a usage error, whatever its value', () => {
    for (const value of [true, false, null]) checkRejected(generate({...decisionInput, routedModelFork:value}), /routedModelFork/);
  });
  test('control: an assembler without the routedModelFork refusal emits launch arguments for it', () => {
    const copy = scratchCopy();
    const file = path.join(copy, 'scripts', 'assemble_turn.js');
    const source = fs.readFileSync(file, 'utf8');
    const refusal = /^  if \(Object\.hasOwn\(input, "routedModelFork"\)\) fail\(.*\);\r?$/m;
    assert.match(source, refusal);
    fs.writeFileSync(file, source.replace(refusal, ''));
    assert.equal(generate({...decisionInput, routedModelFork:true}, file).status, 0);
  });
  const reviewDev = {kind:'decision-turn', mode:'review-dev'};
  const shapeCases = [
    ['a missing task', {task:undefined}, /task: expected non-empty string/],
    ['an empty task', {task:''}, /task: expected non-empty string/],
    ['a non-string part', {part:3}, /part: expected non-empty string/],
    ['a blank part', {part:' '}, /part: expected non-empty string/],
    ['a multiline role', {role:'a\nb'}, /role: expected single line/],
    ['a blank role', {role:' '}, /role: expected single line/],
    ['a non-string role', {role:5}, /role: expected single line/],
    ['a decision turn outside review-dev', {kind:'decision-turn', remaining:path.join(ws,'r.md')}, /decision-turn requires review-dev/],
    ['a decision turn without remaining', reviewDev, /remaining: expected absolute path/],
    ['a relative remaining path', {...reviewDev, remaining:'r.md'}, /remaining: expected absolute path/],
    ['inputs that are not an array', {inputs:'x'}, /inputs: expected absolute paths/],
    ['a relative input path', {inputs:['rules.md']}, /inputs: expected absolute paths/],
    ['a relative deliverable', {deliverable:'out.md'}, /deliverable: expected absolute path/],
    ['an omitted project', {project:undefined}, /project: expected resolved object or null/],
    ['an array project', {project:[]}, /project: expected resolved object or null/],
    ['the project name none', {project:{...project, name:'none'}}, /project\.name: invalid/],
    ['a project name with a space', {project:{...project, name:'a b'}}, /project\.name: invalid/],
    ['an empty project name', {project:{...project, name:''}}, /project\.name: expected non-empty string/],
    ['a relative project directory', {project:{...project, dir:'d'}}, /project\.dir: expected absolute path/],
    ['a relative project index', {project:{...project, index:'i.md'}}, /project\.index: expected absolute path/],
    ['a relative project rules path', {project:{...project, rules:'r.md'}}, /project\.rules: expected absolute path/],
    ['an unknown harness', {harness:'codex'}, /harness: expected pi or cc/],
    ['a missing harness', {harness:undefined}, /harness: expected pi or cc/],
    ['a missing Pi agent', {agent:undefined}, /agent: expected non-empty string/],
    ['a missing Pi binding', {expectedResolution:undefined}, /expectedResolution: expected non-empty string/],
    ['a zero timeout', {timeout:0}, /timeout: expected integer/],
    ['a fractional timeout', {timeout:1.5}, /timeout: expected integer/],
    ['a string timeout', {timeout:'60'}, /timeout: expected integer/],
    ['a timeout above the Pi limit', {timeout:2147484}, /timeout: expected integer/],
    ['an unknown agent scope', {agentScope:'global'}, /agentScope: invalid/],
    ['a blank Claude Code agent', {harness:'cc', description:'d', model:'sonnet', agent:' '}, /agent: expected non-empty string/],
    ['a missing Claude Code description', {harness:'cc', model:'sonnet'}, /description: expected non-empty string/],
    ['an unknown Claude Code model', {harness:'cc', description:'d', model:'gpt'}, /model: invalid Claude Code binding/],
    ['a missing Claude Code model', {harness:'cc', description:'d'}, /model: invalid Claude Code binding/],
  ];
  for (const [name, overrides, diagnostic] of shapeCases) {
    test(`rejects ${name} as a usage error with no launch arguments`, () => checkRejected(generate(overrides), diagnostic));
  }
  test('rejects an input that is not an object', () => {
    for (const value of [[], [{}], null, 'x', 3, true]) checkRejected(build(generator, value), /input: expected object/);
  });
  const paragraphsOf = (prompt) => prompt.split('\n\n');
  const contextAt = (paragraphs) => paragraphs.findIndex((paragraph) => paragraph.startsWith('Context to read:'));
  test('a debug turn, planned or inserted, asks or escalates through its reply', () => {
    for (const overrides of [{mode:'debug', taskSource:undefined}, {mode:'debug', kind:'recovery-debug', taskSource:undefined}]) {
      assert.ok(paragraphsOf(args(overrides).task).includes(fragmentText.askRouting));
    }
  });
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
  test('an execute turn records its checks under a Verification heading; other modes are not asked to', () => {
    for (const mode of ['execute', 'auto-execute']) assert.ok(args({mode}).task.includes('record under a `## Verification`\nheading'));
    for (const mode of ['review-doc', 'plan']) assert.ok(!args({mode}).task.includes('## Verification'));
  });
  test('an unreadable mode file is a defect, not a refusal', () => {
    const copy = scratchCopy();
    fs.rmSync(path.join(copy, 'modes', 'execute.md'));
    checkDefect(generate({}, path.join(copy, 'scripts', 'assemble_turn.js')), /execute\.md/);
  });
  test('every turn reads the plan\'s document last: the source file, or the document its steps.md was written from', () => {
    const slashed = (p) => p.split(path.sep).join('/');
    assert.ok(args({}).task.includes(`\n\nContext to read: ${base.inputs[0]}, ${slashed(tableSource.file)}\n\n`), 'planned turn');
    assert.ok(args({inputs:[]}).task.includes(`\n\nContext to read: ${slashed(tableSource.file)}\n\n`), 'a turn with no input');
    assert.ok(args({sources:stepsTable}).task.includes(`\n\nContext to read: ${base.inputs[0]}, ${slashed(documentPath)}\n\n`), 'steps.md source');
    const debug = args({kind:'recovery-debug', mode:'debug', taskSource:undefined}).task;
    assert.ok(debug.includes(`\n\nContext to read: ${base.inputs[0]}, ${slashed(tableSource.file)}\n\n`), 'the earlier turn\'s file stays first');
  });
  test('a missing fragments file is a defect, not a crash of the module loader', () => {
    const copy = scratchCopy();
    fs.rmSync(path.join(copy, 'scripts', 'prompt_fragments.json'));
    checkDefect(generate({}, path.join(copy, 'scripts', 'assemble_turn.js')), /prompt_fragments\.json/);
  });
  test('an invalid fragments file is a defect, not a crash of the module loader', () => {
    const copy = scratchCopy();
    fs.writeFileSync(path.join(copy, 'scripts', 'prompt_fragments.json'), '{not json');
    checkDefect(generate({}, path.join(copy, 'scripts', 'assemble_turn.js')), /prompt_fragments\.json/);
  });
}
NODE
