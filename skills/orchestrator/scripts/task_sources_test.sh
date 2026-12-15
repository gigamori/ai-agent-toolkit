#!/usr/bin/env bash
set -euo pipefail
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi
export MO_SOURCES_JS="$(native "$here/task_sources.js")"
export MO_TASKFLOW_JS="$(native "$here/taskflow_pj.js")"
node - <<'NODE'
const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

const script = process.env.MO_SOURCES_JS;
const taskflow = process.env.MO_TASKFLOW_JS;
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'task-sources-'));
process.on('exit', () => fs.rmSync(root, { recursive: true, force: true }));

let counter = 0;
const workdir = () => {
  const dir = path.join(root, `case${++counter}`);
  fs.mkdirSync(dir);
  return dir;
};
const lf = (...lines) => lines.join('\n') + '\n';
const crlf = (text) => text.replace(/\n/g, '\r\n');
const sha = (text) => crypto.createHash('sha256').update(text, 'utf8').digest('hex');
const slashed = (p) => p.split(path.sep).join('/');
const rowsOf = (n) => Array.from({ length: n }, (_, i) => ({ mode: 'auto-execute', turns: [`0${i + 1}`] }));

function stage(doc, { heading = 0, count = 1, rows, input, name = 'source.md' } = {}) {
  const dir = workdir();
  const file = path.join(dir, name);
  fs.writeFileSync(file, doc);
  const base = {
    plan: 'r0', approvalRef: 'ap1', origin: 'initial',
    source: { kind: 'document', file, heading_line: heading }, items: rows ?? rowsOf(count),
  };
  return { dir, file, payload: input ? input(base) : base };
}

function execute(dir, payload, { cwd = dir, name = 'input.json', plan = 'r0', bin = script } = {}) {
  const inputFile = path.join(dir, name);
  fs.writeFileSync(inputFile, typeof payload === 'string' ? payload : JSON.stringify(payload));
  const done = spawnSync(process.execPath, [bin, inputFile], { cwd, encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr, dir, output: path.join(dir, `${plan}-task-sources.json`) };
}

const drive = (doc, options) => {
  const staged = stage(doc, options);
  return execute(staged.dir, staged.payload);
};

const table = (res) => JSON.parse(fs.readFileSync(res.output, 'utf8'));

function ok(res) {
  assert.equal(res.status, 0, res.err);
  assert.equal(res.err, '');
  assert.equal(res.out, `OK task-sources plan=r0 items=${table(res).items.length} file=${slashed(res.output)}\n`);
  return table(res);
}

function refuse(res, pattern) {
  assert.equal(res.status, 1, res.out);
  assert.equal(res.out, '');
  assert.match(res.err, /^task_sources: [^\n]+\n$/);
  assert.match(res.err, pattern);
  assert.equal(fs.existsSync(res.output), false);
}

function reject(res, pattern) {
  assert.equal(res.status, 64, res.out);
  assert.equal(res.out, '');
  assert.match(res.err, /^task_sources: [^\n]+\nusage: node task_sources\.js <plan-sources-input\.json>\n$/);
  assert.match(res.err, pattern);
  assert.equal(fs.existsSync(res.output), false);
}

const texts = (t) => t.items.map((row) => row.text);

test('the two characters backslash and n stay two characters', () => {
  const res = drive(lf('# Plan', '', '1. generate the fixture', '2. local-review\\n', '3. wrap up'), { count: 3 });
  const t = ok(res);
  assert.equal(t.items[1].text, 'local-review\\n', 'the source holds a backslash and an n, never U+000A');
  assert.equal(t.items[1].text.includes('\n'), false);
  assert.equal(fs.readFileSync(res.output, 'utf8').includes('"text":"local-review\\\\n"'), true);
});

test('the table has the specified shape and key order', () => {
  const doc = lf('# Plan', '1. alpha', '2. beta');
  const staged = stage(doc, { heading: 1, rows: [{ mode: 'auto-plan', turns: ['01'] }, { mode: 'auto-execute', turns: ['02', '03'] }] });
  const t = ok(execute(staged.dir, staged.payload));
  assert.deepEqual(t, {
    plan: 'r0',
    source: { kind: 'document', file: staged.file, heading_line: 1, sha256: sha(doc) },
    items: [
      { item: 1, text: 'alpha', mode: 'auto-plan', turns: ['01'], source: 'user', evidence: { approvalRef: 'ap1' } },
      { item: 2, text: 'beta', mode: 'auto-execute', turns: ['02', '03'], source: 'user', evidence: { approvalRef: 'ap1' } },
    ],
  });
  assert.deepEqual(Object.keys(t), ['plan', 'source', 'items']);
  assert.deepEqual(Object.keys(t.source), ['kind', 'file', 'heading_line', 'sha256']);
  assert.deepEqual(Object.keys(t.items[0]), ['item', 'text', 'mode', 'turns', 'source', 'evidence']);
});

test('a CRLF copy gives the same items and sha256 as the LF text', () => {
  const doc = lf('# Plan', '1. one', '   continued with é', '2. two', '', '## Later', '3. three');
  const a = ok(drive(doc, { heading: 1, count: 3 }));
  const b = ok(drive(crlf(doc), { heading: 1, count: 3 }));
  assert.deepEqual(b.items, a.items);
  assert.equal(b.source.sha256, a.source.sha256);
  assert.equal(a.source.sha256, sha(doc));
  assert.equal(JSON.stringify(b).includes('\\r'), false);
});

test('indented and lazy continuation lines belong to the item, trailing blank lines do not', () => {
  const doc = lf('# Plan', '', '1. (effort: pro) first', '   indented continuation', 'lazy continuation',
    '    - nested bullet', '      deeper', '', '2. second', '', '- bullet at column zero', '', '  ', '\t');
  const t = ok(drive(doc, { heading: 1, count: 2 }));
  assert.deepEqual(texts(t), [
    '(effort: pro) first\n   indented continuation\nlazy continuation\n    - nested bullet\n      deeper',
    'second\n\n- bullet at column zero',
  ]);
});

test('a fenced block holding a column-zero numbered line stays inside its item', () => {
  const doc = lf('# Plan', '1. run it', '   ```sh', '2. fenced numbered line', '# fenced heading', '   ```',
    '2. second', '~~~', '3. tilde fenced', '~~~', '3. third');
  const t = ok(drive(doc, { heading: 1, count: 3 }));
  assert.deepEqual(texts(t), [
    'run it\n   ```sh\n2. fenced numbered line\n# fenced heading\n   ```',
    'second\n~~~\n3. tilde fenced\n~~~',
    'third',
  ]);
});

const layered = lf('# Top', '', '## Plan', 'prose', '1. a', '2. b', '### Sub', '3. c', '', '## Next', '4. d', '', '# Other', '5. e');

test('a lower-level heading inside the region continues the current item', () => {
  const t = ok(drive(layered, { heading: 3, count: 3 }));
  assert.deepEqual(texts(t), ['a', 'b\n### Sub', 'c']);
});

test('a taskflow @log or @notes region ends the steps as a heading would', () => {
  const doc = lf('# Task', '## Next Steps', '1. a', '2. b', '', '<!-- @log:begin -->', '- 2026-11-01T00:00:00+09:00 [s:aaaaaaaaaaaa]: x', '<!-- @log:end -->', '', '<!-- @notes:begin -->', '- n', '<!-- @notes:end -->');
  const t = ok(drive(doc, { heading: 2, count: 2 }));
  assert.deepEqual(texts(t), ['a', 'b']);
  assert.equal(t.source.sha256, sha(lf('## Next Steps', '1. a', '2. b', '')));
  const whole = ok(drive(doc, { heading: 0, count: 2 }));
  assert.deepEqual(texts(whole), ['a', 'b']);
  assert.equal(whole.source.sha256, sha(lf('# Task', '## Next Steps', '1. a', '2. b', '')));
  const notes = ok(drive(lf('# Plan', '1. a', '<!-- @notes:begin -->', '- n'), { heading: 1, count: 1 }));
  assert.deepEqual(texts(notes), ['a']);
});

test('heading_line 0 takes the whole file and every heading continues an item', () => {
  const t = ok(drive(layered, { heading: 0, count: 5 }));
  assert.deepEqual(texts(t), ['a', 'b\n### Sub', 'c\n\n## Next', 'd\n\n# Other', 'e']);
  assert.equal(t.source.sha256, sha(layered));
  assert.equal(t.source.heading_line, 0);
});

test('prose before the first item is ignored', () => {
  const t = ok(drive(lf('intro line', '', '- not numbered', '1. a'), { count: 1 }));
  assert.deepEqual(texts(t), ['a']);
});

test('items are numbered by position whatever the written ordinals', () => {
  const doc = lf('# Plan', '3. three', '7) seven', '1.\ttabbed', '10.   many spaces', '1.x not an item', '1. ', '2.', 'text');
  const t = ok(drive(doc, { heading: 1, count: 4 }));
  assert.deepEqual(t.items.map((row) => row.item), [1, 2, 3, 4], 'positions 1..N, not the written 3, 7, 1, 10');
  assert.deepEqual(texts(t), ['three', 'seven', 'tabbed', 'many spaces\n1.x not an item\n1. \n2.\ntext']);
});

const stateCases = [
  ['a heading_line on a line that is not a heading', lf('# Plan', '1. a', '2. b'), { heading: 2, count: 2 }, /heading_line 2 is not an ATX heading outside a code fence/],
];

const shapeCases = [
  ['an empty turns array', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: [] }] }, /item 1 needs a non-empty turns array/],
  ['a turn key under two items', lf('# Plan', '1. a', '2. b'), { heading: 1, rows: [{ mode: 'auto-execute', turns: ['01'] }, { mode: 'auto-execute', turns: ['02', '01'] }] }, /turn key 01 appears under items 1 and 2/],
];

for (const [name, doc, options, pattern] of stateCases) {
  test(`refuses ${name}`, () => refuse(drive(doc, options), pattern));
}

for (const [name, doc, options, pattern] of shapeCases) {
  test(`rejects ${name}`, () => reject(drive(doc, options), pattern));
}

function refuseExisting(res) {
  assert.equal(res.status, 1, res.out);
  assert.equal(res.out, '');
  assert.match(res.err, /^task_sources: output file already exists: .*r0-task-sources\.json\n$/);
}

test('a second run over a changed source document is refused and the table is unchanged', () => {
  const staged = stage(lf('# Plan', '1. a', '2. b'), { heading: 1, count: 2 });
  const first = execute(staged.dir, staged.payload);
  ok(first);
  const written = fs.readFileSync(first.output);
  fs.writeFileSync(staged.file, lf('# Plan', '1. a', '2. changed'));
  refuseExisting(execute(staged.dir, staged.payload));
  assert.equal(Buffer.compare(fs.readFileSync(first.output), written), 0);
});

const sid = '0123456789ab';
const stepsTask = lf('---', 'priority: HIGH', '---', '', '# Task', '', '## Goal', '', '1. not a step', '', '## Next Steps', '',
  'Intro prose.', '', '- (effort: pro) first', '  continuation', '    - nested', '- local-review\\n', '* star', '2) numbered', '',
  '### Sub', 'detail', '', '## Notes', '- not a step', '', '<!-- @log:begin -->',
  `- 2026-11-10T10:00:00+09:00 [s:${sid}]: linked`, '<!-- @log:end -->');

function flowRoot(text) {
  const base = workdir();
  fs.mkdirSync(path.join(base, '_projects', '_state'), { recursive: true });
  const tasks = path.join(base, '_projects', 'p', 'tasks', '1_in_progress');
  fs.mkdirSync(tasks, { recursive: true });
  fs.writeFileSync(path.join(base, '_projects', 'p', 'index.md'), '');
  fs.writeFileSync(path.join(tasks, '2026-11-10_t.md'), text);
  const done = spawnSync(process.execPath, [taskflow, '--ws', base, '--next-steps', sid, 'p'], { encoding: 'utf8' });
  return { base, done, tasks, report: done.status === 0 ? JSON.parse(done.stdout) : null };
}

function flowRun(file, count, extra = {}) {
  const dir = workdir();
  return execute(dir, {
    plan: 'r0', approvalRef: 'ap1', origin: 'initial', source: { kind: 'taskflow-next-steps', file, ...extra }, items: rowsOf(count),
  });
}

test('taskflow-next-steps gives the items and sha256 that taskflow_pj reports for the task file', () => {
  const { report } = flowRoot(stepsTask);
  assert.equal(report.items.length, 4);
  assert.equal(report.items[1], 'local-review\\n');
  const t = ok(flowRun(report.task, 4));
  assert.deepEqual(texts(t), report.items);
  assert.equal(t.source.sha256, report.sha256);
  assert.deepEqual(t.source, { kind: 'taskflow-next-steps', file: report.task, heading_line: null, sha256: report.sha256 });
  assert.deepEqual(t.items.map((row) => [row.item, row.mode, row.turns, row.source, row.evidence]),
    rowsOf(4).map((row, i) => [i + 1, row.mode, row.turns, 'user', { approvalRef: 'ap1' }]));
});

const interactiveModes = ['ask'];

test('an interactive item is a row with an empty turns array beside rows that keep their turns', () => {
  const staged = stage(lf('# Plan', '1. survey it', '2. discuss the options', '3. build it'), {
    heading: 1, rows: [{ mode: 'survey', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'execute', turns: ['02', '03'] }],
  });
  const t = ok(execute(staged.dir, staged.payload));
  assert.deepEqual(t.items.map((row) => [row.item, row.mode, row.turns]), [[1, 'survey', ['01']], [2, 'discuss', []], [3, 'execute', ['02', '03']]]);
  assert.deepEqual(Object.keys(t.items[1]), ['item', 'text', 'mode', 'turns', 'source', 'evidence']);
  assert.deepEqual([t.items[1].text, t.items[1].source, t.items[1].evidence], ['discuss the options', 'user', { approvalRef: 'ap1' }]);
});

for (const mode of interactiveModes) {
  test(`rejects the interactive mode ${mode} with a turn key`, () => {
    reject(drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode, turns: ['01'] }] }), new RegExp(`item 1 is the interactive mode ${mode}: its turns must be an empty array`));
  });
}

const request = lf('Check the rollout notes, and if they pass,', '  apply the changes to the design note.');
const requestText = 'Check the rollout notes, and if they pass,\n  apply the changes to the design note.';

test('a source with no numbered line is one item holding its text', () => {
  const t = ok(drive(request));
  assert.deepEqual(texts(t), [requestText]);
  assert.equal(t.source.sha256, sha(request));
  assert.deepEqual(t.items[0], { item: 1, text: requestText, mode: 'auto-execute', turns: ['01'], source: 'user', evidence: { approvalRef: 'ap1' } });
});

const bulletedRequest = lf('Fix these:', '- the first', '- the second');
const bulletRefusal = /the source has list lines but no numbered line: number the steps, or launch again with --plan to have them designed/;

test('a source with bullet lines and no numbered line is refused, whatever the item row count', () => {
  refuse(drive(bulletedRequest), bulletRefusal);
  refuse(drive(bulletedRequest, { count: 2 }), bulletRefusal);
});

const original = lf('# Plan', '', '1. one', '2. two', '3. three', '4. four', '5. five');
const written = lf('# Steps', '', '1. one and two', '2. three to five (split: context)', '   split-reason: reads only the last three files');

function stageSteps(doc, steps, { heading = 1, fromHeading = 1, count = 2, rows, omitFrom = false, from, stepsName = 'steps.md', fromFile } = {}) {
  const dir = workdir();
  const docFile = path.join(dir, 'document.md');
  const stepsFile = path.join(dir, stepsName);
  fs.writeFileSync(docFile, doc);
  if (steps !== null) fs.writeFileSync(stepsFile, steps);
  const source = { kind: 'document', file: stepsFile, heading_line: heading };
  if (!omitFrom) source.from = from ?? { file: fromFile ?? docFile, heading_line: fromHeading };
  const payload = { plan: 'r0', approvalRef: 'ap1', origin: 'initial', source, items: rows ?? rowsOf(count) };
  return { dir, docFile, stepsFile, payload };
}

const driveSteps = (doc, steps, options) => {
  const staged = stageSteps(doc, steps, options);
  return execute(staged.dir, staged.payload);
};

test('a steps.md with its from document is accepted and records the document it came from', () => {
  const staged = stageSteps(original, written);
  const t = ok(execute(staged.dir, staged.payload));
  assert.deepEqual(texts(t), ['one and two', 'three to five']);
  assert.deepEqual(t.items.map((row) => [row.source, row.evidence]), [['user', { approvalRef: 'ap1' }], ['user', { approvalRef: 'ap1' }]]);
  assert.deepEqual(t.source, {
    kind: 'document', file: staged.stepsFile, heading_line: 1, sha256: sha(written),
    from: { file: staged.docFile, heading_line: 1, sha256: sha(original), items: 5, marks: [] },
  });
  assert.deepEqual(Object.keys(t.source), ['kind', 'file', 'heading_line', 'sha256', 'from']);
  assert.deepEqual(Object.keys(t.source.from), ['file', 'heading_line', 'sha256', 'items', 'marks']);
});

test('from.taskflow marks the original as a task file and is recorded only when given', () => {
  const task = lf('# Task', '', '## Next Steps', '', '- one', '- two', '- three', '- four', '- five', '', '<!-- @log:begin -->', '<!-- @log:end -->');
  const marked = stageSteps(task, written, { from: { file: path.join(workdir(), 'unused.md'), heading_line: 3, taskflow: true } });
  marked.payload.source.from.file = marked.docFile;
  const t = ok(execute(marked.dir, marked.payload));
  assert.equal(t.source.from.taskflow, true);
  assert.deepEqual(Object.keys(t.source.from), ['file', 'heading_line', 'sha256', 'items', 'marks', 'taskflow']);
  const plain = ok(driveSteps(original, written));
  assert.equal('taskflow' in plain.source.from, false);
  const off = stageSteps(original, written);
  off.payload.source.from.taskflow = false;
  assert.equal('taskflow' in ok(execute(off.dir, off.payload)).source.from, false);
  const bad = stageSteps(original, written);
  bad.payload.source.from.taskflow = 'yes';
  reject(execute(bad.dir, bad.payload), /source\.from taskflow must be true or false/);
});

const markedOriginal = lf('# Plan', '', '1. (model: opus) one', '2. (pj: proj) two (thinking: high)', '3. auto-plan three', '4. (workflow-step: build) four', '5. five (agent: reviewer)');

test('the marks of the original first lines are recorded in order with their item', () => {
  const t = ok(driveSteps(markedOriginal, lf('# S', '1. everything'), { count: 1 }));
  assert.deepEqual(t.source.from.marks, [
    { item: 1, mark: '(model: opus)' }, { item: 2, mark: '(pj: proj)' }, { item: 2, mark: '(thinking: high)' },
    { item: 3, mark: 'mode auto-plan' }, { item: 4, mark: '(workflow-step: build)' }, { item: 5, mark: '(agent: reviewer)' },
  ]);
});

const autoOriginal = lf('# Plan', '1. auto-execute fix a', '2. review b');
const autoSteps = (...steps) => lf('# S', ...steps);
const splitTwo = ['   split-reason: reads other files'];

test('a step that carries an auto mode must name the document items it comes from', () => {
  reject(driveSteps(autoOriginal, autoSteps('1. fix a', '2. auto-execute review b (split: context)', ...splitTwo), { count: 2 }), /steps\.md step 2 carries mode auto-execute but names no origin/);
});

test('an auto mode is accepted on the step whose origin carries it, and the origin is recorded without the mark in the text', () => {
  const t = ok(driveSteps(autoOriginal, autoSteps('1. auto-execute fix a (from: 1)', '2. review b (from: 2) (split: context)', ...splitTwo), { count: 2 }));
  assert.deepEqual(t.items.map((row) => row.origins), [[1], [2]]);
  assert.deepEqual(texts(t), ['auto-execute fix a', 'review b']);
});

test('a step that merges items needs every one of them to carry its auto mode', () => {
  reject(driveSteps(autoOriginal, autoSteps('1. auto-execute fix a and b (from: 1, 2)'), { count: 1 }), /carries mode auto-execute, which document item 2 does not/);
});

const badOrigins = [
  ['an item number past the document', '(from: 3)'],
];
for (const [label, mark] of badOrigins) {
  test(`a step with ${label} in its origin is rejected`, () => {
    reject(driveSteps(autoOriginal, autoSteps(`1. fix a ${mark}`), { count: 1 }), /steps\.md step 1 \(from: \.\.\.\) must list document item numbers/);
  });
}

const addedMarks = [
  ['a model', '(model: haiku)'],
];
for (const [label, token] of addedMarks) {
  test(`a step that adds ${label} the document does not carry is rejected`, () => {
    reject(driveSteps(markedOriginal, lf('# S', `1. ${token} everything`), { count: 1 }), /steps\.md step 1 carries .*the document's steps do not/);
  });
}

test('a step count that differs from items is exit 64 for steps.md and exit 1 for a document as it is', () => {
  reject(driveSteps(original, written, { count: 3 }), /items has 3 entries but the source holds 2 items/);
  refuse(drive(lf('# Plan', '1. a', '2. b'), { heading: 1, count: 3 }), /items has 3 entries but the source holds 2 items/);
});

test('a steps.md without from is rejected', () => {
  reject(driveSteps(original, written, { omitFrom: true }), /needs "from"/);
});

test('from naming steps.md itself is rejected', () => {
  const staged = stageSteps(original, written);
  staged.payload.source.from.file = staged.stepsFile;
  reject(execute(staged.dir, staged.payload), /must name the document, not steps\.md itself/);
});

const badFrom = [
  ['a non-object', () => 'x', /source\.from must be an object/],
  ['a relative file', () => ({ file: 'document.md', heading_line: 1 }), /source\.from file must be an absolute path/],
  ['a negative heading line', (dir) => ({ file: path.join(dir, 'document.md'), heading_line: -1 }), /source\.from heading_line must be an integer of 0 or more/],
];
for (const [label, make, pattern] of badFrom) {
  test(`from with ${label} is rejected`, () => {
    const staged = stageSteps(original, written);
    staged.payload.source.from = make(staged.dir);
    reject(execute(staged.dir, staged.payload), pattern);
  });
}
const withReason = (mark, reasonLine, first = '1. one and two') => lf('# Steps', '', first, `2. three to five${mark}`, reasonLine);
const boundaryAccepted = [
  ['user', ' (split: user)', '   split-reason: "three to five" apart, as asked'],
];
for (const [reason, mark, line] of boundaryAccepted) {
  test(`a boundary with the split reason ${reason} is accepted and recorded beside its item`, () => {
    const staged = stageSteps(original, withReason(mark, line));
    fs.writeFileSync(path.join(staged.dir, 'request.md'), 'please keep  "three to five"\nin a step of its own\n');
    const t = ok(execute(staged.dir, staged.payload));
    assert.deepEqual(texts(t), ['one and two', 'three to five']);
    assert.equal(t.items[0].split, undefined);
    assert.deepEqual(t.items[1].split, { reason, text: line.replace(/^ +split-reason: /, '') });
    assert.deepEqual(Object.keys(t.items[1]), ['item', 'text', 'mode', 'turns', 'source', 'evidence', 'split']);
  });
}

const boundaryRefused = [
  ['no reason at all', lf('# Steps', '', '1. one and two', '2. three to five'), /step 2 has no reason for the boundary before it/],
  ['a mark with no split-reason line', lf('# Steps', '', '1. one and two', '2. three to five (split: context)'), /no split-reason line right after it/],
  ['a user reason with no quote', withReason(' (split: user)', '   split-reason: the user asked'), /split-reason for user must quote the user's words in ASCII double quotes \("\.\.\."\) or \u300c\u300d/],
  ['a user quote the request does not hold', withReason(' (split: user)', '   split-reason: "something else"'), /quotes "something else"/],
];
for (const [label, steps, pattern] of boundaryRefused) {
  test(`a boundary with ${label} is exit 64`, () => {
    const staged = stageSteps(original, steps);
    fs.writeFileSync(path.join(staged.dir, 'request.md'), 'keep three to five apart\n');
    reject(execute(staged.dir, staged.payload), pattern);
  });
}

test('a user-edited steps.md still has its marks taken out of the text', () => {
  const staged = stageSteps(original, written);
  staged.payload.userEdited = true;
  assert.deepEqual(texts(ok(execute(staged.dir, staged.payload))), ['one and two', 'three to five']);
});
const commonSteps = (...head) => lf('# Steps', '', ...head, '1. one and two', '2. three to five (split: context)', '   split-reason: reads other files');
test('text before the first numbered line that does not start the common block is exit 64', () => {
  reject(driveSteps(original, commonSteps('Be careful here.', '')), /does not start with "Common to every step:"/);
});
const lateCommon = lf('# Steps', '', '1. one and two', '2. three to five (split: context)', '   split-reason: reads other files', '', '  Common to every step:  ', 'Keep to the document.');
test('the common mark after the first numbered line is exit 64 that says the block goes before the list', () => {
  reject(driveSteps(original, lateCommon),
    /steps\.md has "Common to every step:" on line 7, inside step 2: the block common to every step goes before the first numbered line/);
});
test('a heading above the common mark of a document does not hide the block', () => {
  const doc = lf('# Remaining', '', 'Common to every step:', 'Keep to the document.', '', '1. a');
  assert.equal(ok(drive(doc)).common, 'Keep to the document.');
  assert.equal(ok(drive(doc, { heading: 1 })).common, 'Keep to the document.');
});

const reasonsFile = lf('2. (split: context)', '   split-reason: reads other files', '3. (split: deliverable)', '   split-reason: new: report; previous: patch');
function stageReasons(content, doc = lf('1. a', '2. b', '3. c'), count = 3) {
  const staged = stage(doc, { count });
  if (content !== null) fs.writeFileSync(path.join(staged.dir, 'split-reasons.md'), content);
  return staged;
}
test('a document read as it is takes its boundary reasons from split-reasons.md beside the input', () => {
  const staged = stageReasons(reasonsFile);
  const t = ok(execute(staged.dir, staged.payload));
  assert.equal(t.items[0].split, undefined);
  assert.deepEqual(t.items[1].split, { reason: 'context', text: 'reads other files' });
  assert.deepEqual(t.items[2].split, { reason: 'deliverable', text: 'new: report; previous: patch' });
  assert.deepEqual(texts(t), ['a', 'b', 'c']);
});
NODE
