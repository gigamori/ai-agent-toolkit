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

test('pi: a last message without text falls back to the latest message that has text', () => {
  const session = piSession((add) => {
    add({role:'assistant', content:[{type:'text', text:'Reading the inputs.'}], stopReason:'toolUse'});
    add({role:'assistant', content:[{type:'toolCall', id:'t2', name:'read', arguments:{}}], stopReason:'aborted'});
  });
  const out = fresh('a-last-reply.md');
  assert.equal(extractPi(session, out).state, 'cut');
  assert.equal(lastReply(out).reply, 'Reading the inputs.');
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

test('pi: no assistant text at all writes no reply', () => {
  const session = piSession((add) => { add({role:'user', content:[{type:'text', text:'task'}]}); });
  const out = fresh('c-last-reply.md');
  assert.equal(extractPi(session, out).state, 'none');
  const {head, reply} = lastReply(out);
  assert.equal(reply, '(no reply)');
  assert.match(head, /^reply: none$/m);
});

test('pi: only the branch that ends at the last entry counts', () => {
  const session = piSession((add, entries) => {
    const root = add({role:'user', content:[{type:'text', text:'task'}]});
    add({role:'assistant', content:[{type:'text', text:'abandoned branch'}], stopReason:'stop'});
    entries.push(piMessage(root.id, {role:'assistant', content:[{type:'text', text:'kept branch'}], stopReason:'stop'}));
  });
  const out = fresh('d-last-reply.md');
  extractPi(session, out);
  assert.equal(lastReply(out).reply, 'kept branch');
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

test('cc: the transcript found by description gives the last message id text', () => {
  const root = fresh('projects');
  const agents = path.join(root, 'proj', 'sess-1', 'subagents');
  fs.mkdirSync(agents, {recursive:true});
  fs.writeFileSync(path.join(agents, 'agent-a1.meta.json'), JSON.stringify({description:'mo-run 05 decision-rerun'}));
  fs.writeFileSync(path.join(agents, 'agent-z9.meta.json'), JSON.stringify({description:'another turn'}));
  jsonl(path.join(agents, 'agent-z9.jsonl'), [{type:'assistant', message:{id:'m9', role:'assistant', content:[{type:'text', text:'wrong agent'}], stop_reason:'end_turn'}}]);
  jsonl(path.join(agents, 'agent-a1.jsonl'), [
    {type:'user', message:{role:'user', content:'task'}},
    {type:'assistant', message:{id:'m1', role:'assistant', content:[{type:'text', text:'earlier text'}], stop_reason:'tool_use'}},
    {type:'assistant', message:{id:'m2', role:'assistant', content:[{type:'thinking', thinking:'hidden'}], stop_reason:null}},
    {type:'assistant', message:{id:'m2', role:'assistant', content:[{type:'text', text:replyText}], stop_reason:'end_turn'}},
  ]);
  const out = fresh('g-last-reply.md');
  const r = extractCc('mo-run 05 decision-rerun', root, out);
  assert.equal(r.state, 'complete');
  assert.ok(r.source.endsWith('agent-a1.jsonl'));
  const {head, reply} = lastReply(out);
  assert.equal(reply, replyText);
  assert.match(head, /^entry: m2$/m);
  const missing = ccFind('no such turn', root);
  assert.equal(missing.transcripts.length, 0);
  assert.match(missing.reason, /no transcript of an agent delegated as 'no such turn'/);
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

test('cc: a last message whose entries all lack stop_reason is complete', () => {
  const {state, head, reply} = ccExtract([
    {type:'assistant', message:{id:'m1', role:'assistant', content:[{type:'text', text:'done'}], stop_reason:null}},
    {type:'assistant', message:{id:'m1', role:'assistant', content:[{type:'text', text:'final'}]}},
  ]);
  assert.equal(state, 'complete');
  assert.equal(reply, 'final');
  assert.match(head, /^reply: complete$/m);
  assert.match(head, /^stop-reason: -$/m);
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

test('an existing output file is refused and kept', () => {
  const session = piSession((add) => { add({role:'assistant', content:[{type:'text', text:'x'}], stopReason:'stop'}); });
  const out = fresh('i-last-reply.md');
  fs.writeFileSync(out, 'kept');
  assert.throws(() => extractPi(session, out), /cannot create/);
  assert.equal(fs.readFileSync(out, 'utf8'), 'kept');
});
NODE
