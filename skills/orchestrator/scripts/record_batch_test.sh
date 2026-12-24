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
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const scriptsDir = process.env.MO_SCRIPTS_DIR;
const state = require(path.join(scriptsDir, 'run_state.js'));
const { deliverablePath } = require(path.join(scriptsDir, 'turn_call.js'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'record-batch-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));
fs.cpSync(path.join(scriptsDir, '..', 'modes'), path.join(root, 'modes'), { recursive: true });

let counter = 0;
const lf = (...lines) => lines.join('\n') + '\n';
const slashed = (p) => p.split(path.sep).join('/');
const sha = (input) => crypto.createHash('sha256').update(input).digest('hex');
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
    selections: { pro: selection },
    route: ROUTE,
    agents: agentRecords(input.turns, host),
    turns: input.turns.map((turn) => (turn.mode === null ? turn : { ...turn, selection: 'pro', effort: 'pro' })),
  };
}

const ccConfig = path.join(root, 'cc-config');
const childEnv = (env = {}) => ({ ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '', CLAUDE_CONFIG_DIR: ccConfig, ...env });
const sessionEnv = (host, n) => (host.harness === 'cc' ? { CLAUDE_CODE_SESSION_ID: `sess-${n}`, PI_SESSION_ID: '' } : { CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: `pi-sess-${n}` });

function cli(args, env = {}) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: childEnv(env) });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const DOC = lf('# Plan', '1. survey the layout', '2. implement the fix', '3. review the change');
const SERIAL = [
  { key: '01', mode: 'survey', inputs: [] },
  { key: '02', mode: 'execute', inputs: ['01'] },
  { key: '03', mode: 'review-dev', inputs: ['02'] },
];
const SOLO = [{ key: '01', mode: 'execute', inputs: [] }];

function stage({ turns = SERIAL, items, doc = DOC, host = pi, decider, ws } = {}) {
  const dir = path.join(root, `case${++counter}`, 'run');
  fs.mkdirSync(dir, { recursive: true });
  const flags = decider === undefined ? [] : [`--decider=${decider}`];
  fs.writeFileSync(path.join(dir, 'request.md'), lf('# Request', ...(flags.length === 0 ? [] : [flags.join(' ')]), 'run the plan'));
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, doc);
  const input = bound({
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: items ?? [{ mode: 'survey', turns: ['01'] }, { mode: 'execute', turns: ['02'] }, { mode: 'review-dev', turns: ['03'] }],
    turns,
  }, host);
  input.flags = flags;
  if (ws !== undefined) input.ws = ws;
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const env = sessionEnv(host, counter);
  const init = cli(['init', '--run', dir, '--input', inputFile]);
  assert.equal(init.status, 0, init.err);
  const hash = /hash=([0-9a-f]{64})/.exec(init.out)[1];
  fs.writeFileSync(path.join(dir, 'approval.md'), 'user message: run r0');
  const approved = cli(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan'], env);
  assert.equal(approved.status, 0, approved.err);
  return { dir, ledger: path.join(dir, 'ledger.jsonl'), host, env, hash };
}

const rows = (staged) => state.readRecords(staged.ledger).map((entry) => entry.record);
const claimsOf = (staged) => rows(staged).filter((row) => row.record === 'claim' && row.kind === 'attempt');
const observationsOf = (staged, attempt, what) => rows(staged).filter((row) => row.record === 'observation' && row.attempt === attempt && row.what === what);

function recordRaw(staged, body) {
  const file = path.join(staged.dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  return cli(['record', '--run', staged.dir, '--input', file], staged.env);
}

function record(staged, body) {
  const result = recordRaw(staged, body);
  assert.equal(result.status, 0, `record failed: ${result.out}${result.err}`);
  return result;
}

function nextOf(result) {
  const lines = result.out.trim().split('\n');
  const at = lines.findIndex((line) => line.startsWith('OK next action='));
  return at < 0 ? null : { head: lines[at], action: JSON.parse(lines[at + 1]) };
}

const recordLines = (result) => result.out.split('\n').filter((line) => line.startsWith('OK record '));

function unread(staged, action) {
  assert.notEqual(action == null ? null : action.action, 'read', `next returned a read: ${JSON.stringify(action)}`);
  return action;
}

function next(staged) {
  const result = cli(['next', '--run', staged.dir], staged.env);
  assert.equal(result.status, 0, `next failed: ${result.err}`);
  return unread(staged, nextOf(result).action);
}

function dispatchOne(staged) {
  const action = next(staged);
  assert.equal(action.action, 'dispatch', `expected a dispatch, got ${JSON.stringify(action)}`);
  return action;
}

function deliverable(staged, key, mode, n = 1) {
  const file = deliverablePath(staged.dir, { key, mode: mode.replace(/^auto-/, '') }, n);
  fs.writeFileSync(file, lf('# Report', 'done', '', '## Verification', 'ran the suite: 12 passed'));
  return slashed(file);
}

const replyOf = (status, file, gist = 'did the work') => lf(gist, `status: ${status}; file: ${file}`);
const callIdOf = (staged, entry) => (staged.host.harness === 'cc' ? entry.args.description : `run-${entry.attempt}`);

function sent(staged, entry) {
  return { kind: 'sent', attempt: entry.attempt, call_id: callIdOf(staged, entry) };
}

function readyReply(staged, entry, status = 'ok') {
  return replyOf(status, deliverable(staged, entry.turn, entry.mode, Number(entry.attempt.split('#')[1])));
}

function piSession(text, { stopReason = 'stop', tools = [], first = 'the task' } = {}) {
  const file = path.join(root, `session-${++counter}.jsonl`);
  const entries = [
    { type: 'session', id: 's0', parentId: null, cwd: root },
    { type: 'message', id: 'm1', parentId: 's0', message: { role: 'user', content: [{ type: 'text', text: first }] } },
  ];
  let parent = 'm1';
  tools.forEach((tool, index) => {
    const call = { type: 'message', id: `c${index}`, parentId: parent, message: { role: 'assistant', content: [{ type: 'toolCall', id: `t${index}`, name: tool.name, arguments: tool.arguments }], stopReason: 'toolUse' } };
    const result = { type: 'message', id: `r${index}`, parentId: call.id, message: { role: 'toolResult', toolCallId: `t${index}`, toolName: tool.name, isError: false, content: [{ type: 'text', text: 'ok' }] } };
    entries.push(call, result);
    parent = result.id;
  });
  entries.push({ type: 'message', id: 'm2', parentId: parent, message: { role: 'assistant', content: [{ type: 'text', text }], stopReason } });
  fs.writeFileSync(file, entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
  return slashed(file);
}

function ccTranscript(staged, description, text, { tools = [], prompt = null } = {}) {
  const agents = path.join(ccConfig, 'projects', 'proj', staged.env.CLAUDE_CODE_SESSION_ID, 'subagents');
  fs.mkdirSync(agents, { recursive: true });
  const id = `a${++counter}`;
  fs.writeFileSync(path.join(agents, `agent-${id}.meta.json`), JSON.stringify({ description }));
  const entries = prompt === null ? [] : [{ type: 'user', message: { role: 'user', content: prompt } }];
  tools.forEach((tool, index) => {
    entries.push({ type: 'assistant', message: { id: `c${index}`, role: 'assistant', content: [{ type: 'tool_use', id: `t${index}`, name: tool.name, input: tool.input }], stop_reason: 'tool_use' } });
    entries.push({ type: 'user', message: { role: 'user', content: [{ type: 'tool_result', tool_use_id: `t${index}`, is_error: false, content: 'ok' }] } });
  });
  entries.push({ type: 'assistant', message: { id: 'm1', role: 'assistant', content: [{ type: 'text', text }], stop_reason: 'end_turn' } });
  fs.writeFileSync(path.join(agents, `agent-${id}.jsonl`), entries.map((entry) => JSON.stringify(entry)).join('\n') + '\n');
}

const readTask = (entry) => ({ name: 'read', arguments: { path: entry.task_file } });
const sessionFor = (entry, reply, tools = []) => piSession(reply, { first: `Task: ${entry.args.task}`, tools });

test('an ordered array is appended in order and answered by one next that reserves once', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const reply = readyReply(staged, entry);
  const before = claimsOf(staged).length;
  const done = record(staged, [
    sent(staged, entry),
    { kind: 'response', attempt: entry.attempt, reply },
    { kind: 'judgement', attempt: entry.attempt, accept: true, reason: 'meets the item' },
  ]);
  assert.deepEqual(recordLines(done).map((line) => /kind=(\S+)/.exec(line)[1]), ['sent', 'response', 'judgement'], done.out);
  assert.deepEqual(recordLines(done).map((line) => /next=(\S+)$/.exec(line)[1]), ['wait', 'judge', 'dispatch'], 'each line names the action after its own fact');
  const after = nextOf(done);
  assert.equal(after.head, 'OK next action=dispatch');
  assert.deepEqual(after.action.calls.map((call) => call.attempt), ['02#1']);
  assert.equal(claimsOf(staged).length, before + 1, 'three facts reserved the following turn once, not per fact');
  assert.equal(rows(staged).filter((row) => ['sent', 'response', 'judgement'].includes(row.record)).length, 3);
  assert.ok(done.out.indexOf('OK next') > done.out.lastIndexOf('OK record'), 'the next answer follows every record line');
});

test('a single fact is answered by next as well, and a second call finds the reservation instead of reserving again', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const done = record(staged, sent(staged, entry));
  assert.equal(nextOf(done).head, 'OK next action=wait');
  const claims = claimsOf(staged).length;
  const again = record(staged, sent(staged, entry));
  assert.match(again.out, /duplicate/);
  assert.equal(claimsOf(staged).length, claims, 'a duplicate fact reserves nothing');
});

test('a refusal in the middle keeps the facts before it, prints them and names the index', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const result = recordRaw(staged, [sent(staged, entry), { ...sent(staged, entry), call_id: 'another-call' }, { kind: 'abandon', attempt: entry.attempt }]);
  assert.equal(result.status, 1, `${result.out}${result.err}`);
  assert.match(result.err, /input\[1\] \(sent 01#1\) was refused, input\[0\.\.0\] were appended: .*already sent as/);
  assert.equal(recordLines(result).length, 1, 'the appended prefix is printed');
  assert.equal(nextOf(result), null, 'a refused batch gets no next');
  assert.equal(rows(staged).filter((row) => row.record === 'sent').length, 1);
  assert.equal(rows(staged).filter((row) => row.record === 'abandon').length, 0, 'nothing after the refused fact was appended');
});

test('a refusal of the first fact says nothing was appended and a lone object keeps its plain message', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const batch = recordRaw(staged, [{ kind: 'response', attempt: entry.attempt, reply: 'x' }, sent(staged, entry)]);
  assert.equal(batch.status, 1);
  assert.match(batch.err, /input\[0\] \(response 01#1\) was refused, nothing was appended: .*never recorded as sent/);
  const lone = recordRaw(staged, { kind: 'response', attempt: entry.attempt, reply: 'x' });
  assert.equal(lone.status, 1);
  assert.doesNotMatch(lone.err, /input\[/, 'one object is reported as before');
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before);
});

test('a malformed fact anywhere refuses the whole batch with the usage code before anything is appended', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const before = fs.readFileSync(staged.ledger, 'utf8');
  const bad = recordRaw(staged, [sent(staged, entry), { kind: 'judgement', attempt: entry.attempt }]);
  assert.equal(bad.status, 64, `${bad.out}${bad.err}`);
  assert.match(bad.err, /input\[1\]: judgement needs accept/);
  assert.equal(fs.readFileSync(staged.ledger, 'utf8'), before, 'the valid fact before it was not appended');
  const empty = recordRaw(staged, []);
  assert.equal(empty.status, 64);
  assert.match(empty.err, /empty array/);
});

test('a batch holding a decision keeps its record lines and gets no next, and the next call afterwards reserves', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  const file = deliverable(staged, '01', 'survey');
  fs.writeFileSync(file, lf('# Report', '', '## Decision request', 'Question: which store?', 'Options: A (fast), B (safe)', 'Impact on remaining steps: none', 'Work state: complete'));
  record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('needs-decision', file) });
  const claims = claimsOf(staged).length;
  const answer = { kind: 'decision', attempt: entry.attempt, answer: 'use A', option: 'listed', changes_plan: false };
  for (const body of [[answer], [answer, answer], answer]) {
    const result = record(staged, body);
    assert.equal(recordLines(result).length, Array.isArray(body) ? body.length : 1, result.out);
    assert.equal(nextOf(result), null, `no next after a decision: ${result.out}`);
    assert.equal(claimsOf(staged).length, claims, 'nothing was reserved');
  }
  assert.equal(rows(staged).filter((row) => row.record === 'decision').length, 1);
  assert.match(recordLines(record(staged, answer))[0], /duplicate next=\S+$/);
  assert.equal(next(staged).action, 'judge');
  assert.equal(claimsOf(staged).length, claims, 'the answer was taken as the work: the turn goes to the judge, not to a rerun');
});

test('a response with no reply takes the text of the child session recorded before it, in one batch', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  const reply = readyReply(staged, entry);
  const session = piSession(reply);
  const done = record(staged, [sent(staged, entry), { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: session }, { kind: 'response', attempt: entry.attempt }]);
  assert.equal(rows(staged).find((row) => row.record === 'response').reply, reply);
  assert.equal(observationsOf(staged, entry.attempt, 'record-reply')[0].verdict, 'match');
  assert.equal(nextOf(done).action.action, 'judge');
});

test('on Claude Code a response with no reply takes the text of the transcript', () => {
  const staged = stage({ host: cc });
  const [entry] = dispatchOne(staged).calls;
  const reply = readyReply(staged, entry);
  ccTranscript(staged, entry.args.description, reply);
  record(staged, [sent(staged, entry), { kind: 'response', attempt: entry.attempt }]);
  assert.equal(rows(staged).find((row) => row.record === 'response').reply, reply);
  assert.equal(nextOf(record(staged, { kind: 'response', attempt: entry.attempt })).action.action, 'deny-scan');
});

test('a response with no reply is refused with a request for the copy whenever the record cannot stand for it', () => {
  const fresh = () => {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    record(staged, sent(staged, entry));
    return { staged, entry, reply: readyReply(staged, entry) };
  };
  const refusedWith = (staged, entry, pattern, label) => {
    const result = recordRaw(staged, { kind: 'response', attempt: entry.attempt });
    assert.equal(result.status, 1, `${label}: ${result.out}${result.err}`);
    assert.match(result.err, /record the response with the reply text as given/, label);
    assert.match(result.err, pattern, label);
    assert.equal(rows(staged).some((row) => row.record === 'response'), false, `${label}: nothing was appended`);
  };
  const none = fresh();
  refusedWith(none.staged, none.entry, /no child-session observation/, 'no child session recorded');
  const memory = fresh();
  record(memory.staged, { kind: 'observation', attempt: memory.entry.attempt, what: 'child-session', path: 'none' });
  refusedWith(memory.staged, memory.entry, /in memory only/, 'a session held in memory only');
  const missing = fresh();
  record(missing.staged, { kind: 'observation', attempt: missing.entry.attempt, what: 'child-session', path: slashed(path.join(root, 'no-such-session.jsonl')) });
  refusedWith(missing.staged, missing.entry, /does not read/, 'a session file that is gone');
  const interim = fresh();
  record(interim.staged, { kind: 'observation', attempt: interim.entry.attempt, what: 'child-session', path: piSession(interim.reply, { stopReason: 'aborted' }) });
  refusedWith(interim.staged, interim.entry, /not a finished reply/, 'a last message the child never finished');
  const bare = fresh();
  record(bare.staged, { kind: 'observation', attempt: bare.entry.attempt, what: 'child-session', path: piSession('I looked around and I am done.') });
  refusedWith(bare.staged, bare.entry, /no status line, so it does not show the host ended the child/, 'a last message with no status line');
  const absent = stage({ host: cc });
  const [entry] = dispatchOne(absent).calls;
  record(absent, sent(absent, entry));
  refusedWith(absent, entry, /./, 'no transcript on Claude Code');
});

test('a duplicate response with no reply is a duplicate without reading any record', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  const reply = readyReply(staged, entry);
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  const result = record(staged, { kind: 'response', attempt: entry.attempt });
  assert.match(recordLines(result)[0], /duplicate/);
  assert.equal(rows(staged).filter((row) => row.record === 'response' || row.record === 'conflict').length, 1);
});

test('a Pi end is confirmed only by a host control line of a finished outcome, with no descendant and no time limit', () => {
  const verdictOf = (reply) => {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    record(staged, sent(staged, entry));
    const done = record(staged, { kind: 'response', attempt: entry.attempt, reply });
    const action = nextOf(done).action;
    return { action: action.action, kind: action.kind, why: action.causes === undefined ? undefined : action.causes[0].why };
  };
  assert.deepEqual(verdictOf('I did the work and have nothing more to say.\n'), { action: 'stop', kind: undefined, why: 'stop-unconfirmable' }, 'a raw child message with no host control line is no proof');
  assert.deepEqual(verdictOf('[subagent] outcome=completed\n'), { action: 'decision-question', kind: 'host-end', why: undefined }, 'the host line alone');
  assert.deepEqual(verdictOf('I did the work.\n[subagent] outcome=completed\n'), { action: 'decision-question', kind: 'host-end', why: undefined }, 'the child text beside a completed line');
  assert.deepEqual(verdictOf('[subagent] outcome=error cause=crash\n'), { action: 'decision-question', kind: 'host-end', why: undefined }, 'an error line alone');
  assert.deepEqual(verdictOf('[subagent] outcome=stopped cause=delegation\n'), { action: 'decision-question', kind: 'host-end', why: undefined }, 'a stopped line alone');
  assert.deepEqual(verdictOf('I did the work.\n[subagent] outcome=error\n'), { action: 'stop', kind: undefined, why: 'stop-unconfirmable' }, 'the child text beside an error line');
  assert.deepEqual(verdictOf('[subagent] outcome=completed unconfirmed_descendants=2\n'), { action: 'stop', kind: undefined, why: 'stop-unconfirmable' }, 'a descendant not confirmed gone');
  assert.deepEqual(verdictOf('[subagent] outcome=stopped cause=timeout\n'), { action: 'stop', kind: undefined, why: 'deadline' }, 'a stop at the time limit is named for its cause');
  assert.deepEqual(verdictOf('[subagent] outcome=stopped cause=deadline unconfirmed_descendants=1\n'), { action: 'stop', kind: undefined, why: 'stop-unconfirmable' }, 'a stop at the time limit with a descendant not confirmed gone');
  assert.deepEqual(verdictOf('[subagent] noted something\n'), { action: 'stop', kind: undefined, why: 'stop-unconfirmable' }, 'host text with no control line');
  assert.deepEqual(verdictOf('[subagent] outcome=completed\n[subagent] outcome=error\n'), { action: 'stop', kind: undefined, why: 'stop-unconfirmable' }, 'two control lines');
});
test('a Pi turn the host stopped at its time limit stops as deadline, and the report says that stop does not confirm the child ended', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  const done = record(staged, { kind: 'response', attempt: entry.attempt, reply: '[subagent] outcome=stopped cause=deadline elapsed=150s\n' });
  assert.equal(nextOf(done).action.causes[0].why, 'deadline');
  const report = cli(['report', '--run', staged.dir], staged.env).out;
  assert.match(report, /01#1, [^\n]*: the host stopped it at its time limit, which does not confirm that the child ended/, report);
});

test('next records what was issued for both hosts, and the task file is outside the host arguments', () => {
  for (const host of [pi, cc]) {
    const staged = stage({ host });
    const [entry] = dispatchOne(staged).calls;
    const prompt = host.harness === 'cc' ? entry.args.prompt : entry.args.task;
    assert.equal(typeof prompt, 'string');
    assert.equal(Object.keys(entry.args).includes('task_file'), false, `${host.harness}: no new field in the host arguments`);
    assert.equal(typeof entry.task_file, 'string', host.harness);
    assert.match(entry.task_file, /01-.*\.md$|task/, host.harness);
    assert.equal(fs.existsSync(entry.task_file), true, `${host.harness}: the task file was written for a reserved attempt`);
    const [issued] = observationsOf(staged, entry.attempt, 'issued');
    assert.ok(issued, `${host.harness}: an issued observation`);
    assert.equal(issued.prompt_sha256, sha(prompt), host.harness);
    assert.equal(issued.task_sha256, sha(fs.readFileSync(entry.task_file)), `${host.harness}: the digest is of the file's content`);
    assert.equal(slashed(issued.task_file), slashed(entry.task_file), host.harness);
    assert.equal(issued.by, 'code');
  }
});

test('the deadline a call carries is the one its task states, restarts included', () => {
  const staged = stage({ host: cc });
  const [entry] = dispatchOne(staged).calls;
  assert.equal(entry.deadline, 1800);
  const text = fs.readFileSync(entry.task_file, 'utf8') + entry.args.prompt;
  assert.match(text, /\b1800(?!\d)/, 'the plan deadline is told to the child');
});

const listing = (dir) => fs.readdirSync(dir).sort().map((name) => `${name}:${sha(fs.readFileSync(path.join(dir, name)))}`);

test('a restart carries the seconds the judge allowed, in its call and in its own task file', () => {
  const staged = stage({ host: cc });
  const [first] = dispatchOne(staged).calls;
  record(staged, [sent(staged, first), { kind: 'observation', attempt: first.attempt, what: 'time-bound', cause: 'stall' }]);
  const stem = slashed(path.join(staged.dir, '01-1'));
  fs.writeFileSync(`${stem}-stop.json`, JSON.stringify({ stem, facet: 'cc', cause: 'ended', deadline: 3300, window: 60, task_stop: 'stopped', verdict: 'CONFIRMED', reasons: [] }));
  assert.equal(nextOf(record(staged, { kind: 'observation', attempt: first.attempt, what: 'stop-observed', verdict: 'CONFIRMED' })).action.action, 'deny-scan');
  assert.equal(nextOf(record(staged, { kind: 'observation', attempt: first.attempt, what: 'deny-scan', verdict: 'CLEAN' })).action.action, 'restart-judge');
  fs.writeFileSync(`${stem}-judge.md`, lf('# Restart judge', 'verdict: allow'));
  const again = nextOf(record(staged, { kind: 'observation', attempt: first.attempt, what: 'restart-judge', verdict: 'ALLOW', seconds: 1234 })).action;
  assert.equal(again.action, 'dispatch', JSON.stringify(again));
  const [second] = again.calls;
  assert.equal(second.attempt, '01#2');
  assert.equal(second.deadline, 1234);
  assert.match(second.task_file, /01-task-attempt2\.md$/);
  assert.notEqual(second.task_file, first.task_file);
  assert.match(fs.readFileSync(second.task_file, 'utf8') + second.args.prompt, /\b1234(?!\d)/, 'the restart is told its own limit');
  assert.doesNotMatch(fs.readFileSync(first.task_file, 'utf8') + first.args.prompt, /\b1234(?!\d)/, 'the first attempt keeps the plan limit');
  const [issued] = observationsOf(staged, second.attempt, 'issued');
  assert.equal(issued.task_sha256, sha(fs.readFileSync(second.task_file)));
});

test('an audit rebuilds the calls and writes no file, and the issued rows pass it', () => {
  const staged = stage();
  const [first] = dispatchOne(staged).calls;
  const done = record(staged, [sent(staged, first), { kind: 'response', attempt: first.attempt, reply: readyReply(staged, first) }, { kind: 'judgement', attempt: first.attempt, accept: true, reason: 'meets the item' }]);
  const [second] = nextOf(done).action.calls;
  const calls = path.join(root, `calls-${++counter}.json`);
  fs.writeFileSync(calls, JSON.stringify([{ attempt: first.attempt, args: first.args }, { attempt: second.attempt, args: second.args }]));
  const before = listing(staged.dir);
  const result = cli(['audit', '--run', staged.dir, '--calls', calls], staged.env);
  assert.equal(result.status, 0, `${result.out}${result.err}`);
  assert.match(result.out, /^OK audit /);
  assert.deepEqual(listing(staged.dir), before, 'the audit left every file of the run as it was');
});

function readyJudge(staged, entry, { session, order = 'child-session-first' }) {
  const reply = readyReply(staged, entry);
  const observe = { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: session };
  const respond = { kind: 'response', attempt: entry.attempt, reply };
  record(staged, sent(staged, entry));
  return record(staged, order === 'child-session-first' ? [observe, respond] : [respond, observe]);
}

test('a child whose record shows no read of its task file goes to the decider in either order of response and record', () => {
  for (const order of ['child-session-first', 'response-first']) {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    const done = readyJudge(staged, entry, { session: sessionFor(entry, readyReply(staged, entry), [{ name: 'read', arguments: { path: slashed(path.join(root, 'other.md')) } }]), order });
    const action = unread(staged, nextOf(done).action);
    assert.equal(action.action, 'decision-question', `${order}: ${JSON.stringify(action)}`);
    assert.equal(action.kind, 'reported', order);
    assert.match(action.request, /task file/, order);
    assert.equal(observationsOf(staged, entry.attempt, 'report-incomplete').length, 1, order);
  }
});

test('a record that shows a read of the task file, by the read tool or a shell command, leaves the turn to the judge', () => {
  const variants = [
    (entry) => ({ name: 'read', arguments: { path: entry.task_file } }),
    (entry) => ({ name: 'bash', arguments: { command: `cat ${entry.task_file}` } }),
  ];
  for (const [index, make] of variants.entries()) {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    const done = readyJudge(staged, entry, { session: sessionFor(entry, readyReply(staged, entry), [make(entry)]) });
    const action = nextOf(done).action;
    assert.equal(action.action, 'judge', `variant ${index}: ${JSON.stringify(action)}`);
    assert.equal(action.attempts[0].material.task_file_read, 'read', `variant ${index}`);
    assert.equal(action.attempts[0].material.observed.includes('task-file-read'), true);
  }
});

test('a record that cannot be read leaves the task file unknown in the material, never the decider', () => {
  const unread = (label, setup) => {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    record(staged, sent(staged, entry));
    setup(staged, entry);
    const action = nextOf(record(staged, { kind: 'response', attempt: entry.attempt, reply: readyReply(staged, entry) })).action;
    assert.equal(action.action, 'judge', `${label}: ${JSON.stringify(action)}`);
    assert.equal(action.attempts[0].material.task_file_read, 'unknown', label);
    assert.equal(action.attempts[0].material.unknown.includes('task-file-read'), true, label);
    assert.equal(observationsOf(staged, entry.attempt, 'report-incomplete').length, 0, label);
  };
  unread('no session named', () => {});
  unread('a session held in memory', (staged, entry) => record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: 'none' }));
  unread('a session file that is gone', (staged, entry) => record(staged, { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: slashed(path.join(root, 'gone.jsonl')) }));
});

test('a first message that is not the issued one makes the read unknown, and the prompt check says match or mismatch on Pi', () => {
  const checkOf = (firstOf) => {
    const staged = stage();
    const [entry] = dispatchOne(staged).calls;
    const reply = readyReply(staged, entry);
    const session = piSession(reply, { first: firstOf(entry), tools: [] });
    const done = readyJudge(staged, entry, { session });
    return { action: nextOf(done).action, record: observationsOf(staged, entry.attempt, 'record-reply')[0] };
  };
  const same = checkOf((entry) => `Task: ${entry.args.task}`);
  assert.equal(same.record.prompt, 'match');
  const handed = checkOf((entry) => `Context handed over.\n\nTask: ${entry.args.task}`);
  assert.equal(handed.record.prompt, 'match', 'a handoff before the task wrapper is taken off');
  const other = checkOf((entry) => `Task: ${entry.args.task}\nand one more thing`);
  assert.equal(other.record.prompt, 'mismatch');
  assert.equal(other.action.action, 'judge', 'a differing prompt on the unread task is no cause for the decider');
  assert.equal(other.action.attempts[0].material.task_file_read, 'unknown');
  assert.equal(other.action.attempts[0].material.prompt_sent, 'mismatch');
});

test('on Claude Code the same check runs, and a scan that says DENIED is never overridden by an unread task file', () => {
  const flow = (verdict) => {
    const staged = stage({ host: cc });
    const [entry] = dispatchOne(staged).calls;
    const reply = readyReply(staged, entry);
    ccTranscript(staged, entry.args.description, reply, { prompt: entry.args.prompt, tools: [{ name: 'Read', input: { file_path: slashed(path.join(root, 'other.md')) } }] });
    record(staged, [sent(staged, entry), { kind: 'response', attempt: entry.attempt, reply }]);
    assert.equal(observationsOf(staged, entry.attempt, 'record-reply')[0].prompt, 'match');
    return unread(staged, nextOf(record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict })).action);
  };
  const clean = flow('CLEAN');
  assert.equal(clean.action, 'decision-question', JSON.stringify(clean));
  assert.match(clean.request, /task file/);
  const denied = flow('DENIED');
  assert.equal(denied.action, 'stop', JSON.stringify(denied));
  assert.equal(denied.causes[0].effective, 'blocked', 'the host denial stands');
});

test('a reply that is the host lines alone is never read as a missing task file', () => {
  const staged = stage();
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  const done = record(staged, [
    { kind: 'observation', attempt: entry.attempt, what: 'child-session', path: piSession('partial words', { tools: [] }) },
    { kind: 'response', attempt: entry.attempt, reply: '[subagent] outcome=completed\n' },
  ]);
  const action = nextOf(done).action;
  assert.equal(action.action, 'decision-question', JSON.stringify(action));
  assert.equal(action.kind, 'host-end');
  assert.equal(observationsOf(staged, entry.attempt, 'report-incomplete').length, 0);
});

test('a time bound stands and a missing task file is not added to it', () => {
  const staged = stage({ host: cc });
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  record(staged, { kind: 'observation', attempt: entry.attempt, what: 'time-bound', cause: 'deadline' });
  const reply = readyReply(staged, entry);
  ccTranscript(staged, entry.args.description, reply, { prompt: entry.args.prompt });
  record(staged, { kind: 'response', attempt: entry.attempt, reply });
  assert.equal(observationsOf(staged, entry.attempt, 'report-incomplete').length, 0, 'a late reply of a stopped attempt is not read for a task file');
});

function writer(file) {
  return { name: 'write', arguments: { path: file, content: 'x' } };
}

test('where no work tree can be observed the child file-tool writes stand in, said to cover no shell change', () => {
  const place = path.join(root, `plain-${++counter}`);
  fs.mkdirSync(place);
  const staged = stage({ turns: SOLO, items: [{ mode: 'execute', turns: ['01'] }], doc: lf('# Plan', '1. implement the fix'), ws: slashed(place) });
  const [entry] = dispatchOne(staged).calls;
  const reply = readyReply(staged, entry);
  const session = piSession(reply, { tools: [readTask(entry), writer('src/a.js'), writer('src/b.js'), writer('src/a.js'), { name: 'bash', arguments: { command: 'sed -i s/x/y/ src/c.js' } }] });
  const done = readyJudge(staged, entry, { session });
  const material = nextOf(done).action.attempts[0].material;
  assert.equal(material.changed_files.scope, 'tool-calls');
  assert.deepEqual(material.changed_files.files.map((file) => file.path), ['src/a.js', 'src/b.js'], 'each file once; the shell edit is not listed');
  assert.match(material.changed_files.note, /shell commands are not included/);
  assert.equal(material.observed.includes('file-tool-writes'), true);
  assert.equal(material.unknown.includes('changed-files'), true, 'the complete list stays unknown');
  assert.match(material.changed_files_note, /./, 'the reason there is no snapshot is kept');
});

test('with no record to read, no work tree and no tool writes leave changed files not observed', () => {
  const place = path.join(root, `plain-${++counter}`);
  fs.mkdirSync(place);
  const staged = stage({ turns: SOLO, items: [{ mode: 'execute', turns: ['01'] }], doc: lf('# Plan', '1. implement the fix'), ws: slashed(place) });
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  const material = nextOf(record(staged, { kind: 'response', attempt: entry.attempt, reply: readyReply(staged, entry) })).action.attempts[0].material;
  assert.equal(material.changed_files, null);
  assert.match(material.changed_files_note, /./);
  assert.equal(material.unknown.includes('changed-files'), true);
  const quiet = stage({ turns: SOLO, items: [{ mode: 'execute', turns: ['01'] }], doc: lf('# Plan', '1. implement the fix'), ws: slashed(place) });
  const [again] = dispatchOne(quiet).calls;
  const done = readyJudge(quiet, again, { session: piSession(readyReply(quiet, again), { tools: [readTask(again)] }) });
  const listed = nextOf(done).action.attempts[0].material.changed_files;
  assert.deepEqual(listed.files, [], 'an empty list is still marked as tool calls only');
  assert.equal(listed.scope, 'tool-calls');
});

test('on Claude Code the file tools Edit and Write are read from the transcript', () => {
  const place = path.join(root, `plain-${++counter}`);
  fs.mkdirSync(place);
  const staged = stage({ host: cc, turns: SOLO, items: [{ mode: 'execute', turns: ['01'] }], doc: lf('# Plan', '1. implement the fix'), ws: slashed(place) });
  const [entry] = dispatchOne(staged).calls;
  const reply = readyReply(staged, entry);
  ccTranscript(staged, entry.args.description, reply, { prompt: entry.args.prompt, tools: [
    { name: 'Read', input: { file_path: entry.task_file } },
    { name: 'Edit', input: { file_path: 'lib/x.js', old_string: 'a', new_string: 'b' } },
    { name: 'Write', input: { file_path: 'lib/y.js', content: 'z' } },
  ] });
  record(staged, [sent(staged, entry), { kind: 'response', attempt: entry.attempt, reply }]);
  const judge = nextOf(record(staged, { kind: 'observation', attempt: entry.attempt, what: 'deny-scan', verdict: 'CLEAN' })).action;
  assert.equal(judge.action, 'judge', JSON.stringify(judge));
  assert.deepEqual(judge.attempts[0].material.changed_files.files.map((file) => file.path), ['lib/x.js', 'lib/y.js']);
  assert.equal(judge.attempts[0].material.task_file_read, 'read');
});

test('under --decider=llm the person answers on the attempt that was asked, not on the decision turn', () => {
  const staged = stage({ decider: 'llm' });
  const [entry] = dispatchOne(staged).calls;
  record(staged, sent(staged, entry));
  const own = deliverable(staged, '01', 'survey');
  const turn = nextOf(record(staged, { kind: 'response', attempt: entry.attempt, reply: replyOf('needs-human', own, 'I need a credential.\nReason: none stored\nHuman request: supply the credential') })).action;
  assert.equal(turn.action, 'dispatch', JSON.stringify(turn));
  const [decision] = turn.calls;
  record(staged, sent(staged, decision));
  const file = deliverable(staged, decision.turn, decision.mode, 1);
  record(staged, { kind: 'response', attempt: decision.attempt, reply: replyOf('needs-human', file, 'Only a person can supply it.\nReason: credential\nHuman request: supply the credential') });
  const asked = next(staged);
  assert.equal(asked.action, 'decision-question', JSON.stringify(asked));
  assert.equal(asked.attempt, entry.attempt, 'the question is the asked attempt\'s');
  const wrong = recordRaw(staged, { kind: 'decision', attempt: decision.attempt, answer: 'here it is', option: 'listed', changes_plan: false });
  assert.equal(wrong.status, 1, `${wrong.out}${wrong.err}`);
  assert.match(wrong.err, new RegExp(`belongs to the attempt that was asked, ${entry.turn}`));
  const right = record(staged, { kind: 'decision', attempt: entry.attempt, answer: 'here it is', option: 'unlisted', changes_plan: false });
  assert.equal(recordLines(right).length, 1);
  assert.equal(nextOf(right), null, 'a decision defers the next');
  assert.equal(rows(staged).find((row) => row.record === 'decision').attempt, entry.attempt);
});

NODE
