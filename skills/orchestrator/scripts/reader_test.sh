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
const questionFile = write(path.join(docs, 'question.txt'), 'What does this ask of me? Use $& and <file> as written.\n');
const q = (first, last, text) => `Quote ${first}-${last}: ${JSON.stringify(text)}`;
const choice = 'Open question: use A or B?\n- A: keep the API\n- B: break the API';
const goodAnswer = `Claim: The step left a choice open.\n${q(3, 5, choice)}`;
const fill = (text, map) => text.replace(/<file>|<question>/g, (found) => map[found]);
const questionOf = (kind, status) => (kind === 'gate' ? fragments.readerGate : fragments.readerAsk.replace('<status>', status));
const promptOf = (file, question) => fill(fragments.reader, {'<file>': slash(file), '<question>': question});

const piArgs = ['--harness', 'pi', '--resolved-model', 'claude-haiku-5', '--expected-resolution', 'ref-basic'];
const ccArgs = ['--harness', 'cc', '--resolved-model', 'haiku', '--model', 'haiku'];
const gateArgs = (id = 'gate-02', file = deliv) => ['--id', id, '--file', file, '--kind', 'gate'];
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
function gatePrepared(id = 'gate-02', file = deliv) {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...gateArgs(id, file)]);
  return {dir, call};
}

test('prepare gives a question its id, effort, deadline and size, and never creates a file', () => {
  const dir = runDir();
  const request = JSON.parse(ok(run(['prepare', '--run', dir, '--file', deliv, '--question', questionFile])));
  assert.deepEqual(request, {id:'user-1', file:slash(deliv), kind:'question', status:null, effort:'pro', deadline:300, bytes:Buffer.byteLength(delivText), question:'What does this ask of me? Use $& and <file> as written.'});
  assert.deepEqual(files(dir), []);
});
test('the effort is pro whatever the size of the file', () => {
  const dir = runDir();
  const small = write(path.join(docs, 'small.md'), 'x');
  const large = write(path.join(docs, 'large.md'), 'x'.repeat(65536));
  for (const file of [small, large]) {
    assert.equal(JSON.parse(ok(run(['prepare', '--run', dir, '--file', file, '--question', questionFile]))).effort, 'pro');
    const launchDir = runDir();
    launched(launchDir, [...piArgs, ...gateArgs('gate-02', file)]);
    assert.equal(JSON.parse(fs.readFileSync(path.join(launchDir, 'read-gate-02.json'), 'utf8')).effort, 'pro');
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
test('a Pi launch is isolated, nests nothing and holds the fixed prompt for a gate', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...gateArgs()]);
  assert.deepEqual(Object.keys(call).sort(), ['agent', 'agentScope', 'contextMode', 'expectedResolution', 'nested', 'task', 'timeout']);
  assert.equal(call.agent, 'orchestrator-reader');
  assert.equal(call.agentScope, 'user');
  assert.equal(call.contextMode, 'none');
  assert.equal(call.nested, false);
  assert.equal(call.expectedResolution, 'ref-basic');
  assert.equal(call.timeout, 300);
  assert.equal(call.task, promptOf(deliv, fragments.readerGate));
  const record = JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.json'), 'utf8'));
  assert.deepEqual(record.call, call);
  assert.equal(record.attempt, 1);
  assert.equal(record.effort, 'pro');
  assert.equal(record.deadline, 300);
  assert.equal(record.resolved_model, 'claude-haiku-5');
  assert.deepEqual(files(dir), ['read-gate-02.json']);
});
test('a launch for an ask puts the status into the fixed question, and a status goes with ask only', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, '--id', 'ask-03', '--file', deliv, '--kind', 'ask', '--status', 'needs-decision']);
  assert.equal(call.task, promptOf(deliv, questionOf('ask', 'needs-decision')));
  usage(launch(runDir(), [...piArgs, '--id', 'ask-03', '--file', deliv, '--kind', 'ask']), /--kind ask needs --status/);
  usage(launch(runDir(), [...piArgs, ...gateArgs(), '--status', 'failed']), /--status goes with --kind ask/);
  for (const status of ['two words', 'line\nbreak', '', 'x'.repeat(41), '-lead', 'UPPER']) {
    usage(launch(runDir(), [...piArgs, '--id', 'ask-03', '--file', deliv, '--kind', 'ask', '--status', status]), /--status must be/);
  }
});
test('a Claude Code launch is a background call whose description names the run, id and attempt', () => {
  const dir = runDir();
  const call = launched(dir, [...ccArgs, ...gateArgs()]);
  assert.deepEqual(Object.keys(call).sort(), ['description', 'model', 'prompt', 'run_in_background', 'subagent_type']);
  assert.equal(call.description, `reader gate-02 1 ${path.basename(dir)}`);
  assert.equal(call.subagent_type, 'orchestrator-reader');
  assert.equal(call.model, 'haiku');
  assert.equal(call.run_in_background, true);
  assert.equal(call.prompt, promptOf(deliv, fragments.readerGate));
});
test('a launch refuses flags that do not fit its harness and arguments that are not safe', () => {
  const dir = runDir();
  usage(launch(dir, [...piArgs, '--model', 'haiku', ...gateArgs()]), /takes --expected-resolution and no --model/);
  usage(launch(dir, [...ccArgs, '--expected-resolution', 'r', ...gateArgs()]), /takes --model/);
  usage(launch(dir, ['--harness', 'cc', '--resolved-model', 'x', '--model', 'gpt', ...gateArgs()]), /takes --model/);
  usage(launch(dir, ['--harness', 'codex', '--resolved-model', 'x', ...gateArgs()]), /--harness must be pi or cc/);
  usage(launch(dir, ['--harness', 'pi', '--expected-resolution', 'r', ...gateArgs()]), /--resolved-model/);
  usage(launch(dir, [...piArgs, '--id', 'gate-02', '--file', deliv]), /exactly one of --kind and --question/);
  usage(launch(dir, [...piArgs, ...gateArgs(), '--question', questionFile]), /exactly one of --kind and --question/);
  usage(launch(dir, [...piArgs, '--file', deliv, '--kind', 'gate']), /--kind needs --id/);
  usage(launch(dir, [...piArgs, ...gateArgs(), '--kind', 'ask']), /given twice/);
  usage(launch(dir, [...piArgs, ...gateArgs('gate-02', 'deliv.md')]), /--file must be an absolute path/);
  usage(launch('relative/run', [...piArgs, ...gateArgs()]), /--run must be an absolute path/);
  usage(launch(dir, [...piArgs, '--id', 'gate-02', '--file', deliv, '--kind', 'other']), /--kind must be gate or ask/);
  usage(launch(dir, [...piArgs, ...gateArgs(), '--retry', 'x']), /--retry goes with the second launch only/);
  refused(launch(dir, [...piArgs, ...gateArgs('gate-02', path.join(docs, 'absent.md'))]), /names no readable text file/);
  assert.deepEqual(files(dir), []);
});
test('an id that is not one plain name never reaches a path', () => {
  const dir = runDir();
  for (const id of ['../x', 'a/b', 'a\\b', '.hidden', 'x.retry', 'a b', 'x'.repeat(65), '-x', '']) {
    const r = launch(dir, [...piArgs, ...gateArgs(id)]);
    assert.ok([64].includes(r.status), `id ${JSON.stringify(id)} gave exit ${r.status}: ${r.stderr}`);
  }
  assert.deepEqual(files(dir), []);
  assert.deepEqual(files(path.dirname(dir)).filter((name) => name.startsWith('read-')), []);
  assert.equal(reader.readerRequest(dir, '../x', deliv, 'gate', null), null);
  assert.equal(reader.readerResult(dir, '../x'), null);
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
test('a reply taken from a Pi child is written as a checked answer, and a gate prints its counts and path only', () => {
  const {dir, call} = gatePrepared();
  const out = ok(piReply(dir, 'gate-02', call, {text:goodAnswer}));
  const line = `A read-only reader child extracted from the deliverable 1 claim with checked quotes and 0 items it did not find, and the check dropped 0 claims; its answer is in \`${slash(path.join(dir, 'read-gate-02-answer.md'))}\`. It is an extract, not a judgment: nothing in it approves or accepts the work.`;
  assert.equal(out, `OK reader id=gate-02 state=answered\n\n${line}\n`);
  assert.equal(reader.readerSummary(dir, 'gate-02'), line);
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.reply-1.json'), 'utf8')).counts, {claims:1, not_written:0, dropped:0, ignored:0});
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
  assert.equal(fs.readFileSync(path.join(dir, 'read-gate-02-answer.md'), 'utf8'), expected);
  assert.equal(reader.readerResult(dir, 'gate-02'), expected);
  assert.deepEqual(files(dir), ['read-gate-02-answer.md', 'read-gate-02.json', 'read-gate-02.reply-1.json']);
  assert.equal(ok(run(['reply', '--run', dir, '--id', 'gate-02', '--pi-session', path.join(scratch, 'pi', 'child1.jsonl')])), out);
});
test('quotes may span lines with LF, in a file with CRLF too, and a Not written line stands alone', () => {
  const multi = gatePrepared('gate-03');
  ok(piReply(multi.dir, 'gate-03', multi.call, {text:`Claim: Both options are listed.\n${q(4, 5, '- A: keep the API\n- B: break the API')}\n${q(3, 3, 'use A or B?')}\n\nClaim: Later steps wait.\n${q(7, 7, 'Impact: later steps wait.')}`}));
  assert.match(reader.readerResult(multi.dir, 'gate-03'), /Quote, lines 4-5:\n```\n- A: keep the API\n- B: break the API\n```/);
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...gateArgs('gate-04', crlf)]);
  ok(piReply(dir, 'gate-04', call, {text:`Claim: The tail has a blank line.\n${q(5, 7, '- B: break the API\n\nImpact: later steps wait.')}`}));
  const only = gatePrepared('gate-05');
  ok(piReply(only.dir, 'gate-05', only.call, {text:'Not written: a rollback plan'}));
  assert.equal(reader.readerResult(only.dir, 'gate-05'), `Reader answer for \`${slash(deliv)}\`. Each quote was checked against that file (lines are 1-based).\n\n**Not written (unverified; the reader did not find it, and the file may still say it):** a rollback plan\n`);
});
test('the rendering of a checked answer cannot carry markup or a fence the answer did not earn', () => {
  const risky = write(path.join(docs, 'risky.md'), 'Run ```x``` now\n# Heading\n');
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...gateArgs('gate-06', risky)]);
  ok(piReply(dir, 'gate-06', call, {text:`Claim: Use \`rm -rf\` <b>now</b> [x](http://e) *a* _b_ | c\n${q(1, 1, 'Run ```x``` now')}\nNot written: <script>alert(1)</script>`}));
  const shown = reader.readerResult(dir, 'gate-06');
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
    const {dir, call} = gatePrepared();
    ok(piReply(dir, 'gate-02', call, {text}));
    const shown = fs.readFileSync(path.join(dir, 'read-gate-02-answer.md'), 'utf8');
    assert.deepEqual([...shown.matchAll(/^Quote, lines (\d+)-(\d+):$/gm)].map((m) => [Number(m[1]), Number(m[2])]), lines);
    const counts = JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.reply-1.json'), 'utf8')).counts;
    assert.equal(counts.dropped, dropped);
    assert.equal(counts.ignored, ignored);
    if (dropped === 0 && ignored === 0) assert.doesNotMatch(shown, /The check dropped/);
    else assert.match(shown, new RegExp(`The check dropped ${dropped} claims .* and ignored ${ignored} lines of the answer`));
  });
}
test('a quote in quotation marks that is not a JSON string loses one pair of them', () => {
  const quoted = write(path.join(docs, 'quoted.md'), 'He said "yes" today.\n');
  const dir = runDir();
  const call = launched(dir, [...piArgs, ...gateArgs('gate-02', quoted)]);
  ok(piReply(dir, 'gate-02', call, {text:'Claim: C.\nQuote 1-1: "He said "yes" today."'}));
  assert.match(fs.readFileSync(path.join(dir, 'read-gate-02-answer.md'), 'utf8'), /Quote, lines 1-1:\n```\nHe said "yes" today\.\n```/);
});
test('only the claim whose quote is not in the file is dropped, and the claims around it stay', () => {
  const {dir, call} = gatePrepared();
  ok(piReply(dir, 'gate-02', call, {text:`Claim: First.\n${q(2, 2, 'The patch is done.')}\n\nClaim: Invented.\n${q(2, 2, 'The patch is not done.')}\n\nClaim: Bare.\n\nClaim: Last.\n${q(7, 7, 'Impact: later steps wait.')}\n${q(7, 7, 'nowhere at all')}`}));
  const shown = fs.readFileSync(path.join(dir, 'read-gate-02-answer.md'), 'utf8');
  assert.match(shown, /\*\*Claim:\*\* First\./);
  assert.match(shown, /\*\*Claim:\*\* Last\./);
  assert.doesNotMatch(shown, /Invented|Bare|nowhere at all/);
  assert.match(shown, /The check dropped 2 claims .* and ignored 0 lines/);
  assert.match(reader.readerSummary(dir, 'gate-02'), /2 claims with checked quotes and 0 items it did not find, and the check dropped 2 claims/);
});
for (const [name, text, pattern] of bad) {
  test(`${name} is not taken and asks for one more launch`, () => {
    const {dir, call} = gatePrepared();
    const err = refused(piReply(dir, 'gate-02', call, {text}), /^reader: not taken, launch again: /m);
    assert.match(err, pattern);
    assert.deepEqual(files(dir), ['read-gate-02.json', 'read-gate-02.reply-1.json']);
    assert.equal(reader.readerResult(dir, 'gate-02'), null);
  });
}
test('a reply that is cut off, empty or absent is not taken', () => {
  const cut = gatePrepared();
  refused(piReply(cut.dir, 'gate-02', cut.call, {text:goodAnswer, stop:'length'}), /launch again: the reply is cut off/);
  const none = gatePrepared();
  refused(piReply(none.dir, 'gate-02', none.call, {text:null}), /launch again: the reply is missing/);
  const blankReply = gatePrepared();
  refused(piReply(blankReply.dir, 'gate-02', blankReply.call, {text:' \n'}), /launch again: the reply is missing/);
});
test('the reason a reply is not taken is one shell-safe line that holds none of the reply', () => {
  const {dir, call} = gatePrepared();
  const err = refused(piReply(dir, 'gate-02', call, {text:`Claim: "$(touch x)" \`id\`\n${q(1, 1, 'zzz "$HOME" \\ \`')}`}), /launch again: /);
  const reason = /launch again: ([^\n]*?); launch again with the same arguments and --retry "([^"\n]*)"/.exec(err);
  assert.ok(reason !== null, err);
  assert.equal(reason[1], reason[2]);
  assert.match(reason[2], /^[A-Za-z0-9 ,.:'()\/-]+$/);
  assert.ok(!err.includes('touch') && !err.includes('HOME'), err);
});
test('a failed check allows exactly one more launch, which repeats the question and carries the reason', () => {
  const {dir, call} = gatePrepared();
  const err = refused(piReply(dir, 'gate-02', call, {text:'Claim: no quote.'}), /launch again/);
  const reason = /--retry "([^"\n]*)"/.exec(err)[1];
  refused(piReply(dir, 'gate-02', call, {text:'Claim: no quote.'}, {}), /launch again: /);
  const second = launched(dir, [...piArgs, ...gateArgs(), '--retry', reason]);
  assert.equal(second.task, `${call.task}\n\nYour previous answer was not taken: ${reason}. Answer again with that corrected, in the same line format.`);
  assert.equal(second.timeout, 300);
  assert.deepEqual(files(dir), ['read-gate-02.json', 'read-gate-02.reply-1.json', 'read-gate-02.retry.json']);
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.retry.json'), 'utf8')).attempt, 2);
  refused(launch(dir, [...piArgs, ...gateArgs(), '--retry', reason]), /stop needs-human: .*launched twice/);
  const out = ok(piReply(dir, 'gate-02', second, {text:goodAnswer}));
  assert.match(out, /^OK reader id=gate-02 state=answered\n/);
  assert.match(reader.readerResult(dir, 'gate-02'), /Quote, lines 3-5/);
  refused(launch(dir, [...piArgs, ...gateArgs(), '--retry', reason]), /already ended as answered/);
});
test('a second launch needs the reason, the first reply read, and the first launch\'s inputs', () => {
  const {dir, call} = gatePrepared();
  usage(launch(dir, [...piArgs, ...gateArgs()]), /the second launch needs --retry/);
  refused(launch(dir, [...piArgs, ...gateArgs(), '--retry', 'x']), /stop blocked: the reply of launch 1 was never read/);
  refused(piReply(dir, 'gate-02', call, {text:'Claim: no quote.'}), /launch again/);
  usage(launch(dir, [...piArgs, ...gateArgs('gate-02', crlf), '--retry', 'x']), /must repeat launch 1's file, kind, status and question: its file differs/);
  usage(launch(dir, [...piArgs, '--id', 'gate-02', '--file', deliv, '--kind', 'ask', '--status', 'failed', '--retry', 'x']), /must repeat launch 1's/);
  usage(launch(dir, [...piArgs, ...gateArgs(), '--retry', 'two\nlines']), /--retry must be one non-empty line/);
  usage(launch(dir, [...piArgs, ...gateArgs(), '--retry', 'x'.repeat(401)]), /--retry must be one non-empty line/);
  assert.deepEqual(files(dir), ['read-gate-02.json', 'read-gate-02.reply-1.json']);
});
test('a second failed check ends the reader as failed for good, and every later call says so', () => {
  const {dir, call} = gatePrepared();
  const err = refused(piReply(dir, 'gate-02', call, {text:'Claim: no quote.'}), /launch again/);
  const reason = /--retry "([^"\n]*)"/.exec(err)[1];
  const second = launched(dir, [...piArgs, ...gateArgs(), '--retry', reason]);
  const out = ok(piReply(dir, 'gate-02', second, {text:`Claim: C.\n${q(2, 2, 'The patch is not done.')}`}));
  assert.match(out, /^OK reader id=gate-02 state=failed\n\n/);
  const shown = reader.readerResult(dir, 'gate-02');
  assert.ok(shown.includes('could not be read through a checked answer'), shown);
  assert.ok(shown.includes(`\`${slash(deliv)}\``), shown);
  assert.ok(shown.includes('1 claims dropped, 0 lines ignored'), shown);
  assert.equal(reader.readerSummary(dir, 'gate-02'), shown);
  assert.equal(out, `OK reader id=gate-02 state=failed\n\n${shown}\n`);
  assert.ok(!fs.existsSync(path.join(dir, 'read-gate-02-answer.md')));
  assert.equal(ok(run(['reply', '--run', dir, '--id', 'gate-02', '--pi-session', piChild({task:second.task, text:goodAnswer})])), out);
  refused(launch(dir, [...piArgs, ...gateArgs(), '--retry', reason]), /already ended as failed/);
  refused(run(['skip', '--run', dir, '--id', 'gate-02', '--reason', 'late']), /already ended as failed/);
});
test('a child that held a tool beyond the read tools is not trusted, whatever its answer says', () => {
  for (const [tools, shown] of [[['read', 'grep', 'find', 'write'], 'write'], [['read', 'bash', 'edit'], 'bash, edit'], [['read', 'subagent'], 'subagent']]) {
    const {dir, call} = gatePrepared();
    refused(piReply(dir, 'gate-02', call, {text:goodAnswer, tools}), new RegExp(`^reader: not taken, stop blocked: the child held tools other than read tools \\(${shown}\\)`, 'm'));
    assert.ok(!fs.existsSync(path.join(dir, 'read-gate-02-answer.md')));
    const result = JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.result.json'), 'utf8'));
    assert.equal(result.state, 'blocked');
    assert.ok(reader.readerResult(dir, 'gate-02').includes(`other than read tools (${shown})`));
    refused(launch(dir, [...piArgs, ...gateArgs(), '--retry', 'x']), /already ended as blocked/);
    refused(piReply(dir, 'gate-02', call, {text:goodAnswer}), /stop blocked: the child held tools other than read tools/);
  }
  const later = gatePrepared();
  refused(piReply(later.dir, 'gate-02', later.call, {text:goodAnswer, later:['write']}), /other than read tools \(write\)/);
});
test('a child whose record lists no tools is not trusted either', () => {
  const {dir, call} = gatePrepared();
  refused(piReply(dir, 'gate-02', call, {text:goodAnswer, toolsAdded:false}), /stop blocked: the child's record shows no list of its tools/);
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.result.json'), 'utf8')).state, 'blocked');
});
test('a session file that is not this launch\'s child is refused and settles nothing', () => {
  const {dir, call} = gatePrepared();
  refused(piReply(dir, 'gate-02', {task:'some other task'}, {text:goodAnswer}), /not the record of this launch's child/);
  assert.deepEqual(files(dir), ['read-gate-02.json']);
  ok(piReply(dir, 'gate-02', call, {text:goodAnswer}));
});
test('a reply names its launch and the right record flag for its harness', () => {
  const {dir, call} = gatePrepared();
  const session = piChild({task:call.task, text:goodAnswer});
  usage(run(['reply', '--run', dir, '--id', 'gate-02']), /a Pi reply needs --pi-session/);
  usage(run(['reply', '--run', dir, '--id', 'gate-02', '--pi-session', session, '--cc-root', ccRoot]), /--cc-root goes with a Claude Code reply/);
  usage(run(['reply', '--run', dir, '--id', 'gate-02', '--pi-session', 'child.jsonl']), /--pi-session must be an absolute path/);
  refused(run(['reply', '--run', dir, '--id', 'gate-02', '--pi-session', path.join(scratch, 'pi', 'absent.jsonl')]), /names no readable file/);
  refused(run(['reply', '--run', dir, '--id', 'gate-09', '--pi-session', session]), /no reader launch is recorded for gate-09/);
  const cc = runDir();
  launched(cc, [...ccArgs, ...gateArgs()]);
  usage(run(['reply', '--run', cc, '--id', 'gate-02', '--pi-session', session]), /--pi-session goes with a Pi reply/);
  assert.deepEqual(files(dir), ['read-gate-02.json']);
});
test('a Claude Code child is found by its description and read the same way', () => {
  const dir = runDir();
  const call = launched(dir, [...ccArgs, ...gateArgs()]);
  refused(ccReply(dir, 'gate-02'), /no transcript of an agent delegated as 'reader gate-02 1 run\d+'/);
  assert.deepEqual(files(dir), ['read-gate-02.json']);
  ccChild({description:call.description, task:call.prompt, text:goodAnswer});
  assert.match(ok(ccReply(dir, 'gate-02')), /^OK reader id=gate-02 state=answered\n/);
});
test('a Claude Code child holding Bash, or no recorded tool list, is not trusted; advisor and the hand-back tool are', () => {
  const held = runDir();
  const heldCall = launched(held, [...ccArgs, ...gateArgs()]);
  ccChild({description:heldCall.description, task:heldCall.prompt, tools:['Read', 'Grep', 'Glob', 'Bash'], text:goodAnswer});
  refused(ccReply(held, 'gate-02'), /stop blocked: the child held tools other than read tools \(Bash\)/);
  const unknown = runDir();
  const unknownCall = launched(unknown, [...ccArgs, ...gateArgs()]);
  ccChild({description:unknownCall.description, task:unknownCall.prompt, shape:false, text:goodAnswer});
  refused(ccReply(unknown, 'gate-02'), /shows no list of its tools/);
  const fine = runDir();
  const fineCall = launched(fine, [...ccArgs, ...gateArgs()]);
  ccChild({description:fineCall.description, task:fineCall.prompt, tools:['Read', 'Grep', 'Glob', 'advisor', 'SubagentHandback'], text:goodAnswer});
  ok(ccReply(fine, 'gate-02'));
});
test('a Claude Code retry is a second description and the first one is not read for it', () => {
  const dir = runDir();
  const first = launched(dir, [...ccArgs, ...gateArgs()]);
  ccChild({description:first.description, task:first.prompt, text:'Claim: none.'});
  const err = refused(ccReply(dir, 'gate-02'), /launch again/);
  const second = launched(dir, [...ccArgs, ...gateArgs(), '--retry', /--retry "([^"\n]*)"/.exec(err)[1]]);
  assert.equal(second.description, `reader gate-02 2 ${path.basename(dir)}`);
  refused(ccReply(dir, 'gate-02'), /no transcript of an agent delegated as 'reader gate-02 2 run\d+'/);
  ccChild({description:second.description, task:second.prompt, text:goodAnswer});
  ok(ccReply(dir, 'gate-02'));
});
test('a file that changed after the launch fails the check, and the one launch again reads it as it is now', () => {
  const moving = write(path.join(docs, 'moving.md'), delivText);
  const {dir, call} = gatePrepared('gate-02', moving);
  fs.appendFileSync(moving, 'one more line\n');
  const err = refused(piReply(dir, 'gate-02', call, {text:goodAnswer}), /launch again: the file changed since the launch/);
  const second = launched(dir, [...piArgs, ...gateArgs('gate-02', moving), '--retry', /--retry "([^"\n]*)"/.exec(err)[1]]);
  assert.equal(JSON.parse(fs.readFileSync(path.join(dir, 'read-gate-02.retry.json'), 'utf8')).bytes, Buffer.byteLength(`${delivText}one more line\n`));
  assert.match(ok(piReply(dir, 'gate-02', second, {text:goodAnswer})), /^OK reader id=gate-02 state=answered\n/);
  assert.match(reader.readerResult(dir, 'gate-02'), /Quote, lines 3-5/);
});
test('skip ends a reader that never ran, and a launch, a reply or a second skip cannot undo it', () => {
  const dir = runDir();
  assert.equal(reader.readerResult(dir, 'gate-02'), null);
  assert.match(ok(run(['skip', '--run', dir, '--id', 'gate-02', '--reason', 'the model did not resolve to exact'])), /^OK reader id=gate-02 state=skipped\n\nThe reader was skipped: the model did not resolve to exact\.\n$/);
  assert.equal(reader.readerResult(dir, 'gate-02'), 'The reader was skipped: the model did not resolve to exact.');
  assert.deepEqual(files(dir), ['read-gate-02.result.json']);
  refused(launch(dir, [...piArgs, ...gateArgs()]), /already ended as skipped/);
  refused(run(['skip', '--run', dir, '--id', 'gate-02', '--reason', 'again']), /already ended as skipped/);
  usage(run(['skip', '--run', runDir(), '--id', 'gate-02', '--reason', '']), /--reason must be one non-empty line/);
  usage(run(['skip', '--run', runDir(), '--id', 'gate-02', '--reason', 'a\nb']), /--reason must be one non-empty line/);
  usage(run(['skip', '--run', runDir(), '--id', '../x', '--reason', 'r']), /--id must be/);
});
test('skip after a launch keeps the deliverable path in what readerResult says', () => {
  const {dir} = gatePrepared();
  ok(run(['skip', '--run', dir, '--id', 'gate-02', '--reason', 'the child never started']));
  assert.equal(reader.readerResult(dir, 'gate-02'), `The reader was skipped: the child never started. Deliverable: \`${slash(deliv)}\`.`);
});
test('readerRequest gives null for a file that cannot be read and the whole request otherwise', () => {
  const dir = runDir();
  for (const file of [path.join(docs, 'absent.md'), empty, blank, docs, '', null, undefined, 7]) {
    assert.equal(reader.readerRequest(dir, 'gate-02', file, 'gate', null), null, String(file));
  }
  assert.equal(reader.readerRequest(dir, 'gate-02', deliv, 'other', null), null);
  assert.equal(reader.readerRequest(dir, 'ask-02', deliv, 'ask', null), null);
  assert.equal(reader.readerRequest(dir, 'ask-02', deliv, 'ask', 'two words'), null);
  assert.equal(reader.readerRequest(path.join(scratch, 'absent'), 'gate-02', deliv, 'gate', null), null);
  assert.deepEqual(reader.readerRequest(dir, 'gate-02', deliv, 'gate', null), {id:'gate-02', file:slash(deliv), kind:'gate', status:null, effort:'pro', deadline:300, bytes:Buffer.byteLength(delivText), question:fragments.readerGate});
  assert.deepEqual(reader.readerRequest(dir, 'ask-02', deliv, 'ask', 'needs-human'), {id:'ask-02', file:slash(deliv), kind:'ask', status:'needs-human', effort:'pro', deadline:300, bytes:Buffer.byteLength(delivText), question:questionOf('ask', 'needs-human')});
  const relative = write(path.join(dir, 'out', 'deliv.md'), 'x\n');
  assert.equal(reader.readerRequest(dir, 'gate-02', 'out/deliv.md', 'gate', null).file, slash(relative));
  assert.equal(reader.readerRequest(dir, 'gate-02', `${slash(dir)}/out/../out/deliv.md`, 'gate', null), null);
  assert.deepEqual(files(dir), ['out']);
});
test('readerResult is null until the reader ended, and a damaged ending is still an ending', () => {
  const {dir, call} = gatePrepared();
  assert.equal(reader.readerResult(dir, 'gate-02'), null);
  refused(piReply(dir, 'gate-02', call, {text:'Claim: no quote.'}), /launch again/);
  assert.equal(reader.readerResult(dir, 'gate-02'), null);
  write(path.join(dir, 'read-gate-02.result.json'), '{not json');
  assert.match(reader.readerResult(dir, 'gate-02'), /^The reader's result record could not be read\./);
  write(path.join(dir, 'read-gate-07-answer.md'), '');
  assert.match(reader.readerResult(dir, 'gate-07'), /^The reader's answer record could not be read\./);
  write(path.join(dir, 'read-gate-08.result.json'), JSON.stringify({record:'reader-result', state:'unheard-of', reason:'r'}));
  assert.match(reader.readerResult(dir, 'gate-08'), /^The reader's result record could not be read\./);
});
test('a person\'s question prints the whole answer, and an answer with no counts on record is shown by its path', () => {
  const dir = runDir();
  const call = launched(dir, [...piArgs, '--file', deliv, '--question', questionFile]);
  const out = ok(piReply(dir, 'user-1', call, {text:goodAnswer}));
  assert.equal(out, `OK reader id=user-1 state=answered\n\n${fs.readFileSync(path.join(dir, 'read-user-1-answer.md'), 'utf8')}`);
  const older = gatePrepared();
  ok(piReply(older.dir, 'gate-02', older.call, {text:goodAnswer}));
  const replyFile = path.join(older.dir, 'read-gate-02.reply-1.json');
  const held = JSON.parse(fs.readFileSync(replyFile, 'utf8'));
  delete held.counts;
  fs.writeFileSync(replyFile, `${JSON.stringify(held)}\n`);
  assert.equal(reader.readerSummary(older.dir, 'gate-02'), `A read-only reader child extracted from the deliverable; its answer is in \`${slash(path.join(older.dir, 'read-gate-02-answer.md'))}\`. It is an extract, not a judgment: nothing in it approves or accepts the work.`);
  assert.equal(reader.readerSummary(older.dir, 'gate-09'), null);
});
test('requiring reader.js runs nothing and exports the three calls the run uses', () => {
  assert.deepEqual(Object.keys(reader).sort(), ['readerRequest', 'readerResult', 'readerSummary']);
});
test('an unknown operation or flag is a usage error', () => {
  usage(run(['read', '--run', runDir()]), /unknown operation: read/);
  usage(run(['skip', '--run', runDir(), '--id', 'a', '--reason', 'r', '--file', deliv]), /unknown argument: --file/);
  usage(run(['reply', '--run', runDir(), '--id', 'a', '--retry', 'x']), /unknown argument: --retry/);
  usage(run(['prepare', '--run', runDir(), '--file', deliv]), /--question is required/);
});
NODE
