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
const helper = path.join(scripts, 'reader.js');
const fragments = JSON.parse(fs.readFileSync(path.join(scripts, 'prompt_fragments.json'), 'utf8'));
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'mo-reader-'));
after(() => fs.rmSync(scratch, {recursive:true, force:true}));
const slash = (file) => file.split(path.sep).join('/');
function write(file, text) {
  fs.mkdirSync(path.dirname(file), {recursive:true});
  fs.writeFileSync(file, text);
  return file;
}
let seq = 0;
function runDir() {
  const dir = path.join(scratch, 'ws', 'tmp', 'runs', `run${++seq}`);
  fs.mkdirSync(dir, {recursive:true});
  return dir;
}
function run(args, {env = {}} = {}) {
  const r = spawnSync(process.execPath, [helper, ...args], {encoding:'utf8', env:{...process.env, ...env}});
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
  return r.stderr;
}
function usage(r, pattern) {
  assert.equal(r.status, 64, `expected exit 64, got ${r.status}: ${r.stdout}${r.stderr}`);
  assert.match(r.stderr, pattern);
}
const files = (dir) => fs.readdirSync(dir).sort();
const reader = require(helper);

const delivText = '# Result\nThe patch is done.\nOpen question: use A or B?\n- A: keep the API\n- B: break the API\n\nImpact: later steps wait.\n';
const docs = path.join(scratch, 'docs');
const deliv = write(path.join(docs, 'deliv.md'), delivText);
const crlf = write(path.join(docs, 'crlf.md'), delivText.replace(/\n/g, '\r\n'));
const empty = write(path.join(docs, 'empty.md'), '');
const blank = write(path.join(docs, 'blank.md'), '\n  \n');
const QUESTION = 'What does this ask of me? Use $& and <file> as written.';
const questionFile = write(path.join(docs, 'question.txt'), `${QUESTION}\n`);
const otherQuestionFile = write(path.join(docs, 'other-question.txt'), 'Which option is safer?\n');
const q = (first, last, text) => `Quote ${first}-${last}: ${JSON.stringify(text)}`;
const choice = 'Open question: use A or B?\n- A: keep the API\n- B: break the API';
const goodAnswer = `Claim: The step left a choice open.\n${q(3, 5, choice)}`;
const fill = (text, map) => text.replace(/<file>|<question>/g, (found) => map[found]);
const promptOf = (file, question) => fill(fragments.reader, {'<file>': slash(file), '<question>': question});

const piArgs = ['--harness', 'pi', '--resolved-model', 'claude-haiku-5', '--expected-resolution', 'ref-basic'];
const ccArgs = ['--harness', 'cc', '--resolved-model', 'haiku', '--model', 'haiku'];
const namedArgs = (id = 'q-02', file = deliv) => ['--id', id, '--file', file, '--question', questionFile];
function launch(dir, extra) { return run(['launch', '--run', dir, ...extra]); }
function launched(dir, extra) { return JSON.parse(ok(launch(dir, extra))); }

let sessionSeq = 0;
function piChild({task, tools = ['read', 'grep', 'find'], text, stop = 'stop', toolsAdded = true, later = null}) {
  const entries = [{type:'session', id:'s0', parentId:null}];
  let parent = 's0';
  const add = (entry) => { entries.push({...entry, id:`e${entries.length}`, parentId:parent}); parent = `e${entries.length - 1}`; };
  add({type:'message', message:{role:'system', content:'tools', ...(toolsAdded ? {toolsAdded:tools.map((name) => ({name, description:'d', parameters:{}}))} : {})}});
  add({type:'message', message:{role:'user', content:`Task: ${task}`}});
  if (later !== null) add({type:'message', message:{role:'system', content:'more', toolsAdded:later.map((name) => ({name}))}});
  if (text !== null) add({type:'message', message:{role:'assistant', content:[{type:'thinking', thinking:'x'}, {type:'text', text}], stopReason:stop}});
  return write(path.join(scratch, 'pi', `child${++sessionSeq}.jsonl`), entries.map((e) => JSON.stringify(e)).join('\n') + '\n');
}
const ccRoot = path.join(scratch, 'cc-projects');
const ccEnv = {CLAUDE_CODE_SESSION_ID:'sess-1'};
function ccChild({description, task, tools = ['Read', 'Grep', 'Glob'], shape = true, text}) {
  const base = path.join(ccRoot, 'project', 'sess-1', 'subagents', `agent-a${++sessionSeq}`);
  write(`${base}.meta.json`, JSON.stringify({description}));
  const entries = [{type:'user', message:{role:'user', content:task}}];
  if (shape) entries.push({type:'api-request-shape', shape:{system:[], tools:tools.map((name) => ({name}))}});
  entries.push({type:'assistant', message:{role:'assistant', id:'msg1', content:[{type:'text', text}], stop_reason:'end_turn'}});
  write(`${base}.jsonl`, entries.map((e) => JSON.stringify(e)).join('\n') + '\n');
}
const piReply = (dir, id, call, options, extra = {}) => run(['reply', '--run', dir, '--id', id, '--pi-session', piChild({task:call.task, ...options, ...extra})]);
const ccReply = (dir, id) => run(['reply', '--run', dir, '--id', id, '--cc-root', ccRoot], {env:ccEnv});
function prepared(id = 'q-02', file = deliv) {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...namedArgs(id, file)]);
  return {dir, call};
}
const answerOf = (dir, id) => fs.readFileSync(path.join(dir, `read-${id}-answer.md`), 'utf8');
const endingIn = (out) => out.replace(/^OK reader id=\S+ state=\S+\n\n/, '').replace(/\n$/, '');
const ended = (dir, id) => fs.existsSync(path.join(dir, `read-${id}-answer.md`)) || fs.existsSync(path.join(dir, `read-${id}.result.json`));

test('prepare gives a question its id, effort, deadline and size, and never creates a file', () => {
  const dir = runDir();
  const request = JSON.parse(ok(run(['prepare', '--run', dir, '--file', deliv, '--question', questionFile])));
  assert.deepEqual(request, {id:'user-1', file:slash(deliv), effort:'pro', deadline:300, bytes:Buffer.byteLength(delivText), question:QUESTION});
  assert.deepEqual(files(dir), []);
});
test('the effort is pro whatever the size of the file', () => {
  const dir = runDir();
  const small = write(path.join(docs, 'small.md'), 'x');
  const large = write(path.join(docs, 'large.md'), 'x'.repeat(65536));
  for (const file of [small, large]) {
    assert.equal(JSON.parse(ok(run(['prepare', '--run', dir, '--file', file, '--question', questionFile]))).effort, 'pro');
    const launchDir = runDir();
    launched(launchDir, [...piArgs, ...namedArgs('q-02', file)]);
    assert.equal(JSON.parse(fs.readFileSync(path.join(launchDir, 'read-q-02.json'), 'utf8')).effort, 'pro');
  }
});
test('prepare refuses a file that is missing, empty, blank, a directory or not text, and a question that is empty', () => {
  const dir = runDir();
  const binary = write(path.join(docs, 'binary.bin'), Buffer.from([65, 0, 66]).toString('latin1'));
  const noQuestion = write(path.join(docs, 'noquestion.txt'), ' \n');
  for (const file of [path.join(docs, 'absent.md'), empty, blank, docs, binary]) {
    refused(run(['prepare', '--run', dir, '--file', file, '--question', questionFile]), /names no readable text file|holds no text/);
  }
  refused(run(['prepare', '--run', dir, '--file', deliv, '--question', noQuestion]), /question file holds no text/);
  usage(run(['prepare', '--run', dir, '--file', 'deliv.md', '--question', questionFile]), /--file must be an absolute path/);
  usage(run(['prepare', '--run', dir, '--file', `${docs}/../docs/deliv.md`, '--question', questionFile]), /dot segments/);
  refused(run(['prepare', '--run', path.join(scratch, 'absent'), '--file', deliv, '--question', questionFile]), /no run directory/);
  assert.deepEqual(files(dir), []);
});
test('a Pi launch is isolated, nests nothing and holds the question verbatim in the fixed prompt', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...namedArgs()]);
  assert.deepEqual(Object.keys(call).sort(), ['agent', 'agentScope', 'contextMode', 'expectedResolution', 'nested', 'task', 'timeout']);
  assert.equal(call.agent, 'orchestrator-reader');
  assert.equal(call.agentScope, 'user');
  assert.equal(call.contextMode, 'none');
  assert.equal(call.nested, false);
  assert.equal(call.expectedResolution, 'ref-basic');
  assert.equal(call.timeout, 300);
  assert.equal(call.task, promptOf(deliv, QUESTION));
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.json'), 'utf8'));
  assert.deepEqual(record.call, call);
  assert.equal(record.attempt, 1);
  assert.equal(record.effort, 'pro');
  assert.equal(record.deadline, 300);
  assert.equal(record.resolved_model, 'claude-haiku-5');
  assert.deepEqual(files(dir), ['read-q-02.json']);
});
test('a launch reads its question from a file only: --kind and --status are unknown', () => {
  usage(launch(runDir(), [...piArgs, '--id', 'q-03', '--file', deliv, '--kind', 'gate']), /unknown argument: --kind/);
  usage(launch(runDir(), [...piArgs, ...namedArgs(), '--status', 'failed']), /unknown argument: --status/);
});
test('a Claude Code launch is a background call whose description names the run, id and attempt', () => {
  const dir = runDir();
  const call = launched(dir, [...ccArgs, ...namedArgs()]);
  assert.deepEqual(Object.keys(call).sort(), ['description', 'model', 'prompt', 'run_in_background', 'subagent_type']);
  assert.equal(call.description, `reader q-02 1 ${path.basename(dir)}`);
  assert.equal(call.subagent_type, 'orchestrator-reader');
  assert.equal(call.model, 'haiku');
  assert.equal(call.run_in_background, true);
  assert.equal(call.prompt, promptOf(deliv, QUESTION));
});
test('a launch refuses flags that do not fit its harness and arguments that are not safe', () => {
  const dir = runDir();
  usage(launch(dir, [...piArgs, '--model', 'haiku', ...namedArgs()]), /takes --expected-resolution and no --model/);
  usage(launch(dir, [...ccArgs, '--expected-resolution', 'r', ...namedArgs()]), /takes --model/);
  usage(launch(dir, ['--harness', 'cc', '--resolved-model', 'x', '--model', 'gpt', ...namedArgs()]), /takes --model/);
  usage(launch(dir, ['--harness', 'codex', '--resolved-model', 'x', ...namedArgs()]), /--harness must be pi or cc/);
  usage(launch(dir, ['--harness', 'pi', '--expected-resolution', 'r', ...namedArgs()]), /--resolved-model/);
  usage(launch(dir, [...piArgs, '--id', 'q-02', '--file', deliv]), /--question is required/);
  usage(launch(dir, [...piArgs, ...namedArgs(), '--question', questionFile]), /given twice/);
  usage(launch(dir, [...piArgs, ...namedArgs('q-02', 'deliv.md')]), /--file must be an absolute path/);
  usage(launch('relative/run', [...piArgs, ...namedArgs()]), /--run must be an absolute path/);
  usage(launch(dir, [...piArgs, ...namedArgs(), '--retry', 'x']), /--retry goes with the second launch only/);
  refused(launch(dir, [...piArgs, ...namedArgs('q-02', path.join(docs, 'absent.md'))]), /names no readable text file/);
  assert.deepEqual(files(dir), []);
});
test('an id that is not one plain name never reaches a path', () => {
  const dir = runDir();
  for (const id of ['../x', 'a/b', 'a\\b', '.hidden', 'x.retry', 'a b', 'x'.repeat(65), '-x', '']) {
    const r = launch(dir, [...piArgs, ...namedArgs(id)]);
    assert.ok([64].includes(r.status), `id ${JSON.stringify(id)} gave exit ${r.status}: ${r.stderr}`);
  }
  assert.deepEqual(files(dir), []);
  assert.deepEqual(files(path.dirname(dir)).filter((name) => name.startsWith('read-')), []);
});
test('a launch for a person\'s question takes the question file verbatim and says the id it chose', () => {
  const dir = runDir();
  const r = launch(dir, [...piArgs, '--file', deliv, '--question', questionFile]);
  const call = JSON.parse(ok(r));
  assert.match(r.stderr, /^reader: id=user-1$/m);
  assert.equal(call.task, promptOf(deliv, 'What does this ask of me? Use $& and <file> as written.'));
  assert.deepEqual(files(dir), ['read-user-1.json']);
  const prepared = JSON.parse(ok(run(['prepare', '--run', dir, '--file', deliv, '--question', questionFile])));
  assert.equal(prepared.id, 'user-2');
  const named = launched(dir, [...piArgs, '--id', 'user-2', '--file', deliv, '--question', questionFile]);
  assert.equal(named.task, call.task);
});
test('a reply taken from a Pi child is written as a checked answer and printed whole', () => {
  const {dir, call} = prepared();
  const out = ok(piReply(dir, 'q-02', call, {text:goodAnswer}));
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.reply-1.json'), 'utf8')).counts, {claims:1, not_written:0, dropped:0, ignored:0});
  const expected = [
    `Reader answer for \`${slash(deliv)}\`. Each quote was checked against that file (lines are 1-based).`,
    '',
    '**Claim:** The step left a choice open.',
    '',
    'Quote, lines 3-5:',
    '```',
    choice,
    '```',
    '',
  ].join('\n');
  assert.equal(answerOf(dir, 'q-02'), expected);
  assert.equal(out, `OK reader id=q-02 state=answered\n\n${expected}`);
  assert.deepEqual(files(dir), ['read-q-02-answer.md', 'read-q-02.json', 'read-q-02.reply-1.json']);
  assert.equal(ok(run(['reply', '--run', dir, '--id', 'q-02', '--pi-session', path.join(scratch, 'pi', 'child1.jsonl')])), out);
});
test('quotes may span lines with LF, in a file with CRLF too, and a Not written line stands alone', () => {
  const multi = prepared('q-03');
  ok(piReply(multi.dir, 'q-03', multi.call, {text:`Claim: Both options are listed.\n${q(4, 5, '- A: keep the API\n- B: break the API')}\n${q(3, 3, 'use A or B?')}\n\nClaim: Later steps wait.\n${q(7, 7, 'Impact: later steps wait.')}`}));
  assert.match(answerOf(multi.dir, 'q-03'), /Quote, lines 4-5:\n```\n- A: keep the API\n- B: break the API\n```/);
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...namedArgs('q-04', crlf)]);
  ok(piReply(dir, 'q-04', call, {text:`Claim: The tail has a blank line.\n${q(5, 7, '- B: break the API\n\nImpact: later steps wait.')}`}));
  const only = prepared('q-05');
  ok(piReply(only.dir, 'q-05', only.call, {text:'Not written: a rollback plan'}));
  assert.equal(answerOf(only.dir, 'q-05'), `Reader answer for \`${slash(deliv)}\`. Each quote was checked against that file (lines are 1-based).\n\n**Not written (unverified; the reader did not find it, and the file may still say it):** a rollback plan\n`);
});
test('the rendering of a checked answer cannot carry markup or a fence the answer did not earn', () => {
  const risky = write(path.join(docs, 'risky.md'), 'Run ```x``` now\n# Heading\n');
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...namedArgs('q-06', risky)]);
  ok(piReply(dir, 'q-06', call, {text:`Claim: Use \`rm -rf\` <b>now</b> [x](http://e) *a* _b_ | c\n${q(1, 1, 'Run ```x``` now')}\nNot written: <script>alert(1)</script>`}));
  const shown = answerOf(dir, 'q-06');
  assert.ok(shown.includes('**Claim:** Use \\`rm -rf\\` \\<b\\>now\\</b\\> \\[x\\](http://e) \\*a\\* \\_b\\_ \\| c'), shown);
  assert.ok(shown.includes('````\nRun ```x``` now\n````'), shown);
  assert.ok(shown.includes('\\<script\\>alert(1)\\</script\\>'), shown);
  assert.ok(!/(^|[^\\])<[a-z/]/.test(shown), shown);
});
const nothingLeft = (dropped, ignored) => new RegExp(`No claim with a quote found in the file and no Not written line remain \\(${dropped} claims dropped, ${ignored} lines ignored\\)`);
const bad = [
  ['a quote with one character changed', `Claim: C.\n${q(3, 5, choice.replace('keep', 'kept'))}`, nothingLeft(1, 0)],
  ['a quote of CRLF text', `Claim: C.\n${q(4, 5, '- A: keep the API\r\n- B: break the API')}`, nothingLeft(1, 0)],
  ['a claim with no quote', 'Claim: The step left a choice open.', nothingLeft(1, 0)],
  ['a quote before any claim', q(2, 2, 'The patch is done.'), nothingLeft(0, 1)],
  ['line 0', `Claim: C.\n${q(0, 1, '# Result')}`, nothingLeft(1, 1)],
  ['an empty quote', `Claim: C.\n${q(1, 1, '')}`, nothingLeft(1, 0)],
  ['a blank-only quote', `Claim: C.\n${q(6, 6, ' ')}`, nothingLeft(1, 0)],
  ['a quote that is a JSON number not in the file', 'Claim: C.\nQuote 1-1: 7', nothingLeft(1, 0)],
  ['a quote followed by text', `Claim: C.\n${q(1, 1, '# Result')} and more`, nothingLeft(1, 0)],
  ['a control character in a quote', `Claim: C.\n${q(1, 1, '# Result\u0007')}`, nothingLeft(1, 0)],
  ['a quote at more than one place outside its lines', `Claim: C.\n${q(1, 1, 'the API')}`, nothingLeft(1, 0)],
  ['an empty claim', `Claim:  \n${q(1, 1, '# Result')}`, nothingLeft(1, 0)],
  ['a very long claim', `Claim: ${'x'.repeat(601)}\n${q(1, 1, '# Result')}`, nothingLeft(1, 0)],
  ['an empty Not written item', 'Not written: ', nothingLeft(0, 1)],
  ['an indented quote line', `Claim: C.\n  ${q(1, 1, '# Result')}`, nothingLeft(1, 1)],
];
const taken = [
  ['a quote on lines shifted by one', `Claim: C.\n${q(2, 4, choice)}`, [[3, 5]], 0, 0],
  ['a first line after the last', `Claim: C.\n${q(5, 4, '- B: break the API')}`, [[5, 5]], 0, 0],
  ['a line past the end of the file', `Claim: C.\n${q(7, 8, 'Impact')}`, [[7, 7]], 0, 0],
  ['a quote that is not a JSON string', 'Claim: C.\nQuote 1-1: # Result', [[1, 1]], 0, 0],
  ['a quote with one line number', 'Claim: C.\nQuote 2: "The patch is done."', [[2, 2]], 0, 0],
  ['a quote with no line numbers', 'Claim: C.\nQuote: "Impact: later steps wait."', [[7, 7]], 0, 0],
  ['a quote ending in a line break', `Claim: C.\n${q(5, 5, '- B: break the API\n')}`, [[5, 6]], 0, 0],
  ['a claim followed by a claim', `Claim: One.\nClaim: Two.\n${q(2, 2, 'The patch is done.')}`, [[2, 2]], 1, 0],
  ['a quote after a Not written line', `Not written: x\n${q(2, 2, 'The patch is done.')}`, [], 0, 1],
  ['prose around the lines', `Here it is:\n${goodAnswer}\nThat is all.`, [[3, 5]], 0, 2],
  ['an answer in a code fence', `\`\`\`\n${goodAnswer}\n\`\`\``, [[3, 5]], 0, 2],
  ['a quote before its claim', `${q(2, 2, 'The patch is done.')}\n${goodAnswer}`, [[3, 5]], 0, 1],
  ['an answer of 41 claims', Array.from({length:41}, () => `Claim: C.\n${q(1, 1, '# Result')}`).join('\n'), Array.from({length:40}, () => [1, 1]), 1, 0],
];
for (const [name, text, lines, dropped, ignored] of taken) {
  test(`${name} is taken, with what was dropped or ignored counted`, () => {
    const {dir, call} = prepared();
    ok(piReply(dir, 'q-02', call, {text}));
    const shown = fs.readFileSync(path.join(dir, 'read-q-02-answer.md'), 'utf8');
    assert.deepEqual([...shown.matchAll(/^Quote, lines (\d+)-(\d+):$/gm)].map((m) => [Number(m[1]), Number(m[2])]), lines);
    const counts = JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.reply-1.json'), 'utf8')).counts;
    assert.equal(counts.dropped, dropped);
    assert.equal(counts.ignored, ignored);
    if (dropped === 0 && ignored === 0) assert.doesNotMatch(shown, /The check dropped/);
    else assert.match(shown, new RegExp(`The check dropped ${dropped} claims .* and ignored ${ignored} lines of the answer`));
  });
}
test('a quote in quotation marks that is not a JSON string loses one pair of them', () => {
  const quoted = write(path.join(docs, 'quoted.md'), 'He said "yes" today.\n');
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...namedArgs('q-02', quoted)]);
  ok(piReply(dir, 'q-02', call, {text:'Claim: C.\nQuote 1-1: "He said "yes" today."'}));
  assert.match(fs.readFileSync(path.join(dir, 'read-q-02-answer.md'), 'utf8'), /Quote, lines 1-1:\n```\nHe said "yes" today\.\n```/);
});
test('only the claim whose quote is not in the file is dropped, and the claims around it stay', () => {
  const {dir, call} = prepared();
  ok(piReply(dir, 'q-02', call, {text:`Claim: First.\n${q(2, 2, 'The patch is done.')}\n\nClaim: Invented.\n${q(2, 2, 'The patch is not done.')}\n\nClaim: Bare.\n\nClaim: Last.\n${q(7, 7, 'Impact: later steps wait.')}\n${q(7, 7, 'nowhere at all')}`}));
  const shown = fs.readFileSync(path.join(dir, 'read-q-02-answer.md'), 'utf8');
  assert.match(shown, /\*\*Claim:\*\* First\./);
  assert.match(shown, /\*\*Claim:\*\* Last\./);
  assert.doesNotMatch(shown, /Invented|Bare|nowhere at all/);
  assert.match(shown, /The check dropped 2 claims .* and ignored 0 lines/);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.reply-1.json'), 'utf8')).counts, {claims:2, not_written:0, dropped:2, ignored:0});
});
for (const [name, text, pattern] of bad) {
  test(`${name} is not taken and asks for one more launch`, () => {
    const {dir, call} = prepared();
    const err = refused(piReply(dir, 'q-02', call, {text}), /^reader: not taken, launch again: /m);
    assert.match(err, pattern);
    assert.deepEqual(files(dir), ['read-q-02.json', 'read-q-02.reply-1.json']);
    assert.equal(ended(dir, 'q-02'), false);
  });
}
test('a reply that is cut off, empty or absent is not taken', () => {
  const cut = prepared();
  refused(piReply(cut.dir, 'q-02', cut.call, {text:goodAnswer, stop:'length'}), /launch again: the reply is cut off/);
  const none = prepared();
  refused(piReply(none.dir, 'q-02', none.call, {text:null}), /launch again: the reply is missing/);
  const blankReply = prepared();
  refused(piReply(blankReply.dir, 'q-02', blankReply.call, {text:' \n'}), /launch again: the reply is missing/);
});
test('the reason a reply is not taken is one shell-safe line that holds none of the reply', () => {
  const {dir, call} = prepared();
  const err = refused(piReply(dir, 'q-02', call, {text:`Claim: "$(touch x)" \`id\`\n${q(1, 1, 'zzz "$HOME" \\ \`')}`}), /launch again: /);
  const reason = /launch again: ([^\n]*?); launch again with the same arguments and --retry "([^"\n]*)"/.exec(err);
  assert.ok(reason !== null, err);
  assert.equal(reason[1], reason[2]);
  assert.match(reason[2], /^[A-Za-z0-9 ,.:'()\/-]+$/);
  assert.ok(!err.includes('touch') && !err.includes('HOME'), err);
});
test('a failed check allows exactly one more launch, which repeats the question and carries the reason', () => {
  const {dir, call} = prepared();
  const err = refused(piReply(dir, 'q-02', call, {text:'Claim: no quote.'}), /launch again/);
  const reason = /--retry "([^"\n]*)"/.exec(err)[1];
  refused(piReply(dir, 'q-02', call, {text:'Claim: no quote.'}, {}), /launch again: /);
  const second = launched(dir, [...piArgs, ...namedArgs(), '--retry', reason]);
  assert.equal(second.task, `${call.task}\n\nYour previous answer was not taken: ${reason}. Answer again with that corrected, in the same line format.`);
  assert.equal(second.timeout, 300);
  assert.deepEqual(files(dir), ['read-q-02.json', 'read-q-02.reply-1.json', 'read-q-02.retry.json']);
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.retry.json'), 'utf8')).attempt, 2);
  refused(launch(dir, [...piArgs, ...namedArgs(), '--retry', reason]), /stop needs-human: .*launched twice/);
  const out = ok(piReply(dir, 'q-02', second, {text:goodAnswer}));
  assert.match(out, /^OK reader id=q-02 state=answered\n/);
  assert.match(answerOf(dir, 'q-02'), /Quote, lines 3-5/);
  refused(launch(dir, [...piArgs, ...namedArgs(), '--retry', reason]), /already ended as answered/);
});
test('a second launch needs the reason, the first reply read, and the first launch\'s inputs', () => {
  const {dir, call} = prepared();
  usage(launch(dir, [...piArgs, ...namedArgs()]), /the second launch needs --retry/);
  refused(launch(dir, [...piArgs, ...namedArgs(), '--retry', 'x']), /stop blocked: the reply of launch 1 was never read/);
  refused(piReply(dir, 'q-02', call, {text:'Claim: no quote.'}), /launch again/);
  usage(launch(dir, [...piArgs, ...namedArgs('q-02', crlf), '--retry', 'x']), /must repeat launch 1's file and question: its file differs/);
  usage(launch(dir, [...piArgs, '--id', 'q-02', '--file', deliv, '--question', otherQuestionFile, '--retry', 'x']), /must repeat launch 1's file and question: its question differs/);
  usage(launch(dir, [...piArgs, ...namedArgs(), '--retry', 'two\nlines']), /--retry must be one non-empty line/);
  usage(launch(dir, [...piArgs, ...namedArgs(), '--retry', 'x'.repeat(401)]), /--retry must be one non-empty line/);
  assert.deepEqual(files(dir), ['read-q-02.json', 'read-q-02.reply-1.json']);
});
test('a second failed check ends the reader as failed for good, and every later call says so', () => {
  const {dir, call} = prepared();
  const err = refused(piReply(dir, 'q-02', call, {text:'Claim: no quote.'}), /launch again/);
  const reason = /--retry "([^"\n]*)"/.exec(err)[1];
  const second = launched(dir, [...piArgs, ...namedArgs(), '--retry', reason]);
  const out = ok(piReply(dir, 'q-02', second, {text:`Claim: C.\n${q(2, 2, 'The patch is not done.')}`}));
  assert.match(out, /^OK reader id=q-02 state=failed\n\n/);
  const shown = endingIn(out);
  assert.ok(shown.includes('could not be read through a checked answer'), shown);
  assert.ok(shown.includes(`\`${slash(deliv)}\``), shown);
  assert.ok(shown.includes('1 claims dropped, 0 lines ignored'), shown);
  assert.equal(out, `OK reader id=q-02 state=failed\n\n${shown}\n`);
  assert.ok(!fs.existsSync(path.join(dir, 'read-q-02-answer.md')));
  assert.equal(ok(run(['reply', '--run', dir, '--id', 'q-02', '--pi-session', piChild({task:second.task, text:goodAnswer})])), out);
  refused(launch(dir, [...piArgs, ...namedArgs(), '--retry', reason]), /already ended as failed/);
  refused(run(['skip', '--run', dir, '--id', 'q-02', '--reason', 'late']), /already ended as failed/);
});
test('a child that held a tool beyond the read tools is not trusted, whatever its answer says', () => {
  for (const [tools, shown] of [[['read', 'grep', 'find', 'write'], 'write'], [['read', 'bash', 'edit'], 'bash, edit'], [['read', 'subagent'], 'subagent']]) {
    const {dir, call} = prepared();
    refused(piReply(dir, 'q-02', call, {text:goodAnswer, tools}), new RegExp(`^reader: not taken, stop blocked: the child held tools other than read tools \\(${shown}\\)`, 'm'));
    assert.ok(!fs.existsSync(path.join(dir, 'read-q-02-answer.md')));
    const result = JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.result.json'), 'utf8'));
    assert.equal(result.state, 'blocked');
    assert.ok(result.reason.includes(`other than read tools (${shown})`), result.reason);
    refused(launch(dir, [...piArgs, ...namedArgs(), '--retry', 'x']), /already ended as blocked/);
    refused(piReply(dir, 'q-02', call, {text:goodAnswer}), /stop blocked: the child held tools other than read tools/);
  }
  const later = prepared();
  refused(piReply(later.dir, 'q-02', later.call, {text:goodAnswer, later:['write']}), /other than read tools \(write\)/);
});
test('a child whose record lists no tools is not trusted either', () => {
  const {dir, call} = prepared();
  refused(piReply(dir, 'q-02', call, {text:goodAnswer, toolsAdded:false}), /stop blocked: the child's record shows no list of its tools/);
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.result.json'), 'utf8')).state, 'blocked');
});
test('a session file that is not this launch\'s child is refused and settles nothing', () => {
  const {dir, call} = prepared();
  refused(piReply(dir, 'q-02', {task:'some other task'}, {text:goodAnswer}), /not the record of this launch's child/);
  assert.deepEqual(files(dir), ['read-q-02.json']);
  ok(piReply(dir, 'q-02', call, {text:goodAnswer}));
});
test('a reply names its launch and the right record flag for its harness', () => {
  const {dir, call} = prepared();
  const session = piChild({task:call.task, text:goodAnswer});
  usage(run(['reply', '--run', dir, '--id', 'q-02']), /a Pi reply needs --pi-session/);
  usage(run(['reply', '--run', dir, '--id', 'q-02', '--pi-session', session, '--cc-root', ccRoot]), /--cc-root goes with a Claude Code reply/);
  usage(run(['reply', '--run', dir, '--id', 'q-02', '--pi-session', 'child.jsonl']), /--pi-session must be an absolute path/);
  refused(run(['reply', '--run', dir, '--id', 'q-02', '--pi-session', path.join(scratch, 'pi', 'absent.jsonl')]), /names no readable file/);
  refused(run(['reply', '--run', dir, '--id', 'q-09', '--pi-session', session]), /no reader launch is recorded for q-09/);
  const cc = runDir();
  launched(cc, [...ccArgs, ...namedArgs()]);
  usage(run(['reply', '--run', cc, '--id', 'q-02', '--pi-session', session]), /--pi-session goes with a Pi reply/);
  assert.deepEqual(files(dir), ['read-q-02.json']);
});
test('a Claude Code child is found by its description and read the same way', () => {
  const dir = runDir();
  const call = launched(dir, [...ccArgs, ...namedArgs()]);
  refused(ccReply(dir, 'q-02'), /no transcript of an agent delegated as 'reader q-02 1 run\d+'/);
  assert.deepEqual(files(dir), ['read-q-02.json']);
  ccChild({description:call.description, task:call.prompt, text:goodAnswer});
  assert.match(ok(ccReply(dir, 'q-02')), /^OK reader id=q-02 state=answered\n/);
});
test('a Claude Code child holding Bash, or no recorded tool list, is not trusted; advisor and the hand-back tool are', () => {
  const held = runDir();
  const heldCall = launched(held, [...ccArgs, ...namedArgs()]);
  ccChild({description:heldCall.description, task:heldCall.prompt, tools:['Read', 'Grep', 'Glob', 'Bash'], text:goodAnswer});
  refused(ccReply(held, 'q-02'), /stop blocked: the child held tools other than read tools \(Bash\)/);
  const unknown = runDir();
  const unknownCall = launched(unknown, [...ccArgs, ...namedArgs()]);
  ccChild({description:unknownCall.description, task:unknownCall.prompt, shape:false, text:goodAnswer});
  refused(ccReply(unknown, 'q-02'), /shows no list of its tools/);
  const fine = runDir();
  const fineCall = launched(fine, [...ccArgs, ...namedArgs()]);
  ccChild({description:fineCall.description, task:fineCall.prompt, tools:['Read', 'Grep', 'Glob', 'advisor', 'SubagentHandback'], text:goodAnswer});
  ok(ccReply(fine, 'q-02'));
});
test('a Claude Code retry is a second description and the first one is not read for it', () => {
  const dir = runDir();
  const first = launched(dir, [...ccArgs, ...namedArgs()]);
  ccChild({description:first.description, task:first.prompt, text:'Claim: none.'});
  const err = refused(ccReply(dir, 'q-02'), /launch again/);
  const second = launched(dir, [...ccArgs, ...namedArgs(), '--retry', /--retry "([^"\n]*)"/.exec(err)[1]]);
  assert.equal(second.description, `reader q-02 2 ${path.basename(dir)}`);
  refused(ccReply(dir, 'q-02'), /no transcript of an agent delegated as 'reader q-02 2 run\d+'/);
  ccChild({description:second.description, task:second.prompt, text:goodAnswer});
  ok(ccReply(dir, 'q-02'));
});
test('a file that changed after the launch fails the check, and the one launch again reads it as it is now', () => {
  const moving = write(path.join(docs, 'moving.md'), delivText);
  const {dir, call} = prepared('q-02', moving);
  fs.appendFileSync(moving, 'one more line\n');
  const err = refused(piReply(dir, 'q-02', call, {text:goodAnswer}), /launch again: the file changed since the launch/);
  const second = launched(dir, [...piArgs, ...namedArgs('q-02', moving), '--retry', /--retry "([^"\n]*)"/.exec(err)[1]]);
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'read-q-02.retry.json'), 'utf8')).bytes, Buffer.byteLength(`${delivText}one more line\n`));
  assert.match(ok(piReply(dir, 'q-02', second, {text:goodAnswer})), /^OK reader id=q-02 state=answered\n/);
  assert.match(answerOf(dir, 'q-02'), /Quote, lines 3-5/);
});
test('skip ends a reader that never ran, and a launch, a reply or a second skip cannot undo it', () => {
  const dir = runDir();
  assert.equal(ended(dir, 'q-02'), false);
  assert.match(ok(run(['skip', '--run', dir, '--id', 'q-02', '--reason', 'the model did not resolve to exact'])), /^OK reader id=q-02 state=skipped\n\nThe reader was skipped: the model did not resolve to exact\.\n$/);
  assert.equal(ended(dir, 'q-02'), true);
  assert.deepEqual(files(dir), ['read-q-02.result.json']);
  refused(launch(dir, [...piArgs, ...namedArgs()]), /already ended as skipped/);
  refused(run(['skip', '--run', dir, '--id', 'q-02', '--reason', 'again']), /already ended as skipped/);
  usage(run(['skip', '--run', runDir(), '--id', 'q-02', '--reason', '']), /--reason must be one non-empty line/);
  usage(run(['skip', '--run', runDir(), '--id', 'q-02', '--reason', 'a\nb']), /--reason must be one non-empty line/);
  usage(run(['skip', '--run', runDir(), '--id', '../x', '--reason', 'r']), /--id must be/);
});
test('skip after a launch keeps the deliverable path in what it prints', () => {
  const {dir} = prepared();
  const out = ok(run(['skip', '--run', dir, '--id', 'q-02', '--reason', 'the child never started']));
  assert.equal(endingIn(out), `The reader was skipped: the child never started. Deliverable: \`${slash(deliv)}\`.`);
});
test('a reader is not ended until it answers, and a damaged ending is still an ending', () => {
  const {dir, call} = prepared();
  assert.equal(ended(dir, 'q-02'), false);
  refused(piReply(dir, 'q-02', call, {text:'Claim: no quote.'}), /launch again/);
  assert.equal(ended(dir, 'q-02'), false);
  write(path.join(dir, 'read-q-02.result.json'), '{not json');
  refused(run(['skip', '--run', dir, '--id', 'q-02', '--reason', 'late']), /already ended as damaged/);
  write(path.join(dir, 'read-q-07-answer.md'), '');
  refused(run(['skip', '--run', dir, '--id', 'q-07', '--reason', 'late']), /already ended as damaged/);
  write(path.join(dir, 'read-q-08.result.json'), JSON.stringify({record:'reader-result', state:'unheard-of', reason:'r'}));
  refused(run(['skip', '--run', dir, '--id', 'q-08', '--reason', 'late']), /already ended as damaged/);
});
test('a person\'s question prints the whole answer', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, '--file', deliv, '--question', questionFile]);
  const out = ok(piReply(dir, 'user-1', call, {text:goodAnswer}));
  assert.equal(out, `OK reader id=user-1 state=answered\n\n${answerOf(dir, 'user-1')}`);
});
test('requiring reader.js runs nothing and exports nothing', () => {
  assert.deepEqual(Object.keys(reader), []);
});
test('an unknown operation or flag is a usage error', () => {
  usage(run(['read', '--run', runDir()]), /unknown operation: read/);
  usage(run(['skip', '--run', runDir(), '--id', 'a', '--reason', 'r', '--file', deliv]), /unknown argument: --file/);
  usage(run(['reply', '--run', runDir(), '--id', 'a', '--retry', 'x']), /unknown argument: --retry/);
  usage(run(['prepare', '--run', runDir(), '--file', deliv]), /--question is required/);
});
NODE
