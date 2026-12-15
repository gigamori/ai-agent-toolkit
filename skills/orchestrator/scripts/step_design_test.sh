#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && (pwd -W 2>/dev/null || pwd))
MSYS_NO_PATHCONV=1 node - "$scripts" "$@" <<'NODE'
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {test, after} = require('node:test');
const scripts = process.argv[2];
const helper = path.join(scripts, 'step_design.js');
const fragments = JSON.parse(fs.readFileSync(path.join(scripts, 'prompt_fragments.json'), 'utf8'));
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'mo-step-design-'));
after(() => fs.rmSync(scratch, {recursive:true, force:true}));
const slash = (file) => file.split(path.sep).join('/');
function write(file, text) {
  fs.mkdirSync(path.dirname(file), {recursive:true});
  fs.writeFileSync(file, text);
  return file;
}
let seq = 0;
function runDir(request = 'Run the plan as listed.\n') {
  const dir = path.join(scratch, 'ws', 'tmp', 'runs', `run${++seq}`);
  fs.mkdirSync(dir, {recursive:true});
  if (request !== null) write(path.join(dir, 'request.md'), request);
  return dir;
}
function run(args, {script = helper, env = {}} = {}) {
  const r = spawnSync(process.execPath, [script, ...args], {encoding:'utf8', env:{...process.env, ...env}});
  assert.ifError(r.error);
  return r;
}
function ok(r) {
  assert.equal(r.status, 0, `expected exit 0, got ${r.status}: ${r.stdout}${r.stderr}`);
  return r.stdout;
}
function refused(r, pattern) {
  assert.equal(r.status, 1, `expected exit 1, got ${r.status}: ${r.stdout}${r.stderr}`);
  assert.match(r.stderr, pattern);
}
function usage(r, pattern) {
  assert.equal(r.status, 64, `expected exit 64, got ${r.status}: ${r.stdout}${r.stderr}`);
  assert.match(r.stderr, pattern);
}
const docs = path.join(scratch, 'docs');
const three = write(path.join(docs, 'three.md'), '# Plan\n\n1. Survey the code.\n2. Write the patch.\n3. Run the tests.\n\n# Notes\nnone\n');
const one = write(path.join(docs, 'one.md'), '1. Fix the typo in README.\n');
const bare = write(path.join(docs, 'bare.md'), 'Fix the typo in README.\n');
const wrapped = write(path.join(docs, 'wrapped.md'), '1. Fix the typo\n   in README and in the guide.\n');
const prose = write(path.join(docs, 'prose.md'), 'Fix the typo.\nThen update the changelog.\n');
const bullets = write(path.join(docs, 'bullets.md'), '- Fix the typo.\n- Update the changelog.\n');
const hollow = write(path.join(docs, 'hollow.md'), '# A\n\n# B\ntext\n');
const task = write(path.join(docs, 'task.md'), '# t\n\n## Next Steps\n\n1. Step one.\n2. Step two.\n\n<!-- @log:begin -->\n<!-- @log:end -->\n');
const decision = write(path.join(docs, '02a-decision.md'), '# Decision\n\noption: 2\n');
const otherDecision = write(path.join(docs, '02b-decision.md'), '# Decision\n\noption: 3\n');
const spec = write(path.join(docs, 'dev.md'), '# dev\n\n## Recommended step sequence\n\n| id | mode |\n|---|---|\n| implement | execute |\n');
const note = write(path.join(docs, 'note.md'), 'The user said: keep the API.\n');
function ledgerIndex(dir, file) {
  const records = [{record:'contract', version:'mo-delegation-v2'}, {record:'plan', id:'r0', replaces:null, after_turn:null, approval_ref:'ap1', contingency_policy_ref:null},
    {record:'attempt', turn:'02', attempt:1, delegation_id:'d2', reported_status:'ok', effective_status:'ok', file}];
  write(path.join(dir, 'index.md'), `# Run index\n\n\`\`\`jsonl\n${records.map((r) => JSON.stringify(r)).join('\n')}\n\`\`\`\n`);
}
const earlierDir = path.join(scratch, 'ws', 'tmp', 'runs', 'earlier');
const delivered = write(path.join(earlierDir, '02-plan.md'), '1. Do the one thing.\n');
ledgerIndex(earlierDir, '02-plan.md');
const otherDir = path.join(scratch, 'ws', 'tmp', 'runs', 'other');
const undelivered = write(path.join(otherDir, 'notes.md'), '1. Do the one thing.\n');
ledgerIndex(otherDir, '02-plan.md');
const doc = (file, heading = 0) => ['--document', file, '--heading-line', String(heading)];

function fixedLead(key) {
  const part = fragments[key].split(/<[^<>\n]+>/).find((piece) => piece.trim().length >= 30);
  assert.ok(part !== undefined, `${key} holds no placeholder-free part of 30 characters`);
  return part.slice(0, 60);
}
const piArgs = ['--harness', 'pi', '--resolved-model', 'claude-opus-5-5', '--expected-resolution', 'ref-ultra'];
const ccArgs = ['--harness', 'cc', '--resolved-model', 'opus', '--model', 'opus'];
function launch(dir, extra) { return run(['launch', '--run', dir, ...extra]); }
function launched(dir, extra) { return JSON.parse(ok(launch(dir, extra))); }
test('need is not an operation', () => {
  usage(run(['need', '--run', runDir(), ...doc(three, 1)]), /unknown operation: need/);
});
test('a launch names exactly one situation', () => {
  const dir = runDir();
  usage(launch(dir, [...piArgs, ...doc(three, 1)]), /exactly one of --plan, --decision, --draft, --revision and --continue/);
  usage(launch(dir, [...piArgs, ...doc(one)]), /exactly one of --plan, --decision, --draft, --revision and --continue/);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--revision']), /exactly one of --plan, --decision, --draft, --revision and --continue/);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--decision', decision]), /exactly one of --plan, --decision, --draft, --revision and --continue/);
  usage(launch(dir, [...piArgs, ...doc(path.join(dir, 'request.md')), '--draft', '--revision', '--workflow-spec', spec]), /exactly one of --plan, --decision, --draft, --revision and --continue/);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--plan']), /given twice/);
  assert.deepEqual(fs.readdirSync(dir).sort(), ['request.md']);
});
test('a --plan launch takes any length of document and records the situation plan', () => {
  for (const file of [three, one, bare, wrapped, prose, bullets]) {
    const dir = runDir();
    launched(dir, [...piArgs, ...doc(file, file === three ? 1 : 0), '--plan']);
    assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'step-design-1.json'), 'utf8')).situation, 'plan', file);
  }
  const dir = runDir();
  launched(dir, [...piArgs, '--next-steps', task, '--plan']);
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'step-design-1.json'), 'utf8'));
  assert.equal(record.situation, 'plan');
  assert.equal(record.items, 2);
});
test('a document an earlier run delivered is launched like any other document', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...doc(delivered), '--plan']);
  const plainDir = runDir();
  const plain = launched(plainDir, [...piArgs, ...doc(undelivered), '--plan']);
  assert.equal(call.task.replaceAll(slash(delivered), 'DOC').replaceAll(slash(path.join(dir, 'request.md')), 'REQ'),
    plain.task.replaceAll(slash(undelivered), 'DOC').replaceAll(slash(path.join(plainDir, 'request.md')), 'REQ'));
  assert.ok(!call.task.includes('deliverable a model wrote in an earlier run'));
  assert.ok(!('earlier' in JSON.parse(fs.readFileSync(path.join(dir, 'step-design-1.json'), 'utf8'))));
  assert.deepEqual(Object.keys(fragments).filter((key) => key.startsWith('stepDesign')).sort(),
    ['stepDesignChange', 'stepDesignContinue', 'stepDesignCriteria', 'stepDesignDraft', 'stepDesignReply', 'stepDesignRetry', 'stepDesignStep', 'stepDesignSteps', 'stepDesignTask', 'stepDesignWorkflow']);
});
test('launch rejects a malformed document and refuses an empty section', () => {
  const dir = runDir();
  usage(launch(dir, [...piArgs, ...doc(one), '--next-steps', task, '--plan']), /exactly one of --document and --next-steps/);
  usage(launch(dir, [...piArgs, '--document', one, '--plan']), /--heading-line/);
  usage(launch(dir, [...piArgs, ...doc(one), '--draft', '--workflow-spec', spec]), /--draft takes the run's request\.md/);
  usage(launch(dir, [...piArgs, ...doc(one), '--document', one, '--plan']), /given twice/);
  usage(launch('relative/run', [...piArgs, ...doc(one), '--plan']), /--run must be an absolute path/);
  refused(launch(dir, [...piArgs, ...doc(hollow, 1), '--plan']), /holds no text/);
  refused(launch(path.join(scratch, 'absent'), [...piArgs, ...doc(one), '--plan']), /no run directory/);
  assert.deepEqual(fs.readdirSync(dir).sort(), ['request.md']);
});
test('a Pi launch inherits the conversation, nests nothing, and holds the fixed prompt', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...doc(three, 1), '--plan']);
  assert.deepEqual(Object.keys(call).sort(), ['agent', 'agentScope', 'contextMode', 'expectedResolution', 'nested', 'task', 'timeout']);
  assert.equal(call.agent, 'orchestrator-step-design');
  assert.equal(call.agentScope, 'user');
  assert.equal(call.contextMode, 'inherit');
  assert.equal(call.nested, false);
  assert.equal(call.expectedResolution, 'ref-ultra');
  assert.equal(call.timeout, 1200);
  const paragraphs = call.task.split('\n\n');
  const mode = (name) => fs.readFileSync(path.join(scripts, '..', 'modes', `${name}.md`), 'utf8').replace(/\r\n/g, '\n').replace(/\n$/, '');
  assert.ok(call.task.startsWith(`${mode('_meta')}\n\nmode: plan\n\n${mode('plan')}\n\n${mode('_common')}\n\n${fragments.stepDesignTask}\n\n`));
  for (const key of ['stepDesignTask', 'stepDesignStep', 'stepDesignSteps']) assert.ok(paragraphs.includes(fragments[key]), key);
  assert.ok(paragraphs.includes(fragments.stepDesignCriteria.replace('<request path>', slash(path.join(dir, 'request.md')))));
  assert.ok(call.task.endsWith(`\n\n${fragments.stepDesignReply}`));
  assert.ok(call.task.includes(`- the document: ${slash(three)} (the section under the heading on line 1)`));
  const order = ['Task: decide', 'Inputs, read by path:', 'Draw a boundary', 'Write the steps', 'End your reply'].map((text) => call.task.indexOf(text));
  assert.deepEqual([...order].sort((a, b) => a - b), order);
  for (const key of ['stepDesignChange', 'stepDesignContinue', 'stepDesignDraft', 'stepDesignWorkflow']) assert.ok(!call.task.includes(fixedLead(key)), key);
  assert.ok(!call.task.includes('Your previous reply was not taken'));
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'step-design-1.json'), 'utf8'));
  assert.deepEqual(record.call, call);
  assert.equal(record.resolved_model, 'claude-opus-5-5');
  assert.equal(record.deadline, 1200);
  assert.equal(record.items, 3);
  assert.ok(!('earlier' in record));
  assert.equal(record.situation, 'plan');
});
test('a Claude Code launch is a background Agent call with the same prompt', () => {
  const dir = runDir();
  const pi = launched(dir, [...piArgs, ...doc(three, 1), '--plan']);
  const other = runDir();
  const cc = launched(other, [...ccArgs, ...doc(three, 1), '--plan']);
  assert.deepEqual(Object.keys(cc).sort(), ['description', 'model', 'prompt', 'run_in_background', 'subagent_type']);
  assert.equal(cc.subagent_type, 'orchestrator-step-design');
  assert.equal(cc.model, 'opus');
  assert.equal(cc.run_in_background, true);
  assert.equal(cc.description, `step design 1 ${path.basename(other)}`);
  assert.equal(cc.prompt, pi.task.replaceAll(slash(path.join(dir, 'request.md')), slash(path.join(other, 'request.md'))));
});
test('the situation and the extra inputs change only their own paragraphs', () => {
  const change = launched(runDir(), [...piArgs, ...doc(three, 1), '--decision', decision]).task;
  assert.ok(change.includes(fragments.stepDesignChange.replace('<decision path>', slash(decision))));
  assert.ok(change.includes(`- the answer: ${slash(decision)}`));
  const draftDir = runDir('Implement the parser.\n');
  const draft = launched(draftDir, [...piArgs, ...doc(path.join(draftDir, 'request.md')), '--draft', '--workflow-spec', spec]).task;
  assert.ok(draft.includes(fragments.stepDesignDraft));
  assert.ok(draft.includes(fragments.stepDesignWorkflow.replace('<workflow spec path>', slash(spec))));
  assert.ok(draft.includes(`- the workflow spec: ${slash(spec)}`));
  const revisionDir = runDir();
  const revision = launched(revisionDir, [...piArgs, ...doc(three, 1), '--revision']).task;
  const planDir = runDir();
  assert.equal(revision.replaceAll(slash(path.join(revisionDir, 'request.md')), 'REQ'),
    launched(planDir, [...piArgs, ...doc(three, 1), '--plan']).task.replaceAll(slash(path.join(planDir, 'request.md')), 'REQ'));
  assert.equal(JSON.parse(fs.readFileSync(path.join(revisionDir, 'step-design-1.json'), 'utf8')).situation, 'revision');
  const context = launched(runDir(), [...piArgs, ...doc(three, 1), '--plan', '--context', note, '--context', decision]).task;
  assert.ok(context.includes(`- also: ${slash(note)}\n- also: ${slash(decision)}\n`));
  const tasked = launched(runDir(), [...piArgs, '--next-steps', task, '--plan']).task;
  assert.ok(tasked.includes(`- the document: ${slash(task)} (the Next Steps section of the task file)`));
});
const remainingFile = write(path.join(docs, 'remaining.md'), '# Remaining work of the earlier run\n\n## Open\n- turn 02 (item 2): incomplete\n');
const otherRemaining = write(path.join(docs, 'remaining-2.md'), '# Remaining work of the earlier run\n\n## Open\n- turn 03 (item 3): not-started\n');
test('a continuing launch adds the remaining-work input and its paragraph, and records the situation continue', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...doc(three, 1), '--continue', remainingFile]).task;
  assert.ok(call.includes(fragments.stepDesignContinue.replace('<remaining path>', slash(remainingFile))));
  assert.ok(call.includes(`- the remaining work of the run this plan continues: ${slash(remainingFile)}`));
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'step-design-1.json'), 'utf8'));
  assert.equal(record.situation, 'continue');
  assert.equal(slash(record.remaining), slash(remainingFile));
  const plain = launched(runDir(), [...piArgs, ...doc(three, 1), '--plan']).task;
  assert.equal(plain.includes('the remaining work of the run this plan continues'), false);
  assert.equal(plain.includes(fixedLead('stepDesignContinue')), false);
});
test('a continuing launch tells the child to name the answer behind work the document does not ask for', () => {
  const call = launched(runDir(), [...piArgs, ...doc(three, 1), '--continue', remainingFile]).task;
  assert.ok(call.includes('(basis: <token>)'));
  assert.ok(call.includes('## Answers'));
  assert.ok(call.includes('waits for the user'));
});
test('a continuing launch names a readable file and no other situation', () => {
  const dir = runDir();
  refused(launch(dir, [...piArgs, ...doc(three, 1), '--continue', path.join(docs, 'absent.md')]), /--continue names no readable file/);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--continue', remainingFile]), /exactly one of/);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--decision', decision, '--continue', remainingFile]), /exactly one of/);
  assert.deepEqual(fs.readdirSync(dir).sort(), ['request.md']);
});
test('the launch again repeats the remaining-work file, and a continuing plan needs the steps block', () => {
  const dir = prepared(doc(three, 1), ['--continue', remainingFile]);
  refused(reply(dir, piRecord({text:'no block'})), /not taken, launch again: /);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--continue', otherRemaining, '--retry', 'no block']), /its remaining-work file differs/);
  launched(dir, [...piArgs, ...doc(three, 1), '--continue', remainingFile, '--retry', 'no block']);
  refused(reply(prepared(doc(three, 1), ['--continue', remainingFile]), piRecord({text:listReply})), /a continuing plan needs the steps block/);
});
test('launch rejects a malformed command line and refuses a run without the user\'s words', () => {
  const dir = runDir();
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'early']), /--retry goes with the second launch only/);
  usage(launch(dir, ['--harness', 'pi', '--resolved-model', 'm', '--expected-resolution', 'r', '--model', 'opus', ...doc(one), '--plan']), /a Pi launch takes/);
  usage(launch(dir, ['--harness', 'cc', '--resolved-model', 'm', '--model', 'gpt', ...doc(one), '--plan']), /a Claude Code launch takes/);
  usage(launch(dir, ['--harness', 'codex', '--resolved-model', 'm', ...doc(one), '--plan']), /--harness must be pi or cc/);
  usage(launch(dir, ['--harness', 'pi', '--expected-resolution', 'r', ...doc(one), '--plan']), /--resolved-model/);
  usage(launch(dir, [...piArgs, ...doc(path.join(dir, 'request.md')), '--draft']), /--draft needs --workflow-spec/);
  usage(launch(dir, [...piArgs, ...doc(one), '--plan', '--context', 'note.md']), /--context must be an absolute path/);
  refused(launch(dir, [...piArgs, ...doc(one), '--plan', '--context', path.join(docs, 'absent.md')]), /--context names no readable file/);
  refused(launch(runDir(null), [...piArgs, ...doc(one), '--plan']), /request\.md is missing/);
  assert.deepEqual(fs.readdirSync(dir).sort(), ['request.md']);
});

let sessionSeq = 0;
function piRecord({tools = ['read', 'grep', 'find'], text, stop = 'stop', system = true, toolsAdded = true, later = null}) {
  const entries = [{type:'session', id:'s0', parentId:null}];
  let parent = 's0';
  const add = (entry) => { entries.push({...entry, id:`e${entries.length}`, parentId:parent}); parent = `e${entries.length - 1}`; };
  if (system) add({type:'message', message:{role:'system', content:'tools', ...(toolsAdded ? {toolsAdded:tools.map((name) => ({name, description:'d', parameters:{}}))} : {})}});
  add({type:'message', message:{role:'user', content:'Task: decide the steps'}});
  if (later !== null) add({type:'message', message:{role:'system', content:'more', toolsAdded:later.map((name) => ({name}))}});
  if (text !== null) add({type:'message', message:{role:'assistant', content:[{type:'thinking', thinking:'x'}, {type:'text', text}], stopReason:stop}});
  return write(path.join(scratch, 'pi', `child${++sessionSeq}.jsonl`), entries.map((e) => JSON.stringify(e)).join('\n') + '\n');
}
const stepsBody = 'Common to every step:\nKeep the public API.\n\n1. Survey the code and write the patch.\n2. Run the tests. (split: deliverable)\n   split-reason: new: test report; previous: patch';
const stepsReply = `[Mode: plan]\nHere are the steps.\n\n-----BEGIN STEPS-----\n${stepsBody}\n-----END STEPS-----\n`;
const reasonsBody = '2. (split: deliverable)\n   split-reason: new: patch; previous: survey notes\n3. (split: deliverable)\n   split-reason: new: test report; previous: patch';
const listReply = `-----BEGIN DOCUMENT LIST-----\n${reasonsBody}\n-----END DOCUMENT LIST-----`;
function prepared(document = doc(three, 1), extra = ['--plan']) {
  const dir = runDir();
  launched(dir, [...piArgs, ...document, ...extra]);
  return dir;
}
const reply = (dir, record, options) => run(['reply', '--run', dir, '--pi-session', record], options);
const files = (dir) => fs.readdirSync(dir).sort();
test('a steps block from a read-only child becomes steps.md, with the reply kept verbatim', () => {
  const dir = prepared();
  const record = piRecord({text:stepsReply});
  const out = ok(reply(dir, record));
  assert.equal(out, `OK step-design attempt=1 result=steps file=${slash(path.join(dir, 'steps.md'))}\n`);
  assert.ok(fs.readFileSync(path.join(dir, 'step-design-1-reply.md'), 'utf8').startsWith(`source: ${slash(record)}\n`), 'the reply file names the record it was read from');
  assert.equal(fs.readFileSync(path.join(dir, 'steps.md'), 'utf8'), `${stepsBody}\n`);
  assert.ok(fs.readFileSync(path.join(dir, 'step-design-1-reply.md'), 'utf8').endsWith(`--- reply (verbatim, to the end of this file) ---\n${stepsReply}`));
});
test('a document-list block becomes split-reasons.md for a list of more lines', () => {
  const dir = prepared();
  assert.match(ok(reply(dir, piRecord({text:listReply}))), /^OK step-design attempt=1 result=document file=.*split-reasons\.md\n$/);
  assert.equal(fs.readFileSync(path.join(dir, 'split-reasons.md'), 'utf8'), `${reasonsBody}\n`);
  assert.ok(!fs.existsSync(path.join(dir, 'steps.md')));
  const empty = prepared();
  ok(reply(empty, piRecord({text:'-----BEGIN DOCUMENT LIST-----\n-----END DOCUMENT LIST-----'})));
  assert.equal(fs.readFileSync(path.join(empty, 'split-reasons.md'), 'utf8'), '');
});
test('the document list of a one-line document writes no file, and a reason there is refused', () => {
  const dir = prepared(doc(one));
  assert.match(ok(reply(dir, piRecord({text:'-----BEGIN DOCUMENT LIST-----\n-----END DOCUMENT LIST-----'}))), /result=document file=-\n/);
  assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  refused(reply(prepared(doc(one)), piRecord({text:listReply})), /not taken, launch again: a list of one numbered line has no boundary/);
});
const badReplies = [
  ['no block', 'The steps are fine as they are.', /no steps block and no document-list block/],
  ['two blocks', `${listReply}\n${stepsReply}`, /holds 4 block marker lines/],
  ['an unclosed block', '-----BEGIN STEPS-----\n1. One.', /holds 1 block marker lines/],
  ['an end before the begin', '-----END STEPS-----\n1. One.\n-----BEGIN STEPS-----', /do not open and close one block/],
  ['mismatched markers', '-----BEGIN STEPS-----\n1. One.\n-----END DOCUMENT LIST-----', /do not open and close one block/],
  ['an empty steps block', '-----BEGIN STEPS-----\n\n-----END STEPS-----', /the steps block is empty/],
];
for (const [name, text, reason] of badReplies) {
  test(`a reply with ${name} is not taken and the first launch may be repeated`, () => {
    const dir = prepared();
    const r = reply(dir, piRecord({text}));
    refused(r, /not taken, launch again: /);
    assert.match(r.stderr, reason);
    assert.equal(r.stdout, '');
    assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  });
}
test('a cut or missing reply is not taken', () => {
  refused(reply(prepared(), piRecord({text:stepsReply, stop:'length'})), /not taken, launch again: the reply is cut off/);
  const dir = prepared();
  const r = reply(dir, piRecord({text:null}));
  refused(r, /not taken, launch again: the reply is missing/);
  assert.equal(r.stdout, '');
  assert.match(fs.readFileSync(path.join(dir, 'step-design-1-reply.md'), 'utf8'), /^reply: none$/m);
  assert.match(fs.readFileSync(path.join(dir, 'step-design-1-reply.md'), 'utf8'), /\(no reply\)$/);
});
test('one launch again is allowed, with the reason the first reply was not taken', () => {
  const dir = runDir();
  launched(dir, [...piArgs, ...doc(three, 1), '--plan']);
  refused(reply(dir, piRecord({text:'-----BEGIN STEPS-----\n\n-----END STEPS-----'})), /not taken, launch again: the steps block is empty/);
  usage(launch(dir, [...piArgs, ...doc(three, 1), '--plan']), /second launch needs --retry/);
  const second = launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'the steps block is empty']);
  assert.ok(second.task.includes(fragments.stepDesignRetry.replace('<reason>', 'the steps block is empty')));
  assert.ok(second.task.indexOf('Your previous reply was not taken') < second.task.indexOf('End your reply'));
  refused(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'again']), /not taken, stop needs-human: the step-design child of this run was launched 2 times already/);
  assert.ok(!fs.existsSync(path.join(dir, 'step-design-3.json')));
});
test('the child is not launched again before the reply of its first launch is read', () => {
  const dir = prepared();
  refused(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'no reply read']),
    /not taken, stop blocked: the reply of launch 1 was never read, so the tools its child held were never checked/);
  assert.deepEqual(files(dir), ['request.md', 'step-design-1.json']);
  refused(reply(dir, piRecord({text:'no block'})), /not taken, launch again: /);
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'no block']);
  assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json', 'step-design-2.json']);
});
test('the launch again repeats the first launch\'s document, situation, decision file, remaining-work file and workflow spec', () => {
  const dir = prepared();
  refused(reply(dir, piRecord({text:'no block'})), /not taken, launch again: /);
  const repeat = /the launch again must repeat launch 1's document, situation, decision file, remaining-work file and workflow spec: /;
  const changes = [
    [[...doc(one), '--plan'], 'document'],
    [['--next-steps', task, '--plan'], 'document'],
    [[...doc(three, 0), '--plan'], 'heading line'],
    [[...doc(three, 1), '--revision'], 'situation'],
    [[...doc(three, 1), '--plan', '--workflow-spec', spec], 'workflow spec'],
  ];
  for (const [extra, what] of changes) {
    const r = launch(dir, [...piArgs, ...extra, '--retry', 'no block']);
    usage(r, repeat);
    assert.match(r.stderr, new RegExp(`its ${what} differs`), what);
  }
  assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  const decided = prepared(doc(three, 1), ['--decision', decision]);
  refused(reply(decided, piRecord({text:'no block'})), /not taken, launch again: /);
  usage(launch(decided, [...piArgs, ...doc(three, 1), '--decision', otherDecision, '--retry', 'no block']), /its decision file differs/);
  launched(decided, [...piArgs, ...doc(three, 1), '--decision', decision, '--retry', 'no block']);
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--context', note, '--retry', 'no block']);
  assert.ok(fs.existsSync(path.join(dir, 'step-design-2.json')));
});
test('the reply of the one launch again is not taken either: stop needs-human', () => {
  const dir = prepared();
  refused(reply(dir, piRecord({text:'nothing'})), /launch again/);
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'no block']);
  const r = reply(dir, piRecord({text:'still nothing'}));
  refused(r, /not taken, stop needs-human: /);
  assert.equal(r.stdout, '');
  assert.ok(fs.existsSync(path.join(dir, 'step-design-2-reply.md')), 'the second launch reply was read');
});
test('a plan made again and a drafted follow-up need the steps block; an earlier deliverable may keep its list', () => {
  refused(reply(prepared(doc(three, 1), ['--decision', decision]), piRecord({text:listReply})), /a plan made again needs the steps block/);
  const draftDir = runDir('Implement it.\n');
  launched(draftDir, [...piArgs, ...doc(path.join(draftDir, 'request.md')), '--draft', '--workflow-spec', spec]);
  refused(reply(draftDir, piRecord({text:'-----BEGIN DOCUMENT LIST-----\n-----END DOCUMENT LIST-----'})), /a drafted follow-up needs the steps block/);
  const earlier = prepared(doc(delivered));
  assert.match(ok(reply(earlier, piRecord({text:'-----BEGIN DOCUMENT LIST-----\n-----END DOCUMENT LIST-----'}))), /result=document file=-\n/);
  assert.deepEqual(files(earlier), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  assert.match(ok(reply(prepared(doc(three, 1), ['--revision']), piRecord({text:listReply}))), /result=document/);
  assert.match(ok(reply(prepared(doc(three, 1), ['--plan']), piRecord({text:listReply}))), /result=document/);
});
test('a document with no numbered list is not taken as written: launch again for the steps block', () => {
  const dir = prepared(doc(bullets));
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'step-design-1.json'), 'utf8')).items, 0);
  const r = reply(dir, piRecord({text:'-----BEGIN DOCUMENT LIST-----\n-----END DOCUMENT LIST-----'}));
  refused(r, /not taken, launch again: the document has no numbered list to take as written, so the steps block is needed/);
  assert.equal(r.stdout, '');
  assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  ok(reply(prepared(doc(bullets)), piRecord({text:stepsReply})));
});
const toolCases = [
  ['the subagent tool', {tools:['read', 'subagent', 'grep']}, 'the child held tools other than read tools (subagent)'],
  ['a shell and a write tool', {tools:['read', 'bash', 'write']}, 'the child held tools other than read tools (bash, write)'],
  ['a tool a later system message added', {later:['edit']}, 'the child held tools other than read tools (edit)'],
  ['no system message', {system:false}, 'the child\'s record shows no list of its tools'],
  ['a system message without toolsAdded', {toolsAdded:false}, 'the child\'s record shows no list of its tools'],
];
for (const [name, options, reason] of toolCases) {
  test(`a child record with ${name} is recorded as a tool refusal and gives no steps: stop blocked`, () => {
    const dir = prepared();
    const record = piRecord({text:stepsReply, ...options});
    const r = reply(dir, record);
    refused(r, /not taken, stop blocked: /);
    assert.ok(r.stderr.includes(reason), r.stderr);
    assert.equal(r.stdout, '');
    assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
    assert.equal(fs.readFileSync(path.join(dir, 'step-design-1-reply.md'), 'utf8'), `source: ${slash(record)}\nreply: -\ntools: refused, ${reason}\n`);
  });
}
for (const [name, options] of [toolCases[0], toolCases[3]]) {
  test(`after a tool refusal for ${name} the reply is not read again and the child is not launched again`, () => {
    const dir = prepared();
    refused(reply(dir, piRecord({text:stepsReply, ...options})), /not taken, stop blocked: /);
    refused(reply(dir, piRecord({text:stepsReply})), /the reply of launch 1 was already read/);
    refused(launch(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'the child held more than read tools']),
      /not taken, stop blocked: the tools of launch 1's child did not pass the check, so the step-design child is not launched again/);
    assert.deepEqual(files(dir), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  });
}
test('the tools are checked before the reply is read', () => {
  const r = reply(prepared(), piRecord({text:'no block here', tools:['read', 'subagent']}));
  refused(r, /stop blocked: the child held tools other than read tools \(subagent\)/);
  assert.doesNotMatch(r.stderr, /block marker|no steps block/);
});
test('the reply of a launch is read once', () => {
  const dir = prepared();
  ok(reply(dir, piRecord({text:stepsReply})));
  refused(reply(dir, piRecord({text:stepsReply})), /the reply of launch 1 was already read/);
  refused(reply(runDir(), piRecord({text:stepsReply})), /no step-design launch is recorded/);
});
test('the launch again replaces what the first launch wrote while it is unchanged', () => {
  const dir = prepared();
  ok(reply(dir, piRecord({text:stepsReply})));
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'task_sources.js refused step 2']);
  ok(reply(dir, piRecord({text:listReply})));
  assert.ok(!fs.existsSync(path.join(dir, 'steps.md')));
  assert.equal(fs.readFileSync(path.join(dir, 'split-reasons.md'), 'utf8'), `${reasonsBody}\n`);
  const twice = prepared();
  ok(reply(twice, piRecord({text:stepsReply})));
  launched(twice, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'refused']);
  ok(reply(twice, piRecord({text:'-----BEGIN STEPS-----\n1. All of it.\n-----END STEPS-----'})));
  assert.equal(fs.readFileSync(path.join(twice, 'steps.md'), 'utf8'), '1. All of it.\n');
});
test('a foreign split-reasons.md stops the replacement before the earlier steps.md is removed', () => {
  const dir = prepared();
  ok(reply(dir, piRecord({text:stepsReply})));
  write(path.join(dir, 'split-reasons.md'), '2. (split: deliverable)\n');
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'refused']);
  refused(reply(dir, piRecord({text:'-----BEGIN STEPS-----\n1. All of it.\n-----END STEPS-----'})),
    /stop blocked: split-reasons\.md in the run directory is not what an earlier launch of this run gave/);
  assert.equal(fs.readFileSync(path.join(dir, 'steps.md'), 'utf8'), `${stepsBody}\n`);
  assert.equal(fs.readFileSync(path.join(dir, 'split-reasons.md'), 'utf8'), '2. (split: deliverable)\n');
});
test('a steps.md changed after the first launch is not replaced: stop blocked', () => {
  const dir = prepared();
  ok(reply(dir, piRecord({text:stepsReply})));
  fs.appendFileSync(path.join(dir, 'steps.md'), '3. One more.\n');
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'refused']);
  refused(reply(dir, piRecord({text:'-----BEGIN STEPS-----\n1. All of it.\n-----END STEPS-----'})), /stop blocked: steps\.md in the run directory is not what an earlier launch of this run gave/);
  assert.match(fs.readFileSync(path.join(dir, 'steps.md'), 'utf8'), /3\. One more\.\n$/);
});
test('reply rejects the other harness\'s record flag', () => {
  usage(run(['reply', '--run', prepared(), '--cc-root', scratch]), /--cc-root goes with a Claude Code launch/);
  usage(run(['reply', '--run', prepared()]), /--pi-session is required/);
});

const ccRoot = path.join(scratch, 'cc-projects');
const ccEnv = {CLAUDE_CODE_SESSION_ID:'sess-1'};
let ccSeq = 0;
function ccRecord(dir, {tools = ['Read', 'Grep', 'Glob'], shape = true, text = stepsReply}) {
  const base = path.join(ccRoot, 'project', 'sess-1', 'subagents', `agent-a${++ccSeq}`);
  write(`${base}.meta.json`, JSON.stringify({description:`step design 1 ${path.basename(dir)}`}));
  const entries = [{type:'user', message:{role:'user', content:'Task: decide the steps'}}];
  if (shape) entries.push({type:'api-request-shape', shape:{system:[], tools:tools.map((name) => ({name}))}});
  entries.push({type:'assistant', message:{role:'assistant', id:'msg1', content:[{type:'text', text}], stop_reason:'end_turn'}});
  write(`${base}.jsonl`, entries.map((e) => JSON.stringify(e)).join('\n') + '\n');
}
function ccPrepared() {
  const dir = runDir();
  launched(dir, [...ccArgs, ...doc(three, 1), '--plan']);
  return dir;
}
const ccReply = (dir) => run(['reply', '--run', dir, '--cc-root', ccRoot], {env:ccEnv});
test('a Claude Code child with read tools only gives its steps', () => {
  const dir = ccPrepared();
  ccRecord(dir, {});
  assert.match(ok(ccReply(dir)), /^OK step-design attempt=1 result=steps file=.*\n$/);
  assert.match(fs.readFileSync(path.join(dir, 'step-design-1-reply.md'), 'utf8'), /^source: .*agent-a\d+\.jsonl$/m);
  assert.equal(fs.readFileSync(path.join(dir, 'steps.md'), 'utf8'), `${stepsBody}\n`);
});
test('a Claude Code child whose list adds only the server-side advisor gives its steps', () => {
  const dir = ccPrepared();
  ccRecord(dir, {tools:['Read', 'Grep', 'Glob', 'advisor']});
  assert.match(ok(ccReply(dir)), /result=steps/);
  const pi = prepared();
  refused(reply(pi, piRecord({text:stepsReply, tools:['read', 'grep', 'find', 'advisor']})), /other than read tools \(advisor\)/);
});
test('a Claude Code child that held Agent or whose tools are not recorded gives nothing', () => {
  const agent = ccPrepared();
  ccRecord(agent, {tools:['Read', 'Grep', 'Glob', 'Agent']});
  refused(ccReply(agent), /stop blocked: the child held tools other than read tools \(Agent\)/);
  const unknown = ccPrepared();
  ccRecord(unknown, {shape:false});
  refused(ccReply(unknown), /shows no list of its tools/);
  assert.deepEqual(files(unknown), ['request.md', 'step-design-1-reply.md', 'step-design-1.json']);
  refused(run(['reply', '--run', ccPrepared(), '--cc-root', ccRoot], {env:ccEnv}), /no transcript of an agent delegated as 'step design 1 run\d+'/);
});

test('copy-edited copies the user\'s steps.md into a new run directory once', () => {
  const from = write(path.join(runDir(), 'steps.md'), '1. Edited by the user.\r\n');
  const dir = runDir();
  assert.equal(ok(run(['copy-edited', '--from', from, '--run', dir])), `OK step-design copied=${slash(path.join(dir, 'steps.md'))}\n`);
  assert.deepEqual(fs.readFileSync(path.join(dir, 'steps.md')), fs.readFileSync(from));
  refused(run(['copy-edited', '--from', from, '--run', dir]), /cannot create .*steps\.md \(EEXIST\)/);
  usage(run(['copy-edited', '--from', three, '--run', runDir()]), /--from must name a steps\.md/);
  usage(run(['copy-edited', '--from', from, '--run', path.dirname(from)]), /--run must be a new run directory/);
});

function mutant(original, replacement) {
  const dir = path.join(scratch, `mutant${++seq}`);
  fs.cpSync(path.join(scripts, '..'), dir, {recursive:true});
  const file = path.join(dir, 'scripts', 'step_design.js');
  const source = fs.readFileSync(file, 'utf8');
  assert.ok(source.includes(original), `mutation target absent: ${original}`);
  fs.writeFileSync(file, source.replace(original, () => replacement));
  return file;
}
test('control: without the situation check a launch with no situation is taken', () => {
  const script = mutant('if (named.length !== 1)', 'if (named.length > 1)');
  const dir = runDir();
  ok(run(['launch', '--run', dir, ...piArgs, ...doc(three, 1)], {script}));
  assert.ok(fs.existsSync(path.join(dir, 'step-design-1.json')));
});
test('control: without the tool check a child that held subagent gives its steps', () => {
  const script = mutant('if (tools === null || extra.length > 0) {', 'if (false) {');
  const dir = prepared();
  ok(run(['reply', '--run', dir, '--pi-session', piRecord({text:stepsReply, tools:['read', 'subagent']})], {script}));
  assert.ok(fs.existsSync(path.join(dir, 'steps.md')));
});
test('control: without the block check a reply with no block is taken', () => {
  const script = mutant('  if (block.reason !== undefined) refuse(block.reason);', '');
  ok(run(['reply', '--run', prepared(), '--pi-session', piRecord({text:'no block'})], {script}));
});
test('control: without the unchanged check an edited steps.md is replaced', () => {
  const script = mutant('if (held === null || previous.get(name) !== held) {', 'if (false) {');
  const dir = prepared();
  ok(reply(dir, piRecord({text:stepsReply})));
  fs.appendFileSync(path.join(dir, 'steps.md'), '3. One more.\n');
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'refused']);
  ok(run(['reply', '--run', dir, '--pi-session', piRecord({text:'-----BEGIN STEPS-----\n1. All of it.\n-----END STEPS-----'})], {script}));
});
test('control: without the situation check a plan made again takes the document list', () => {
  const script = mutant('    if (launch.situation === "decision") refuse(', '    if (false) refuse(');
  const dir = prepared(doc(three, 1), ['--decision', decision]);
  ok(run(['reply', '--run', dir, '--pi-session', piRecord({text:listReply})], {script}));
});
test('control: without the unread-reply check the child is launched again before its first reply is read', () => {
  const script = mutant('    if (!earlierReply.exists) throw', '    if (false) throw');
  const dir = prepared();
  ok(run(['launch', '--run', dir, ...piArgs, ...doc(three, 1), '--plan', '--retry', 'no reply read'], {script}));
  assert.ok(fs.existsSync(path.join(dir, 'step-design-2.json')));
});
test('control: without the refusal check the child is launched again after a tool refusal', () => {
  const script = mutant('    if (earlierReply.refused) throw', '    if (false) throw');
  const dir = prepared();
  refused(reply(dir, piRecord({text:stepsReply, tools:['read', 'subagent']})), /not taken, stop blocked: /);
  ok(run(['launch', '--run', dir, ...piArgs, ...doc(three, 1), '--plan', '--retry', 'the child held subagent'], {script}));
  assert.ok(fs.existsSync(path.join(dir, 'step-design-2.json')));
});
test('control: without the repeat check a launch again takes another document', () => {
  const script = mutant('  const changed = changedInput(', '  const changed = null && changedInput(');
  const dir = prepared();
  refused(reply(dir, piRecord({text:'no block'})), /not taken, launch again: /);
  ok(run(['launch', '--run', dir, ...piArgs, ...doc(one), '--plan', '--retry', 'no block'], {script}));
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'step-design-2.json'), 'utf8')).document.file, one);
});
test('control: without the numbered-list check a bulleted document is taken as written', () => {
  const script = mutant('    if (launch.items === 0) refuse(', '    if (false) refuse(');
  const dir = prepared(doc(bullets));
  assert.match(ok(run(['reply', '--run', dir, '--pi-session', piRecord({text:'-----BEGIN DOCUMENT LIST-----\n-----END DOCUMENT LIST-----'})], {script})), /result=document file=-\n/);
});
test('control: removing while checking leaves the earlier steps.md removed after a foreign split-reasons.md', () => {
  const script = mutant('    replaced.push(file);', '    fs.rmSync(file);');
  const dir = prepared();
  ok(reply(dir, piRecord({text:stepsReply})));
  write(path.join(dir, 'split-reasons.md'), '2. (split: deliverable)\n');
  launched(dir, [...piArgs, ...doc(three, 1), '--plan', '--retry', 'refused']);
  refused(run(['reply', '--run', dir, '--pi-session', piRecord({text:'-----BEGIN STEPS-----\n1. All of it.\n-----END STEPS-----'})], {script}), /stop blocked: split-reasons\.md/);
  assert.ok(!fs.existsSync(path.join(dir, 'steps.md')));
});
test('control: with the workflow paragraph in every prompt the --plan prompt shows its fixed part', () => {
  const script = mutant('  if (spec !== null) pieces.push(fill(fragments.stepDesignWorkflow, { "<workflow spec path>": slash(spec) }));',
    '  pieces.push(fill(fragments.stepDesignWorkflow, { "<workflow spec path>": spec === null ? "" : slash(spec) }));');
  const call = JSON.parse(ok(run(['launch', '--run', runDir(), ...piArgs, ...doc(three, 1), '--plan'], {script})));
  assert.ok(call.task.includes(fixedLead('stepDesignWorkflow')));
});
NODE
