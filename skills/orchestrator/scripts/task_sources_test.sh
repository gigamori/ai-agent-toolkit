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
const written = lf('# Steps', '', '1. one and two', '2. three to five (split: capacity)', '   split-reason: reads only the last three files');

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

const fiveTask = lf('# Task', '', '## Next Steps', '', '- one', '- two', '- three', '- four', '- five', '', '<!-- @log:begin -->', '<!-- @log:end -->');
const writtenFrom = lf('# Steps', '', '1. one and two (from: 1, 2)', '2. three to five (from: 3, 4, 5) (split: capacity)', '   split-reason: reads only the last three files');

function stageTaskSteps(steps, options = {}) {
  const staged = stageSteps(fiveTask, steps, { from: { file: path.join(workdir(), 'unused.md'), heading_line: 3, taskflow: true }, ...options });
  staged.payload.source.from.file = staged.docFile;
  return staged;
}

test('from.taskflow marks the original as a task file and is recorded only when given', () => {
  const marked = stageTaskSteps(writtenFrom);
  const t = ok(execute(marked.dir, marked.payload));
  assert.equal(t.source.from.taskflow, true);
  assert.deepEqual(Object.keys(t.source.from), ['file', 'heading_line', 'sha256', 'items', 'marks', 'taskflow', 'item_sha256']);
  assert.deepEqual(t.source.from.item_sha256, ['one', 'two', 'three', 'four', 'five'].map(sha));
  assert.deepEqual(t.items.map((row) => row.origins), [[1, 2], [3, 4, 5]]);
  const plain = ok(driveSteps(original, written));
  assert.equal('taskflow' in plain.source.from, false);
  const off = stageSteps(original, written);
  off.payload.source.from.taskflow = false;
  assert.equal('taskflow' in ok(execute(off.dir, off.payload)).source.from, false);
  const bad = stageSteps(original, written);
  bad.payload.source.from.taskflow = 'yes';
  reject(execute(bad.dir, bad.payload), /source\.from taskflow must be true or false/);
});

test('a steps.md written from a task\'s Next Steps is rejected while a step names no item of the task', () => {
  const none = stageTaskSteps(written);
  reject(execute(none.dir, none.payload), /steps\.md step 1 names no item of the task's Next Steps: end its first line with \(from: /);
  const second = stageTaskSteps(lf('# Steps', '', '1. one and two (from: 1, 2)', '2. three to five (split: capacity)', '   split-reason: reads only the last three files'));
  reject(execute(second.dir, second.payload), /steps\.md step 2 names no item of the task's Next Steps/);
  const plain = ok(driveSteps(original, written));
  assert.deepEqual(plain.items.map((row) => row.origins), [undefined, undefined], 'steps written from an ordinary document need no origin');
  assert.equal('item_sha256' in plain.source.from, false);
});

test('a continuing plan written from a task\'s Next Steps may carry a step with no origin', () => {
  const basisOnly = lf('# Steps', '', '1. one and two (from: 1, 2)', '2. three to five (basis: decision:01#1) (split: capacity)', '   split-reason: reads only the last three files');
  reject(execute(stageTaskSteps(basisOnly).dir, stageTaskSteps(basisOnly).payload), /steps\.md step 2 names no item of the task's Next Steps/);
  const continuing = stageTaskSteps(basisOnly);
  continuing.payload.continuing = true;
  const t = ok(execute(continuing.dir, continuing.payload));
  assert.deepEqual(t.items.map((row) => row.origins), [[1, 2], undefined]);
  assert.deepEqual(t.items.map((row) => row.bases), [undefined, ['decision:01#1']]);
  const typed = stageTaskSteps(basisOnly);
  typed.payload.continuing = 'yes';
  reject(execute(typed.dir, typed.payload), /continuing must be true or false/);
});

test('a user-edited steps.md written from a task\'s Next Steps is taken without origins', () => {
  const edited = stageTaskSteps(written);
  edited.payload.userEdited = true;
  const t = ok(execute(edited.dir, edited.payload));
  assert.deepEqual(t.items.map((row) => row.origins), [undefined, undefined]);
  assert.deepEqual(t.source.from.item_sha256, ['one', 'two', 'three', 'four', 'five'].map(sha));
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
  reject(driveSteps(autoOriginal, autoSteps('1. fix a', '2. auto-execute review b (split: capacity)', ...splitTwo), { count: 2 }), /steps\.md step 2 carries mode auto-execute but names no origin/);
});

test('an auto mode is accepted on the step whose origin carries it, and the origin is recorded without the mark in the text', () => {
  const t = ok(driveSteps(autoOriginal, autoSteps('1. auto-execute fix a (from: 1)', '2. review b (from: 2) (split: capacity)', ...splitTwo), { count: 2 }));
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
  ['a mark with no split-reason line', lf('# Steps', '', '1. one and two', '2. three to five (split: capacity)'), /no split-reason line right after it/],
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

const SPLIT_REASON_NAMES = ['boundary', 'review', 'parallel', 'capacity', 'deliverable', 'user', 'approval'];
const NOT_LISTED = /which is not one of boundary, review, parallel, capacity, deliverable, user, approval/;
for (const name of ['context', 'foo', 'Capacity', 'capacity, review']) {
  test(`a steps.md boundary named (split: ${name}) is exit 64 that lists the seven reasons`, () => {
    const staged = stageSteps(original, withReason(` (split: ${name})`, '   split-reason: reads other files'));
    reject(execute(staged.dir, staged.payload), NOT_LISTED);
  });
}
test('each of the five reasons that need no quotation is accepted on a steps.md boundary', () => {
  for (const name of SPLIT_REASON_NAMES.filter((entry) => entry !== 'user' && entry !== 'approval')) {
    const staged = stageSteps(original, withReason(` (split: ${name})`, '   split-reason: a ground'));
    assert.equal(ok(execute(staged.dir, staged.payload)).items[1].split.reason, name);
  }
});
test('a (split: approval) boundary must quote the user\'s words, and a quoted one is taken here for the plan to find in the user\'s words', () => {
  const bare = stageSteps(original, withReason(' (split: approval)', '   split-reason: the design must be approved first'));
  reject(execute(bare.dir, bare.payload), /has \(split: approval\), and its split-reason quotes nothing: quote the user's words in ASCII double quotes/);
  const quoted = stageSteps(original, withReason(' (split: approval)', '   split-reason: the user asks "approve it first"'));
  const item = ok(execute(quoted.dir, quoted.payload)).items[1];
  assert.deepEqual([item.split.reason, item.split.text], ['approval', 'the user asks "approve it first"']);
});
test('a reason outside the seven is exit 64 in split-reasons.md as well', () => {
  for (const name of ['context', 'foo']) {
    const staged = stageReasons(lf(`2. (split: ${name})`, '   split-reason: reads other files', '3. (split: deliverable)', '   split-reason: new: report; previous: patch'));
    reject(execute(staged.dir, staged.payload), NOT_LISTED);
  }
});
test('a reason outside the seven is exit 64 even where the two steps carry different marks', () => {
  const doc = lf('# Plan', '1. one (model: opus)', '2. two (model: haiku)');
  const steps = lf('# Steps', '', '1. one (model: opus)', '2. two (model: haiku) (split: context)', '   split-reason: reads other files');
  reject(driveSteps(doc, steps), NOT_LISTED);
});

test('a user-edited steps.md still has its marks taken out of the text', () => {
  const staged = stageSteps(original, written);
  staged.payload.userEdited = true;
  assert.deepEqual(texts(ok(execute(staged.dir, staged.payload))), ['one and two', 'three to five']);
});
const commonSteps = (...head) => lf('# Steps', '', ...head, '1. one and two', '2. three to five (split: capacity)', '   split-reason: reads other files');
test('text before the first numbered line that does not start the common block is exit 64', () => {
  reject(driveSteps(original, commonSteps('Be careful here.', '')), /does not start with "Common to every step:"/);
});
const lateCommon = lf('# Steps', '', '1. one and two', '2. three to five (split: capacity)', '   split-reason: reads other files', '', '  Common to every step:  ', 'Keep to the document.');
test('the common mark after the first numbered line is exit 64 that says the block goes before the list', () => {
  reject(driveSteps(original, lateCommon),
    /steps\.md has "Common to every step:" on line 7, inside step 2: the block common to every step goes before the first numbered line/);
});
test('a heading above the common mark of a document does not hide the block', () => {
  const doc = lf('# Remaining', '', 'Common to every step:', 'Keep to the document.', '', '1. a');
  assert.equal(ok(drive(doc)).common, 'Keep to the document.');
  assert.equal(ok(drive(doc, { heading: 1 })).common, 'Keep to the document.');
});

const reasonsFile = lf('2. (split: capacity)', '   split-reason: reads other files', '3. (split: deliverable)', '   split-reason: new: report; previous: patch');
function stageReasons(content, doc = lf('1. a', '2. b', '3. c'), count = 3) {
  const staged = stage(doc, { count });
  if (content !== null) fs.writeFileSync(path.join(staged.dir, 'split-reasons.md'), content);
  return staged;
}
test('a document read as it is takes its boundary reasons from split-reasons.md beside the input', () => {
  const staged = stageReasons(reasonsFile);
  const t = ok(execute(staged.dir, staged.payload));
  assert.equal(t.items[0].split, undefined);
  assert.deepEqual(t.items[1].split, { reason: 'capacity', text: 'reads other files' });
  assert.deepEqual(t.items[2].split, { reason: 'deliverable', text: 'new: report; previous: patch' });
  assert.deepEqual(texts(t), ['a', 'b', 'c']);
});

const WORKFLOW = lf(
  '# Workflow spec: demo', '',
  '## Recommended step sequence', '',
  '| id | mode | effort | when | task |', '|---|---|---|---|---|',
  '| a | survey | (infer) | | find candidates |',
  '| b | survey | (infer) | | check candidates |',
  '| c | survey | ultra | | judge |',
  '| d | execute | (infer) | c | apply what c finds |', '',
  '## Rows kept in separate turns', '',
  '| rows | rows | reason |', '|---|---|---|',
  '| a | b | the finder is not the verifier |', '',
  '## Failure policy', '', 'none',
);
const PLAIN_WORKFLOW = WORKFLOW.replace(/## Rows kept in separate turns[\s\S]*## Failure policy/, '## Failure policy');

function stageWorkflow(steps, { spec = WORKFLOW, count = 2, ...rest } = {}) {
  const staged = stageSteps(original, steps, { count, ...rest });
  const file = path.join(staged.dir, 'workflow.md');
  fs.writeFileSync(file, spec);
  staged.payload.workflowSpec = file;
  return staged;
}
const tail = ['2. three to five (split: capacity)', '   split-reason: reads other files'];

test('rows of different workflow steps no longer excuse a boundary without a reason', () => {
  const staged = stageWorkflow(lf('# S', '1. one and two (workflow-step: a)', '2. three to five (workflow-step: c)'));
  reject(execute(staged.dir, staged.payload), /steps\.md step 2 has no reason for the boundary before it/);
});

test('a boundary between steps that carry different marks of the document still needs no reason', () => {
  const doc = lf('# Plan', '1. one (model: opus)', '2. two (model: sonnet)');
  const staged = stageSteps(doc, lf('# S', '1. one (model: opus)', '2. two (model: sonnet)'));
  assert.deepEqual(ok(execute(staged.dir, staged.payload)).items[1].split, { reason: null, exempt: 'marks' });
});

const rowChecks = [
  ['both sides of a pair the workflow keeps apart', 'a, b', /steps\.md step 1 covers rows a and b of the workflow, which it keeps in separate turns \(the finder is not the verifier\)/],
  ['the same pair in the other order', 'b, a', /steps\.md step 1 covers rows b and a of the workflow, which it keeps in separate turns/],
  ['a pinned row beside a main row that is not pinned', 'a, c', /steps\.md step 1 covers row c, which pins effort ultra, beside its main row a, which does not pin it/],
  ['a row twice', 'c, c', /steps\.md step 1 lists row c twice/],
  ['a row the workflow does not list', 'zzz', /steps\.md step 1 names row zzz, which the workflow spec does not list/],
  ['a row the workflow does not list beside a listed one', 'c, zzz', /steps\.md step 1 names row zzz/],
];
for (const [label, ids, pattern] of rowChecks) {
  test(`a step covering ${label} is exit 64`, () => {
    const staged = stageWorkflow(lf('# S', `1. one and two (workflow-step: ${ids})`, ...tail));
    reject(execute(staged.dir, staged.payload), pattern);
  });
}

test('a step may cover several rows: the first is its main row and the mark stays in its text', () => {
  for (const ids of ['c, a', 'a, d', 'b, d']) {
    const staged = stageWorkflow(lf('# S', `1. one and two (workflow-step: ${ids})`, ...tail));
    assert.equal(texts(ok(execute(staged.dir, staged.payload)))[0], `one and two (workflow-step: ${ids})`, ids);
  }
});

test('a workflow with no pair table keeps nothing apart', () => {
  const staged = stageWorkflow(lf('# S', '1. one and two (workflow-step: a, b)', ...tail), { spec: PLAIN_WORKFLOW });
  ok(execute(staged.dir, staged.payload));
});

test('a document read as it is is checked against the workflow too, exit 1', () => {
  const spec = path.join(workdir(), 'workflow.md');
  fs.writeFileSync(spec, WORKFLOW);
  const res = drive(lf('# P', '1. x (workflow-step: a, b)', '2. y'), { heading: 1, count: 2, input: (base) => ({ ...base, workflowSpec: spec }) });
  refuse(res, /item 1 covers rows a and b of the workflow, which it keeps in separate turns/);
});

const specFaults = [
  ['a pair table that names a row the sequence lacks', WORKFLOW.replace('| a | b | the finder', '| a | zzz | the finder'), /Rows kept in separate turns names row zzz/],
  ['a when cell that names a row the sequence lacks', WORKFLOW.replace('| c | apply', '| zzz | apply'), /row d: its when cell names zzz/],
];
for (const [label, spec, pattern] of specFaults) {
  test(`a workflow spec with ${label} is refused`, () => {
    const staged = stageWorkflow(lf('# S', '1. one and two (workflow-step: a)', ...tail), { spec });
    refuse(execute(staged.dir, staged.payload), pattern);
  });
}

const whenTail = ['3. four (split: capacity)', '   split-reason: reads other files'];
test('a (when: N) step records the step it waits on, and the mark leaves its text', () => {
  const staged = stageSteps(original, lf('# S', '1. one and two', '2. three to five (when: 1)'));
  const t = ok(execute(staged.dir, staged.payload));
  assert.equal(t.items[1].when, 1);
  assert.equal('when' in t.items[0], false);
  assert.deepEqual(texts(t), ['one and two', 'three to five']);
});

test('a boundary whose run condition differs needs no reason, and the table says so', () => {
  const t = ok(driveSteps(original, lf('# S', '1. one and two', '2. three to five (when: 1)', '3. six'), { count: 3 }));
  assert.deepEqual(t.items[1].split, { reason: null, exempt: 'run condition' });
  assert.deepEqual(t.items[2].split, { reason: null, exempt: 'run condition' }, 'the step after a conditional one runs whatever it decides');
});

test('two steps that wait on the same step still need a reason for the boundary between them', () => {
  reject(driveSteps(original, lf('# S', '1. one and two', '2. three (when: 1)', '3. four (when: 1)'), { count: 3 }), /steps\.md step 3 has no reason for the boundary before it/);
});

const badWhen = [
  ['its own number', '2. three (when: 2)'],
  ['a later step', '2. three (when: 3)'],
  ['step zero', '2. three (when: 0)'],
  ['a word', '2. three (when: first)'],
  ['two steps', '2. three (when: 1, 2)'],
  ['nothing', '2. three (when: )'],
];
for (const [label, line] of badWhen) {
  test(`a (when:) naming ${label} is exit 64`, () => {
    reject(driveSteps(original, lf('# S', '1. one and two', line, ...whenTail), { count: 3 }), /steps\.md step 2 \(when: [^)]*\) must name one earlier step of this list by its number/);
  });
}
test('the first step cannot wait on anything', () => {
  reject(driveSteps(original, lf('# S', '1. one and two (when: 1)', ...tail)), /steps\.md step 1 \(when: 1\) must name one earlier step/);
});

test('in a document read as it is, (when: N) is ordinary text', () => {
  const t = ok(drive(lf('# P', '1. a', '2. b (when: 1)'), { heading: 1, count: 2 }));
  assert.deepEqual(texts(t), ['a', 'b (when: 1)']);
  assert.equal('when' in t.items[1], false);
});

test('a user-edited steps.md keeps its (when: N) and loses the mark from its text', () => {
  const staged = stageSteps(original, lf('# S', '1. one and two', '2. three to five (when: 1)'));
  staged.payload.userEdited = true;
  const t = ok(execute(staged.dir, staged.payload));
  assert.equal(t.items[1].when, 1);
  assert.deepEqual(texts(t), ['one and two', 'three to five']);
});

test('(when: N) on a step covering a row the workflow does not call conditional is exit 64, on a conditional row it is taken', () => {
  reject(execute(...(() => { const s = stageWorkflow(lf('# S', '1. one and two (workflow-step: c)', '2. three to five (workflow-step: b) (when: 1)')); return [s.dir, s.payload]; })()),
    /steps\.md step 2 carries \(when: 1\) but covers row b, which the workflow does not declare conditional/);
  const declared = stageWorkflow(lf('# S', '1. one and two (workflow-step: c)', '2. three to five (workflow-step: d) (when: 1)'));
  assert.equal(ok(execute(declared.dir, declared.payload)).items[1].when, 1);
  const worded = stageWorkflow(lf('# S', '1. one and two (workflow-step: c)', '2. three to five (when: 1)'));
  assert.equal(ok(execute(worded.dir, worded.payload)).items[1].when, 1, 'a step with no workflow row is conditional by the request\'s own words');
});
const BUNDLED = (name) => path.join(path.dirname(script), '..', 'workflows', `${name}.md`);
function stageBundled(name, first, second = '2. three to five (split: capacity)', reasonLine = '   split-reason: reads other files') {
  const staged = stageSteps(original, lf('# S', first, second, ...(reasonLine === null ? [] : [reasonLine])));
  staged.payload.workflowSpec = BUNDLED(name);
  return staged;
}

const bundledAccepted = [
  ['dev', 'an ordinary fix in one step', '1. fix it (workflow-step: implement, class-disposition, integration-test)'],
  ['dev', 'a remediation that waits on the review', '1. review it (workflow-step: implementation-review)', '2. fix what it finds (workflow-step: remediate) (when: 1)', null],
  ['research', 'validate and reason as one step', '1. check and organise (workflow-step: validate, reason)'],
  ['research', 'a revision that waits on the challenge', '1. challenge it (workflow-step: challenge)', '2. revise it (workflow-step: revise) (when: 1)', null],
];
for (const [name, label, first, second, reason] of bundledAccepted) {
  test(`the bundled ${name} workflow accepts ${label}`, () => {
    ok(execute(...((s) => [s.dir, s.payload])(stageBundled(name, first, second, reason))));
  });
}

const bundledRefused = [
  ['dev', 'the implementation and its review in one step', '1. do it (workflow-step: implement, implementation-review)', /covers rows implement and implementation-review of the workflow, which it keeps in separate turns/],
  ['dev', 'the design and its review in one step', '1. do it (workflow-step: design, design-review)', /keeps in separate turns/],
  ['dev', 'a docs-sync judgement and its application in one step', '1. do it (workflow-step: docs-sync-judgement, docs-sync-apply)', /keeps in separate turns/],
  ['dev', 'a pinned docs-sync judgement beside the implementation', '1. do it (workflow-step: implement, docs-sync-judgement)', /pins effort ultra, beside its main row implement/],
  ['research', 'gathering and validating in one step', '1. do it (workflow-step: gather, validate)', /covers rows gather and validate of the workflow, which it keeps in separate turns/],
  ['research', 'drafting and challenging in one step', '1. do it (workflow-step: draft, challenge)', /keeps in separate turns/],
  ['research', 'a (when:) on a row the workflow does not call conditional', '1. a (workflow-step: gather)', /carries \(when: 1\) but covers row validate, which the workflow does not declare conditional/, '2. b (workflow-step: validate) (when: 1)'],
];
for (const [name, label, first, pattern, second] of bundledRefused) {
  test(`the bundled ${name} workflow refuses ${label}`, () => {
    const staged = stageBundled(name, first, second, second === undefined ? undefined : null);
    reject(execute(staged.dir, staged.payload), pattern);
  });
}


const scriptsDir = path.dirname(script);

function plan(args) {
  const done = spawnSync(process.execPath, [path.join(scriptsDir, 'delegation_plan.js'), ...args], { encoding: 'utf8', env: { ...process.env, CLAUDE_CODE_SESSION_ID: '', PI_SESSION_ID: '' } });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const ENV_ABSENT = { basic: { state: 'absent' }, pro: { state: 'absent' }, ultra: { state: 'absent' } };
const PRO = { source: 'skill', effort: 'pro', request: '(default profile)', match: 'exact', granularity: 'harness-ref', model: 'pi-claude-agent-sdk/sonnet', thinking: { state: 'fixed', value: 'high' }, resolutionRef: 'host-ref-x', grounds: 'profile pro' };
const AGENT = { name: 'general-purpose', scope: null, state: 'found', effective_scope: null, project_trusted: null, source: 'user', file: 'agents/general-purpose.md', tools: ['read', 'write', 'bash'], disallowedTools: null, model: null, grounds: 'resolve returned general-purpose' };

function launchRun(modes) {
  const dir = path.join(workdir(), 'run');
  fs.mkdirSync(dir);
  const file = path.join(dir, 'todolist.md');
  fs.writeFileSync(file, lf('# Plan', ...modes.map((mode, index) => `${index + 1}. do the ${mode} work`)));
  const keys = modes.map((_, index) => `0${index + 1}`);
  const input = {
    plan: 'r0', approvalRef: 'ap1',
    source: { kind: 'document', file: slashed(file), heading_line: 1 },
    items: modes.map((mode, index) => ({ mode, turns: [keys[index]] })),
    turns: modes.map((mode, index) => ({ key: keys[index], mode, inputs: [], selection: 'pro', effort: 'pro' })),
    groups: keys.map((key) => [key]),
    host: { harness: 'pi', agent: 'general-purpose', deadline: 1800, environment: ENV_ABSENT },
    selections: { pro: PRO }, route: { state: 'available', constraints: null, grounds: 'the native route is listed' }, agents: [AGENT],
  };
  const inputFile = path.join(dir, 'init-input.json');
  fs.writeFileSync(inputFile, JSON.stringify(input));
  const made = plan(['init', '--run', dir, '--input', inputFile]);
  assert.equal(made.status, 0, made.err);
  const hash = /hash=([0-9a-f]{64})/.exec(made.out)[1];
  fs.writeFileSync(path.join(dir, 'approval.md'), 'user message: go');
  const approved = plan(['approve', '--run', dir, '--plan', 'r0', '--hash', hash, '--kind', 'user-plan']);
  assert.equal(approved.status, 0, approved.err);
  return dir;
}

const queued = new Map();

function recordIn(dir, body) {
  const file = path.join(dir, `rec-${++counter}.json`);
  fs.writeFileSync(file, JSON.stringify(body));
  const done = plan(['record', '--run', dir, '--input', file]);
  assert.equal(done.status, 0, `record ${body.kind} failed: ${done.err}`);
  const last = done.out.trim().split('\n').at(-1);
  queued.set(dir, last.startsWith('{"action"') ? JSON.parse(last) : null);
}

function turnOutcome(dir, body, { accept = true } = {}) {
  const waiting = queued.get(dir);
  queued.delete(dir);
  const action = waiting?.action === 'dispatch' ? waiting : JSON.parse(plan(['next', '--run', dir]).out.trim().split('\n')[1]);
  assert.equal(action.action, 'dispatch', JSON.stringify(action));
  const [entry] = action.calls;
  const deliverable = path.join(dir, `${entry.turn}-${entry.mode.replace(/^auto-/, '')}.md`);
  fs.writeFileSync(deliverable, body);
  recordIn(dir, { kind: 'sent', attempt: entry.attempt, call_id: `run-${entry.attempt}-${counter}` });
  recordIn(dir, { kind: 'response', attempt: entry.attempt, reply: lf('did it', `status: ok; file: ${slashed(deliverable)}`) });
  recordIn(dir, { kind: 'judgement', attempt: entry.attempt, accept, reason: accept ? 'meets the item' : 'does not meet the item' });
  return deliverable;
}

function followUp(dir, ...args) {
  const done = spawnSync(process.execPath, [script, 'follow-up', '--run', dir, ...args], { encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr };
}

const VERIFICATION = lf('## Verification', 'ran it');
const PLAN_WITH_LIST = lf('# Plan of the work', '', 'Intro text.', '', '## Steps', '', '1. survey the layout', '2. implement the fix', '3. review the change', '', VERIFICATION);

test('follow-up finds the numbered list of the last accepted plan turn and the heading it stands under', () => {
  const dir = launchRun(['plan', 'execute']);
  const deliverable = turnOutcome(dir, PLAN_WITH_LIST);
  const result = followUp(dir);
  assert.equal(result.status, 0, result.err);
  assert.equal(result.out, `OK follow-up deliverable=${slashed(deliverable)} from=last-accepted-plan lists=1\nlist heading_line=5 items=3 heading=## Steps\n`);
});

test('follow-up names the deliverable the user named instead, by file name or by path', () => {
  const dir = launchRun(['plan', 'plan']);
  const first = turnOutcome(dir, lf('# First', '', '## Steps', '1. a', '2. b'));
  turnOutcome(dir, lf('# Second', '', '## Other steps', '1. c'));
  const byName = followUp(dir, '--name', '01-plan.md');
  assert.equal(byName.out, `OK follow-up deliverable=${slashed(first)} from=named lists=1\nlist heading_line=3 items=2 heading=## Steps\n`);
  const byPath = followUp(dir, '--name', slashed(first));
  assert.equal(byPath.out, byName.out);
  const last = followUp(dir);
  assert.match(last.out, /^OK follow-up deliverable=.*02-plan\.md from=last-accepted-plan lists=1\nlist heading_line=3 items=1 heading=## Other steps\n$/);
});

test('follow-up refuses a name that is no deliverable of the run, and a path outside it', () => {
  const dir = launchRun(['plan']);
  turnOutcome(dir, PLAN_WITH_LIST);
  const missing = followUp(dir, '--name', '09-plan.md');
  assert.equal(missing.status, 1);
  assert.match(missing.err, /09-plan\.md is no deliverable of this run; its deliverables are: .*01-plan\.md/);
  const outside = path.join(workdir(), 'other.md');
  fs.writeFileSync(outside, PLAN_WITH_LIST);
  const elsewhere = followUp(dir, '--name', slashed(outside));
  assert.equal(elsewhere.status, 1);
  assert.match(elsewhere.err, /is no deliverable of this run/);
});

test('follow-up counts the lists outside code fences and the task\'s log region, and none when there is no numbered line', () => {
  const dir = launchRun(['plan']);
  turnOutcome(dir, lf('# Plan', '', '- one', '- two', '', '```', '1. in a fence', '```', '', '<!-- @log:begin -->', '1. in the log', '<!-- @log:end -->'));
  const result = followUp(dir);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /^OK follow-up deliverable=.*01-plan\.md from=last-accepted-plan lists=0\n$/);
});

test('follow-up reports every list when a deliverable holds several and chooses none', () => {
  const dir = launchRun(['plan']);
  turnOutcome(dir, lf('# Plan', '', '## Phase one', '1. a', '2. b', '', '## Phase two', '1. c', '2. d', '3. e'));
  const result = followUp(dir);
  assert.equal(result.status, 0, result.err);
  assert.match(result.out, /lists=2\nlist heading_line=3 items=2 heading=## Phase one\nlist heading_line=7 items=3 heading=## Phase two\n$/);
});

test('a list before any heading belongs to the whole file, heading line 0', () => {
  const dir = launchRun(['plan']);
  turnOutcome(dir, lf('1. a', '2. b'));
  assert.match(followUp(dir).out, /lists=1\nlist heading_line=0 items=2 heading=\(the whole file\)\n$/);
});

test('follow-up ignores a plan turn the parent did not accept and a run with no accepted plan turn names none', () => {
  const dir = launchRun(['plan', 'execute']);
  turnOutcome(dir, PLAN_WITH_LIST, { accept: false });
  const none = followUp(dir);
  assert.equal(none.status, 0, none.err);
  assert.equal(none.out, 'OK follow-up deliverable=none from=none lists=0\n');
  const executeOnly = launchRun(['execute']);
  turnOutcome(executeOnly, PLAN_WITH_LIST);
  assert.equal(followUp(executeOnly).out, 'OK follow-up deliverable=none from=none lists=0\n', 'a turn of another mode is no plan turn');
});

test('follow-up needs a run directory that holds a plan', () => {
  const empty = workdir();
  const noPlan = followUp(empty);
  assert.equal(noPlan.status, 1);
  assert.match(noPlan.err, /holds no plan/);
  const noRun = spawnSync(process.execPath, [script, 'follow-up'], { encoding: 'utf8' });
  assert.equal(noRun.status, 64);
  assert.match(noRun.stderr, /--run is required/);
  assert.match(noRun.stderr, /usage: node task_sources\.js follow-up --run <earlier run dir> \[--name <deliverable>\]/);
});
NODE
