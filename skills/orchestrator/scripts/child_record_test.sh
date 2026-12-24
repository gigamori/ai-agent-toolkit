#!/usr/bin/env bash
set -euo pipefail
scripts=$(cd "$(dirname "$0")" && (pwd -W 2>/dev/null || pwd))
MSYS_NO_PATHCONV=1 node - "$scripts" "$@" <<'NODE'
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const os = require('node:os');
const {test, after} = require('node:test');
const scripts = process.argv[2];
const record = require(path.join(scripts, 'child_record.js'));
const {delegationTranscripts} = require(path.join(scripts, 'cc_transcripts.js'));
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'mo-child-record-'));
after(() => fs.rmSync(scratch, {recursive:true, force:true}));
const MARKER = '--- last reply (verbatim, to the end of this file) ---';
let count = 0;
function fresh(name) { return path.join(scratch, `${++count}-${name}`); }
function jsonl(file, entries) { fs.writeFileSync(file, entries.map((e) => JSON.stringify(e)).join('\n') + '\n'); return file; }
function extractPi(session, out, deliverable) {
  return record.writeRecord({out, source:session, reply:record.piReply(session), deliverable});
}
function ccFind(description, root) {
  const saved = process.env.CLAUDE_CODE_SESSION_ID;
  process.env.CLAUDE_CODE_SESSION_ID = 'sess-1';
  try {
    return delegationTranscripts(description, root);
  } finally {
    if (saved === undefined) delete process.env.CLAUDE_CODE_SESSION_ID; else process.env.CLAUDE_CODE_SESSION_ID = saved;
  }
}
function extractCc(description, root, out) {
  const found = ccFind(description, root);
  assert.ok(found.transcripts.length > 0, found.reason);
  const source = found.transcripts[0];
  return {source, ...record.writeRecord({out, source, reply:record.ccReply(source)})};
}
function lastReply(file) {
  const text = fs.readFileSync(file, 'utf8');
  const at = text.indexOf(`\n${MARKER}\n`);
  assert.ok(at >= 0, 'marker line missing');
  return {head: text.slice(0, at), reply: text.slice(at + MARKER.length + 2)};
}
let piId = 0;
function piMessage(parentId, message) { return {type:'message', id:`e${++piId}`, parentId, timestamp:'2026-12-10T00:00:00.000Z', message}; }
function piSession(build) {
  const entries = [{type:'session', version:3, id:'s', timestamp:'2026-12-10T00:00:00.000Z', cwd:'/w'}];
  let parent = null;
  const add = (message) => { const e = piMessage(parent, message); entries.push(e); parent = e.id; return e; };
  build(add, entries);
  return jsonl(fresh('session.jsonl'), entries);
}
const replyText = 'Wrote the plan.\n  trailing spaces   \n日本語の行\nstatus: needs-decision; file: /r/01-plan.md';

test('pi: the last assistant text is written verbatim', () => {
  const session = piSession((add) => {
    add({role:'user', content:[{type:'text', text:'task'}]});
    add({role:'assistant', content:[{type:'toolCall', id:'t1', name:'write', arguments:{}}], stopReason:'toolUse'});
    add({role:'toolResult', toolCallId:'t1', content:[{type:'text', text:'ok'}]});
    add({role:'assistant', content:[{type:'thinking', thinking:'hidden'}, {type:'text', text:replyText}, {type:'text', text:'second block'}], stopReason:'stop'});
  });
  const out = fresh('01-plan-last-reply.md');
  assert.deepEqual(extractPi(session, out), {state:'complete', request:'-'});
  const {head, reply} = lastReply(out);
  assert.equal(reply, replyText);
  assert.match(head, /^reply: complete$/m);
  assert.match(head, /^stop-reason: stop$/m);
  assert.ok(!head.includes('hidden'));
});

test('pi: a reply cut off mid-way is written as it is, marked cut', () => {
  const session = piSession((add) => {
    add({role:'assistant', content:[{type:'text', text:'Half of a sent'}], stopReason:'aborted'});
  });
  const out = fresh('b-last-reply.md');
  extractPi(session, out);
  const {head, reply} = lastReply(out);
  assert.equal(reply, 'Half of a sent');
  assert.match(head, /^reply: cut$/m);
  assert.match(head, /^stop-reason: aborted$/m);
});

test('decision request: copied verbatim up to the next level-1 or level-2 heading outside fences', () => {
  const session = piSession((add) => { add({role:'assistant', content:[{type:'text', text:'gist'}], stopReason:'stop'}); });
  const section = '## Decision request\n\n- **Question**: which?\n\n```\n## not a heading\n```\n\n### Options\n- a\n- b';
  const deliverable = fresh('01-plan.md');
  fs.writeFileSync(deliverable, `# Plan\n\nbody\n\n${section}\n\n## After\n\nrest\n`);
  const out = fresh('e-last-reply.md');
  assert.equal(extractPi(session, out, deliverable).request, 'copied');
  const {head, reply} = lastReply(out);
  assert.ok(head.includes(`\n\n${section}`), head);
  assert.ok(!head.includes('## After'));
  assert.match(head, /^decision-request: copied from /m);
  assert.equal(reply, 'gist');
  const bare = fresh('02-plan.md');
  fs.writeFileSync(bare, '# Plan\n\nno request\n');
  const out2 = fresh('f-last-reply.md');
  assert.equal(extractPi(session, out2, bare).request, 'none');
  assert.match(lastReply(out2).head, /^decision-request: none$/m);
});

function ccExtract(entries) {
  const root = fresh('projects');
  const agents = path.join(root, 'proj', 'sess-1', 'subagents');
  fs.mkdirSync(agents, {recursive:true});
  fs.writeFileSync(path.join(agents, 'agent-a1.meta.json'), JSON.stringify({description:'mo-run 05 decision-rerun'}));
  jsonl(path.join(agents, 'agent-a1.jsonl'), entries);
  const out = fresh('cc-last-reply.md');
  const r = extractCc('mo-run 05 decision-rerun', root, out);
  return {state:r.state, ...lastReply(out)};
}

test('cc: several text blocks in the last message give only the last block, as the Agent tool returns it', () => {
  const block = (content, stop) => ({type:'assistant', message:{id:'m2', role:'assistant', content:[content], stop_reason:stop}});
  const {state, head, reply} = ccExtract([
    {type:'user', message:{role:'user', content:'task'}},
    block({type:'text', text:'before the advisor call'}, null),
    block({type:'server_tool_use', id:'s1', name:'advisor', input:{}}, null),
    block({type:'advisor_tool_result', tool_use_id:'s1', content:[]}, null),
    block({type:'thinking', thinking:''}, null),
    block({type:'text', text:replyText}, 'end_turn'),
  ]);
  assert.equal(state, 'complete');
  assert.equal(reply, replyText, 'the extraction must equal the final text block the host returns');
  assert.match(head, /^entry: m2$/m);
});

test('cc: a reply handed back through SubagentHandback is the reply the Agent tool returns', () => {
  const handback = 'Gist line.\nstatus: ok; file: /w/out.md';
  const {state, head, reply} = ccExtract([
    {type:'user', message:{role:'user', content:'task'}},
    {type:'assistant', message:{id:'m1', role:'assistant', content:[{type:'text', text:'Running the check now.'}], stop_reason:'tool_use'}},
    {type:'assistant', message:{id:'m2', role:'assistant', content:[{type:'thinking', thinking:''}], stop_reason:null}},
    {type:'assistant', message:{id:'m2', role:'assistant', content:[{type:'tool_use', id:'h1', name:'SubagentHandback', input:{message:handback}}], stop_reason:'tool_use'}},
    {type:'user', message:{role:'user', content:[{type:'tool_result', tool_use_id:'h1', content:[{type:'text', text:'{"success":true}'}]}]}},
  ]);
  assert.equal(state, 'complete');
  assert.equal(reply, handback, 'the reply is the handback message, not the earlier text of the child');
  assert.match(head, /^entry: m2$/m);
});

test('cc: a Bash call that the record also repeats in an api-request-blob entry is one command', () => {
  const call = {type:'tool_use', id:'b1', name:'Bash', input:{command:'ls /w'}};
  const result = {type:'tool_result', tool_use_id:'b1', is_error:false, content:'a.txt'};
  const file = jsonl(fresh('blob.jsonl'), [
    {type:'assistant', message:{id:'m1', role:'assistant', content:[call], stop_reason:'tool_use'}},
    {type:'api-request-blob', message:{id:'m1', role:'assistant', content:[call]}},
    {type:'user', message:{role:'user', content:[result]}},
    {type:'api-request-blob', message:{role:'user', content:[result]}},
  ]);
  assert.deepEqual(record.ccCommands(file), [{command:'ls /w', outcome:'ok', exit:null}]);
});

test('cc: the prompt a child received is the first user message of its record, as a string or as text blocks', () => {
  const make = (content) => jsonl(fresh('prompt.jsonl'), [
    {type:'attachment', message:{role:'user', content:'not a message'}},
    {type:'user', message:{role:'user', content}},
    {type:'user', message:{role:'user', content:[{type:'tool_result', tool_use_id:'x', content:'later'}]}},
  ]);
  assert.equal(record.ccPrompt(make('first\nprompt')), 'first\nprompt');
  assert.equal(record.ccPrompt(make([{type:'text', text:'a'}, {type:'text', text:'b'}])), 'a\nb');
  assert.equal(record.ccPrompt(jsonl(fresh('none.jsonl'), [{type:'assistant', message:{id:'m', role:'assistant', content:[]}}])), null);
});

test('cc: a SubagentHandback without a text message is not a reply', () => {
  const {state} = ccExtract([
    {type:'assistant', message:{id:'m1', role:'assistant', content:[{type:'tool_use', id:'h1', name:'SubagentHandback', input:{}}], stop_reason:'tool_use'}},
    {type:'assistant', message:{id:'m2', role:'assistant', content:[{type:'tool_use', id:'h2', name:'SubagentHandback', input:{message:7}}], stop_reason:'tool_use'}},
  ]);
  assert.equal(state, 'none');
});

test('cc: a stop_reason other than end_turn stays cut', () => {
  const {state, head} = ccExtract([
    {type:'assistant', message:{id:'m1', role:'assistant', content:[{type:'text', text:'half'}], stop_reason:'max_tokens'}},
  ]);
  assert.equal(state, 'cut');
  assert.match(head, /^stop-reason: max_tokens$/m);
});

test('pi: an empty text in the last message is no reply, with that message kept in the header', () => {
  const session = piSession((add) => {
    add({role:'assistant', content:[{type:'thinking', thinking:'h'}, {type:'text', text:'Running sleep now.'}, {type:'toolCall', id:'t1', name:'bash', arguments:{}}], stopReason:'toolUse'});
    add({role:'assistant', content:[{type:'text', text:''}], stopReason:'aborted'});
  });
  const out = fresh('empty-last-reply.md');
  assert.equal(extractPi(session, out).state, 'none');
  const {head, reply} = lastReply(out);
  assert.equal(reply, '(no reply)', 'an earlier message text must not stand in for an empty final reply');
  assert.match(head, /^reply: none$/m);
  assert.match(head, /^stop-reason: aborted$/m);
});


test('a deliverable that does not exist is no Decision request: the record is written and says none', () => {
  const session = piSession((add) => { add({role:'assistant', content:[{type:'text', text:'gist'}], stopReason:'stop'}); });
  const out = fresh('missing-last-reply.md');
  assert.deepEqual(extractPi(session, out, fresh('no-such-deliverable.md')), {state:'complete', request:'none'});
  const {head, reply} = lastReply(out);
  assert.match(head, /^decision-request: none$/m);
  assert.equal(reply, 'gist');
});

test('a deliverable path that is not a readable file is no Decision request either', () => {
  const session = piSession((add) => { add({role:'assistant', content:[{type:'text', text:'gist'}], stopReason:'stop'}); });
  const directory = fresh('a-directory');
  fs.mkdirSync(directory);
  const out = fresh('directory-last-reply.md');
  assert.deepEqual(extractPi(session, out, directory), {state:'complete', request:'none'});
  assert.match(lastReply(out).head, /^decision-request: none$/m);
});

test('a reply with no text and a missing deliverable still gives a record, marked none', () => {
  const session = piSession((add) => { add({role:'assistant', content:[{type:'text', text:''}], stopReason:'aborted'}); });
  const out = fresh('empty-missing-last-reply.md');
  assert.equal(extractPi(session, out, fresh('absent.md')).state, 'none');
  const {head, reply} = lastReply(out);
  assert.equal(reply, '(no reply)');
  assert.match(head, /^decision-request: none$/m);
});

test('the record of a reply is still never overwritten when the deliverable is missing', () => {
  const session = piSession((add) => { add({role:'assistant', content:[{type:'text', text:'gist'}], stopReason:'stop'}); });
  const out = fresh('once-last-reply.md');
  extractPi(session, out, fresh('absent-once.md'));
  assert.throws(() => extractPi(session, out, fresh('absent-once.md')), {code:'EEXIST'});
});

const slashedPath = (file) => file.split(path.sep).join('/');
const userMessage = (text) => ({role:'user', content:[{type:'text', text}]});
function piCall(add, id, name, args, result) {
  add({role:'assistant', content:[{type:'toolCall', id, name, arguments:args}], stopReason:'toolUse'});
  if (result !== undefined) add({role:'toolResult', toolCallId:id, toolName:name, isError:result === 'error', content:[{type:'text', text:'x'}]});
}
function taskFileIn(name = 'task.md') {
  const file = fresh(name);
  fs.writeFileSync(file, 'task');
  return file;
}
function ccLines(entries) {
  return jsonl(fresh('cc.jsonl'), entries.map((entry, index) => ({cwd:scratch, ...entry, uuid:`u${index}`})));
}
const ccUse = (id, name, input) => ({type:'assistant', message:{id:`m-${id}`, role:'assistant', content:[{type:'tool_use', id, name, input}], stop_reason:'tool_use'}});
const ccResult = (id, isError = false) => ({type:'user', message:{role:'user', content:[{type:'tool_result', tool_use_id:id, is_error:isError, content:'x'}]}});

test('pi: the prompt is the first user message with the host\'s Task: prefix taken off', () => {
  const session = piSession((add) => {
    add({role:'system', content:''});
    add(userMessage('Task: pj:ai-workflow\nline two\n\nTask: inner'));
    add(userMessage('a later user message'));
  });
  assert.equal(record.piPrompt(session), 'pj:ai-workflow\nline two\n\nTask: inner');
});

test('pi: a handoff before the task is taken off with the wrapper, and a message of several blocks joins them', () => {
  const handoff = piSession((add) => { add(userMessage('# Background\n\nstate of the work\n\nTask: do the thing\nsecond line')); });
  assert.equal(record.piPrompt(handoff), 'do the thing\nsecond line');
  const blocks = piSession((add) => { add({role:'user', content:[{type:'text', text:'Task: first'}, {type:'image', data:'x'}, {type:'text', text:'second'}]}); });
  assert.equal(record.piPrompt(blocks), 'first\nsecond');
  const plain = piSession((add) => { add({role:'user', content:'Task: as a string'}); });
  assert.equal(record.piPrompt(plain), 'as a string');
});

test('pi: a first message with no known wrapper is returned as it is, and a record with no user message or no file gives null', () => {
  assert.equal(record.piPrompt(piSession((add) => { add(userMessage('no wrapper here')); })), 'no wrapper here');
  assert.equal(record.piPrompt(piSession((add) => { add({role:'assistant', content:[{type:'text', text:'x'}], stopReason:'stop'}); })), null);
  assert.equal(record.piPrompt(fresh('no-such-session.jsonl')), null);
  assert.equal(record.piPrompt(piSession(() => {})), null);
});

test('pi: the prompt follows the branch, so an abandoned first message is not the task', () => {
  const entries = [
    {type:'session', version:3, id:'s', cwd:'/w'},
    {type:'message', id:'a1', parentId:null, message:userMessage('Task: abandoned')},
    {type:'message', id:'b1', parentId:null, message:userMessage('Task: kept')},
    {type:'message', id:'b2', parentId:'b1', message:{role:'assistant', content:[{type:'text', text:'r'}], stopReason:'stop'}},
  ];
  assert.equal(record.piPrompt(jsonl(fresh('branch.jsonl'), entries)), 'kept');
});

test('pi: a read of the task file by the read tool is read, whichever way the path is written', () => {
  const task = taskFileIn();
  const forms = [task, slashedPath(task), task.split(path.sep).join('\\')];
  if (process.platform === 'win32') forms.push(slashedPath(task).replace(/^([A-Za-z]):/, (_, drive) => `/${drive.toLowerCase()}`), task.toUpperCase());
  for (const written of forms) {
    const session = piSession((add) => { add(userMessage('Task: x')); piCall(add, 'r1', 'read', {path:written}, 'ok'); });
    assert.deepEqual(record.toolActivity(session, 'pi', task), {read:'read', files:[]}, written);
  }
});

test('pi: a shell command that holds the task file path is a read, in any quoting, and a failed shell command still shows the path', () => {
  const task = taskFileIn();
  const commands = [`cat ${slashedPath(task)}`, `cat "${task}"`, `Get-Content '${task.split(path.sep).join('\\\\')}'`, `cd ${path.dirname(slashedPath(task))} && cat ./${path.basename(task)} ${slashedPath(task)}`];
  for (const command of commands) {
    for (const tool of ['bash', 'powershell']) {
      const session = piSession((add) => { add(userMessage('Task: x')); piCall(add, 'c1', tool, {command}, 'error'); });
      assert.equal(record.toolActivity(session, 'pi', task).read, 'read', `${tool}: ${command}`);
    }
  }
});

test('pi: a usable record with no read of the task file is missing, however much else it read or ran', () => {
  const task = taskFileIn();
  const other = taskFileIn('other.md');
  const session = piSession((add) => {
    add(userMessage('Task: x'));
    piCall(add, 'r1', 'read', {path:other}, 'ok');
    piCall(add, 'c1', 'bash', {command:`cat ${slashedPath(other)}`}, 'ok');
    piCall(add, 'g1', 'grep', {path:task, pattern:'x'}, 'ok');
    add({role:'assistant', content:[{type:'text', text:'done'}], stopReason:'stop'});
  });
  assert.deepEqual(record.toolActivity(session, 'pi', task), {read:'missing', files:[]});
});

test('pi: a read of the task file that failed is not a read; one with no result yet is', () => {
  const task = taskFileIn();
  const failed = piSession((add) => { add(userMessage('Task: x')); piCall(add, 'r1', 'read', {path:task}, 'error'); });
  assert.equal(record.toolActivity(failed, 'pi', task).read, 'missing');
  const pending = piSession((add) => { add(userMessage('Task: x')); piCall(add, 'r1', 'read', {path:task}); });
  assert.equal(record.toolActivity(pending, 'pi', task).read, 'read');
});

test('pi: a relative path is taken against the working directory the record names', () => {
  const task = taskFileIn('rel-task.md');
  const make = (cwd, written) => jsonl(fresh('rel.jsonl'), [
    {type:'session', version:3, id:'s', cwd},
    {type:'message', id:'e1', parentId:null, message:userMessage('Task: x')},
    {type:'message', id:'e2', parentId:'e1', message:{role:'assistant', content:[{type:'toolCall', id:'t1', name:'read', arguments:{path:written}}], stopReason:'toolUse'}},
    {type:'message', id:'e3', parentId:'e2', message:{role:'toolResult', toolCallId:'t1', toolName:'read', isError:false, content:[]}},
  ]);
  assert.equal(record.toolActivity(make(scratch, path.basename(task)), 'pi', task).read, 'read');
  assert.equal(record.toolActivity(make(path.join(scratch, 'elsewhere'), path.basename(task)), 'pi', task).read, 'missing');
  assert.equal(record.toolActivity(make(scratch, `cat ${path.basename(task)}`), 'pi', task).read, 'missing');
});

test('pi: a shell command with the task file written relative to the record\'s working directory is a read only when the record\'s directory holds it', () => {
  const task = taskFileIn('shell-rel-task.md');
  const make = (cwd) => jsonl(fresh('shell-rel.jsonl'), [
    {type:'session', version:3, id:'s', cwd},
    {type:'message', id:'e1', parentId:null, message:userMessage('Task: x')},
    {type:'message', id:'e2', parentId:'e1', message:{role:'assistant', content:[{type:'toolCall', id:'t1', name:'bash', arguments:{command:`cat ${path.basename(task)}`}}], stopReason:'toolUse'}},
  ]);
  assert.equal(record.toolActivity(make(scratch), 'pi', task).read, 'read');
  assert.equal(record.toolActivity(make(path.join(scratch, 'elsewhere')), 'pi', task).read, 'missing');
});

test('pi: the paths the edit and write tools wrote are listed once each, in order, and failed operations are left out', () => {
  const task = taskFileIn();
  const session = piSession((add) => {
    add(userMessage('Task: x'));
    piCall(add, 'w1', 'write', {path:'C:\\w\\a.txt', content:'1'}, 'ok');
    piCall(add, 'e1', 'edit', {path:'C:\\w\\b.txt', edits:[]}, 'ok');
    piCall(add, 'e2', 'edit', {path:'C:\\w\\b.txt', edits:[]}, 'ok');
    piCall(add, 'w2', 'write', {path:'/w/failed.txt', content:'2'}, 'error');
    piCall(add, 'c1', 'bash', {command:'echo y > /w/shell.txt'}, 'ok');
    piCall(add, 'r1', 'read', {path:'/w/read-only.txt'}, 'ok');
    piCall(add, 'e3', 'edit', {path:'/w/c.txt', edits:[]});
  });
  assert.deepEqual(record.toolActivity(session, 'pi', task), {read:'missing', files:['C:/w/a.txt', 'C:/w/b.txt', '/w/c.txt']});
});

test('pi: a record with no message of the child is unknown, and so is one that cannot be read, however many calls it lists', () => {
  const task = taskFileIn();
  const unknown = {read:'unknown', files:[]};
  assert.deepEqual(record.toolActivity(fresh('absent.jsonl'), 'pi', task), unknown);
  assert.deepEqual(record.toolActivity(piSession(() => {}), 'pi', task), unknown);
  const empty = fresh('empty.jsonl');
  fs.writeFileSync(empty, '');
  assert.deepEqual(record.toolActivity(empty, 'pi', task), unknown);
  const garbage = fresh('garbage.jsonl');
  fs.writeFileSync(garbage, '{not json\n\u0000\u0001\n[1,2]\n');
  assert.deepEqual(record.toolActivity(garbage, 'pi', task), unknown);
  assert.deepEqual(record.toolActivity(scratch, 'pi', task), unknown);
  assert.deepEqual(record.toolActivity('none', 'pi', task), unknown);
});

test('a task file that is not named or a harness that is not known gives unknown, and the written files are still listed for a named harness', () => {
  const task = taskFileIn();
  const session = piSession((add) => { add(userMessage('Task: x')); piCall(add, 'w1', 'write', {path:'/w/a.txt'}, 'ok'); });
  assert.deepEqual(record.toolActivity(session, 'pi', undefined), {read:'unknown', files:['/w/a.txt']});
  assert.deepEqual(record.toolActivity(session, 'pi', ''), {read:'unknown', files:['/w/a.txt']});
  assert.deepEqual(record.toolActivity(session, 'codex', task), {read:'unknown', files:[]});
  assert.deepEqual(record.toolActivity(undefined, 'pi', task), {read:'unknown', files:[]});
});

test('pi: a call with arguments of the wrong shape does not throw and counts as nothing', () => {
  const task = taskFileIn();
  const session = piSession((add) => {
    add(userMessage('Task: x'));
    add({role:'assistant', content:[{type:'toolCall', id:'a', name:'read', arguments:null}, {type:'toolCall', id:'b', name:'read', arguments:{path:7}}, {type:'toolCall', name:'bash', arguments:{command:'cat x'}}, {type:'toolCall', id:'c', name:'edit', arguments:{path:''}}, null, 'text'], stopReason:'toolUse'});
  });
  assert.deepEqual(record.toolActivity(session, 'pi', task), {read:'missing', files:[]});
});

test('cc: Read, Bash and PowerShell calls that name the task file are a read; others are missing', () => {
  const task = taskFileIn();
  const read = ccLines([{type:'user', message:{role:'user', content:'prompt'}}, ccUse('r1', 'Read', {file_path:task}), ccResult('r1')]);
  assert.deepEqual(record.toolActivity(read, 'cc', task), {read:'read', files:[]});
  const bash = ccLines([{type:'user', message:{role:'user', content:'prompt'}}, ccUse('b1', 'Bash', {command:`cat ${slashedPath(task)}`}), ccResult('b1', true)]);
  assert.equal(record.toolActivity(bash, 'cc', task).read, 'read');
  const shell = ccLines([{type:'user', message:{role:'user', content:'prompt'}}, ccUse('p1', 'PowerShell', {command:`Get-Content "${task}"`}), ccResult('p1')]);
  assert.equal(record.toolActivity(shell, 'cc', task).read, 'read');
  const failed = ccLines([ccUse('r1', 'Read', {file_path:task}), ccResult('r1', true)]);
  assert.equal(record.toolActivity(failed, 'cc', task).read, 'missing');
  const lowercase = ccLines([ccUse('r1', 'read', {file_path:task}), ccUse('g1', 'Grep', {pattern:'x', path:task}), ccResult('r1')]);
  assert.equal(record.toolActivity(lowercase, 'cc', task).read, 'missing', 'a tool name is matched as the host spells it, and Grep is not a read');
});

test('cc: the Edit, Write, MultiEdit and NotebookEdit calls give the written paths, a failed one is left out, and a repeat in an api-request-blob entry counts once', () => {
  const task = taskFileIn();
  const write = ccUse('w1', 'Write', {file_path:'C:\\w\\a.txt', content:'1'});
  const file = ccLines([
    {type:'user', message:{role:'user', content:'prompt'}},
    write, {type:'api-request-blob', message:write.message}, ccResult('w1'),
    ccUse('e1', 'Edit', {file_path:'/w/b.txt', old_string:'a', new_string:'b'}), ccResult('e1'),
    ccUse('e2', 'Edit', {file_path:'/w/failed.txt', old_string:'a', new_string:'b'}), ccResult('e2', true),
    ccUse('m1', 'MultiEdit', {file_path:'/w/c.txt', edits:[]}), ccResult('m1'),
    ccUse('n1', 'NotebookEdit', {notebook_path:'/w/d.ipynb'}), ccResult('n1'),
    ccUse('b1', 'Bash', {command:'echo y > /w/shell.txt'}), ccResult('b1'),
    ccUse('r1', 'Read', {file_path:'/w/read-only.txt'}), ccResult('r1'),
  ]);
  assert.deepEqual(record.toolActivity(file, 'cc', task), {read:'missing', files:['C:/w/a.txt', '/w/b.txt', '/w/c.txt', '/w/d.ipynb']});
});

test('cc: a transcript with no user or assistant entry is unknown', () => {
  const task = taskFileIn();
  const file = ccLines([{type:'attachment', message:{role:'user', content:'x'}}, {type:'api-request-shape', shape:{tools:[]}}]);
  assert.deepEqual(record.toolActivity(file, 'cc', task), {read:'unknown', files:[]});
  assert.deepEqual(record.toolActivity(fresh('absent.jsonl'), 'cc', task), {read:'unknown', files:[]});
});

test('a Pi record of the shape the host writes gives its task, its read and its written paths', () => {
  const task = taskFileIn('02-task.md');
  const out = slashedPath(fresh('02-execute.md'));
  const session = jsonl(fresh('real-pi.jsonl'), [
    {type:'session', version:3, id:'01a2', timestamp:'2026-12-23T22:48:46.495Z', cwd:scratch, parentSession:'p'},
    {type:'custom', customType:'session-lineage', data:{kind:'subagent', goal:'g'}, id:'29e7c977', parentId:null},
    {type:'model_change', id:'103f273e', parentId:'29e7c977', provider:'pi-claude-agent-sdk', modelId:'sonnet'},
    {type:'message', id:'c10ffdc1', parentId:'103f273e', message:{role:'system', content:'', toolsAdded:[{name:'read'}, {name:'bash'}]}},
    {type:'message', id:'d1', parentId:'c10ffdc1', message:{role:'user', content:[{type:'text', text:`Task: mode: execute\nRead ${slashedPath(task)} first.\nstatus: ok; file: ${out}`}]}},
    {type:'custom_message', customType:'taskflow-child-context', id:'d2', parentId:'d1'},
    {type:'message', id:'d3', parentId:'d2', message:{role:'assistant', content:[{type:'thinking', thinking:'t'}, {type:'toolCall', id:'toolu_01', name:'read', arguments:{path:task.split(path.sep).join('\\')}}], stopReason:'toolUse'}},
    {type:'custom', customType:'claude-agent-sdk-tool-watch', id:'d4', parentId:'d3'},
    {type:'message', id:'d5', parentId:'d4', message:{role:'toolResult', toolCallId:'toolu_01', toolName:'read', isError:false, content:[{type:'text', text:'task'}]}},
    {type:'message', id:'d6', parentId:'d5', message:{role:'assistant', content:[{type:'toolCall', id:'toolu_02', name:'write', arguments:{path:out, content:'# r'}}], stopReason:'toolUse'}},
    {type:'message', id:'d7', parentId:'d6', message:{role:'toolResult', toolCallId:'toolu_02', toolName:'write', isError:false, content:[{type:'text', text:'ok'}]}},
    {type:'message', id:'d8', parentId:'d7', message:{role:'assistant', content:[{type:'text', text:`done\nstatus: ok; file: ${out}`}], stopReason:'stop'}},
  ]);
  assert.equal(record.piPrompt(session), `mode: execute\nRead ${slashedPath(task)} first.\nstatus: ok; file: ${out}`);
  assert.deepEqual(record.toolActivity(session, 'pi', task), {read:'read', files:[out]});
  assert.equal(record.piReply(session).text, `done\nstatus: ok; file: ${out}`);
});

NODE
