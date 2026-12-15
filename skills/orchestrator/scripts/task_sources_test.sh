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

function call(args, dir = workdir()) {
  const done = spawnSync(process.execPath, [script, ...args], { cwd: dir, encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr, dir, output: path.join(dir, 'r0-task-sources.json') };
}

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

test('the table is written beside the input file whatever the working directory', () => {
  const staged = stage(lf('# Plan', '1. alpha'), { heading: 1 });
  const elsewhere = workdir();
  const res = execute(staged.dir, staged.payload, { cwd: elsewhere });
  ok(res);
  assert.deepEqual(fs.readdirSync(elsewhere), []);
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

test('non-ASCII text is kept byte for byte', () => {
  const doc = lf('# 計画', '', '1. 日本語の手順 — café', '   続き 🚀 naïve', '2. 二番目');
  const t = ok(drive(doc, { heading: 1, count: 2 }));
  assert.deepEqual(texts(t), ['日本語の手順 — café\n   続き 🚀 naïve', '二番目']);
  assert.equal(t.source.sha256, sha(doc));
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

test('a fence closes only on a fence at least as long as the opener', () => {
  const doc = lf('# Plan', '1. a', '````', '```', '2. inside', '````', '2. b');
  assert.deepEqual(texts(ok(drive(doc, { heading: 1, count: 2 }))), ['a\n````\n```\n2. inside\n````', 'b']);
});

test('a backtick opener with a backtick in its info string is not a fence', () => {
  const doc = lf('# Plan', '1. a', '``` `x`', '2. b');
  assert.deepEqual(texts(ok(drive(doc, { heading: 1, count: 2 }))), ['a\n``` `x`', 'b']);
});

test('an unclosed fence runs to the end of the file', () => {
  const doc = lf('# Plan', '1. a', '```', '2. inside', '## Not a heading');
  assert.deepEqual(texts(ok(drive(doc, { heading: 1, count: 1 }))), ['a\n```\n2. inside\n## Not a heading']);
});

const layered = lf('# Top', '', '## Plan', 'prose', '1. a', '2. b', '### Sub', '3. c', '', '## Next', '4. d', '', '# Other', '5. e');

test('a lower-level heading inside the region continues the current item', () => {
  const t = ok(drive(layered, { heading: 3, count: 3 }));
  assert.deepEqual(texts(t), ['a', 'b\n### Sub', 'c']);
});

test('the region stops before the next heading of the same level', () => {
  const t = ok(drive(layered, { heading: 3, count: 3 }));
  assert.equal(t.source.sha256, sha(lf('## Plan', 'prose', '1. a', '2. b', '### Sub', '3. c', '')));
});

test('the region stops before a higher-level heading', () => {
  const t = ok(drive(layered, { heading: 7, count: 1 }));
  assert.deepEqual(texts(t), ['c']);
  assert.equal(t.source.sha256, sha(lf('### Sub', '3. c', '')));
  const second = ok(drive(layered, { heading: 10, count: 1 }));
  assert.deepEqual(texts(second), ['d']);
  assert.equal(second.source.sha256, sha(lf('## Next', '4. d', '')));
});

test('a top-level heading region runs through lower headings to the next top-level heading', () => {
  const t = ok(drive(layered, { heading: 1, count: 4 }));
  assert.deepEqual(texts(t), ['a', 'b\n### Sub', 'c\n\n## Next', 'd']);
  assert.equal(t.source.sha256, sha(lf(...layered.split('\n').slice(0, 12))));
});

test('a region that reaches the end of the file runs to its last line', () => {
  const t = ok(drive(layered, { heading: 13, count: 1 }));
  assert.deepEqual(texts(t), ['e']);
  assert.equal(t.source.sha256, sha(lf('# Other', '5. e')));
});

test('a file without a final newline hashes exactly as written', () => {
  const doc = '# Plan\n1. a';
  const t = ok(drive(doc, { heading: 1, count: 1 }));
  assert.deepEqual(texts(t), ['a']);
  assert.equal(t.source.sha256, sha(doc));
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

test('a region marker inside a code fence does not end the steps', () => {
  const t = ok(drive(lf('# Plan', '1. a', '```', '<!-- @log:begin -->', '```', '2. b'), { heading: 1, count: 2 }));
  assert.deepEqual(texts(t), ['a\n```\n<!-- @log:begin -->\n```', 'b']);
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

test('hash lines that are not ATX headings do not end the region', () => {
  const doc = lf('## Plan', '1. a', '#nospace', '####### seven', '    # indented four', '2. b');
  assert.deepEqual(texts(ok(drive(doc, { heading: 1, count: 2 }))), ['a\n#nospace\n####### seven\n    # indented four', 'b']);
});

test('a heading indented by up to three spaces ends the region', () => {
  const doc = lf('## Plan', '1. a', '   # higher heading', '2. late');
  const t = ok(drive(doc, { heading: 1, count: 1 }));
  assert.deepEqual(texts(t), ['a']);
  assert.equal(t.source.sha256, sha(lf('## Plan', '1. a')));
});

test('an input file with a UTF-8 byte order mark is read', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  ok(execute(staged.dir, '\uFEFF' + JSON.stringify(staged.payload)));
});

const stateCases = [
  ['a heading_line on a line that is not a heading', lf('# Plan', '1. a', '2. b'), { heading: 2, count: 2 }, /heading_line 2 is not an ATX heading outside a code fence/],
  ['a heading_line beyond the end of the file', lf('# Plan', '1. a'), { heading: 99, count: 1 }, /heading_line 99 is not an ATX heading/],
  ['a heading_line on a heading-looking line inside a fence', lf('# Plan', '1. a', '```', '# in fence', '```'), { heading: 4, count: 1 }, /heading_line 4 is not an ATX heading outside a code fence/],
  ['a heading_line on a fence delimiter line', lf('# Plan', '1. a', '```', '```'), { heading: 3, count: 1 }, /heading_line 3 is not an ATX heading/],
  ['fewer item rows than the source holds', lf('# Plan', '1. a', '2. b'), { heading: 1, count: 1 }, /items has 1 entries but the source holds 2 items \(a source with no numbered line is one item\)/],
  ['more item rows than the source holds', lf('# Plan', '1. a', '2. b'), { heading: 1, count: 3 }, /items has 3 entries but the source holds 2 items \(a source with no numbered line is one item\)/],
  ['a source with no text at all', lf('# Plan', '', '  '), { heading: 1, count: 1 }, /items has 1 entries but the source holds 0 items \(a source with no numbered line is one item\)/],
  ['two item rows for a source without numbered lines', lf('Check the notes, then apply them.'), { count: 2 }, /items has 2 entries but the source holds 1 items \(a source with no numbered line is one item\)/],
  ['a source file that does not exist', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: { ...base.source, file: path.join(base.source.file, 'missing.md') } }) }, /cannot read source file/],
];

const shapeCases = [
  ['a negative heading_line', lf('# Plan', '1. a'), { heading: -1, count: 1 }, /heading_line must be an integer of 0 or more/],
  ['a fractional heading_line', lf('# Plan', '1. a'), { heading: 1.5, count: 1 }, /heading_line must be an integer/],
  ['a string heading_line', lf('# Plan', '1. a'), { heading: '1', count: 1 }, /heading_line must be an integer/],
  ['an input that is a JSON array', lf('# Plan', '1. a'), { heading: 1, input: () => '[]' }, /input must be a JSON object/],
  ['an input that is JSON null', lf('# Plan', '1. a'), { heading: 1, input: () => 'null' }, /input must be a JSON object/],
  ['an input that is a JSON string', lf('# Plan', '1. a'), { heading: 1, input: () => '"x"' }, /input must be a JSON object/],
  ['an item shape error beside a source file that cannot be read', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: { ...base.source, file: path.join(base.source.file, 'missing.md') }, items: [{ mode: '', turns: ['01'] }] }) }, /item 1 needs a non-empty mode string/],
  ['an empty turns array', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: [] }] }, /item 1 needs a non-empty turns array/],
  ['a missing turns array', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute' }] }, /item 1 needs a non-empty turns array/],
  ['a non-string turn key', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: [1] }] }, /empty or non-string turn key/],
  ['an empty turn key', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: ['01', ''] }] }, /empty or non-string turn key/],
  ['a duplicate turn key inside one item', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: ['01', '01'] }] }, /item 1 repeats turn key 01/],
  ['a turn key under two items', lf('# Plan', '1. a', '2. b'), { heading: 1, rows: [{ mode: 'auto-execute', turns: ['01'] }, { mode: 'auto-execute', turns: ['02', '01'] }] }, /turn key 01 appears under items 1 and 2/],
  ['an empty mode', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: '', turns: ['01'] }] }, /item 1 needs a non-empty mode string/],
  ['a non-string mode', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 3, turns: ['01'] }] }, /item 1 needs a non-empty mode string/],
  ['a missing mode', lf('# Plan', '1. a'), { heading: 1, rows: [{ turns: ['01'] }] }, /item 1 needs a non-empty mode string/],
  ['an empty items array', lf('# Plan', '1. a'), { heading: 1, rows: [] }, /items must be a non-empty array/],
  ['an items value that is not an array', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, items: 'x' }) }, /items must be a non-empty array/],
  ['a row that is not an object', lf('# Plan', '1. a'), { heading: 1, rows: ['x'] }, /item 1 must be an object/],
  ['a text field', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, text: 'a' }) }, /input field "text" is not accepted: the item text is taken from the source/],
  ['a text field on an item row', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: ['01'], text: 'a' }] }, /item 1 field "text" is not accepted: the item text is taken from the source/],
  ['a next field', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, next: [{ item: 1, text: 'a' }] }) }, /input field "next" is not accepted/],
  ['a prior field', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, prior: {} }) }, /input field "prior" is not accepted/],
  ['a remaining field', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, remaining: [] }) }, /input field "remaining" is not accepted/],
  ['the origin human', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, origin: 'human' }) }, /origin must be "initial"\n/],
  ['the origin model', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, origin: 'model' }) }, /origin must be "initial"/],
  ['a missing origin', lf('# Plan', '1. a'), { heading: 1, input: ({ origin, ...rest }) => rest }, /origin must be "initial"/],
  ['an unknown source kind', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: { ...base.source, kind: 'url' } }) }, /unknown source kind "url"/],
  ['a source that is not an object', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: 'x' }) }, /source must be an object/],
  ['a relative source file', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: { ...base.source, file: 'source.md' } }) }, /source file must be an absolute path/],
  ['a missing heading_line on a document source', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: { kind: 'document', file: base.source.file } }) }, /heading_line must be an integer/],
  ['an unknown source field', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, source: { ...base.source, extra: 1 } }) }, /source has an unknown field "extra"/],
  ['an unknown input field', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, extra: 1 }) }, /input has an unknown field "extra"/],
  ['an unknown item field', lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: 'auto-execute', turns: ['01'], item: 1 }] }, /item 1 has an unknown field "item"/],
  ['a plan with a path separator', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, plan: '../r0' }) }, /plan must be a plain name/],
  ['an empty approvalRef', lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, approvalRef: ' ' }) }, /approvalRef must be a non-empty string/],
];

for (const [name, doc, options, pattern] of stateCases) {
  test(`refuses ${name}`, () => refuse(drive(doc, options), pattern));
}

for (const [name, doc, options, pattern] of shapeCases) {
  test(`rejects ${name}`, () => reject(drive(doc, options), pattern));
}

test('rejects an input that is not JSON', () => {
  reject(execute(workdir(), '{not json'), /cannot read input: not valid JSON/);
});

test('rejects an empty input file', () => {
  reject(execute(workdir(), ''), /cannot read input: not valid JSON/);
});

test('rejects an input file that does not exist', () => {
  const dir = workdir();
  const res = call([path.join(dir, 'absent.json')], dir);
  reject(res, /cannot read input: ENOENT/);
  assert.deepEqual(fs.readdirSync(dir), []);
});

test('rejects an input path that is a directory', () => {
  const dir = workdir();
  const folder = path.join(dir, 'folder.json');
  fs.mkdirSync(folder);
  reject(call([folder], dir), /cannot read input: EISDIR/);
});

test('rejects a call without any argument', () => {
  reject(call([]), /wrong number of arguments/);
});

test('rejects a call with two arguments', () => {
  const dir = workdir();
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const inputFile = path.join(staged.dir, 'input.json');
  fs.writeFileSync(inputFile, JSON.stringify(staged.payload));
  const res = call([inputFile, inputFile], dir);
  reject(res, /wrong number of arguments/);
  assert.deepEqual(fs.readdirSync(staged.dir).sort(), ['input.json', 'source.md']);
});

test('a rejected run leaves nothing but its input behind', () => {
  const res = drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: '', turns: ['01'] }] });
  assert.equal(res.status, 64);
  assert.deepEqual(fs.readdirSync(res.dir).sort(), ['input.json', 'source.md']);
});

function inject(hookSource, staged = stage(lf('# Plan', '1. a'), { heading: 1 })) {
  const hook = path.join(staged.dir, 'hook.js');
  fs.writeFileSync(hook, hookSource);
  const inputFile = path.join(staged.dir, 'input.json');
  fs.writeFileSync(inputFile, JSON.stringify(staged.payload));
  const done = spawnSync(process.execPath, ['--require', hook, script, inputFile], { cwd: staged.dir, encoding: 'utf8' });
  return { status: done.status, out: done.stdout, err: done.stderr, dir: staged.dir, output: path.join(staged.dir, 'r0-task-sources.json') };
}

test('an unexpected exception exits as an internal error, not as a refusal or a usage error', () => {
  const res = inject("require('node:crypto').createHash = () => { throw new TypeError('injected defect'); };\n");
  assert.equal(res.status, 70, res.out);
  assert.equal(res.out, '');
  assert.match(res.err, /^task_sources: internal error: [^\n]*injected defect[^\n]*\n$/);
  assert.equal(fs.existsSync(res.output), false);
});

test('refuses when the output file cannot be created', () => {
  const res = inject("const fs = require('node:fs'); const open = fs.openSync; fs.openSync = (file, flags, ...rest) => { if (flags === 'wx') throw Object.assign(new Error('denied'), { code: 'EACCES' }); return open(file, flags, ...rest); };\n");
  refuse(res, /^task_sources: cannot create output file: EACCES\n$/);
});

test('refuses when the output file cannot be written and leaves no table behind', () => {
  const res = inject("require('node:fs').writeFileSync = () => { throw Object.assign(new Error('full'), { code: 'ENOSPC' }); };\n");
  refuse(res, /^task_sources: cannot write output file: ENOSPC\n$/);
  assert.deepEqual(fs.readdirSync(res.dir).sort(), ['hook.js', 'input.json', 'source.md']);
});

test('a plan name with a path separator writes nothing outside the input directory', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1, input: (base) => ({ ...base, plan: '../r0' }) });
  execute(staged.dir, staged.payload);
  assert.equal(fs.existsSync(path.join(root, 'r0-task-sources.json')), false);
});

test('an existing output file is refused and left byte-identical', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const target = path.join(staged.dir, 'r0-task-sources.json');
  const before = Buffer.from('keep me\r\n\u0000\u00e9');
  fs.writeFileSync(target, before);
  const res = execute(staged.dir, staged.payload);
  assert.equal(res.status, 1);
  assert.equal(res.out, '');
  assert.match(res.err, /^task_sources: output file already exists: .*r0-task-sources\.json\n$/);
  assert.equal(Buffer.compare(fs.readFileSync(target), before), 0);
});

test('a second run that would write the identical table succeeds and leaves the file untouched', () => {
  const staged = stage(lf('# Plan', '1. a', '2. b'), { heading: 1, count: 2 });
  const first = execute(staged.dir, staged.payload);
  ok(first);
  const aged = new Date('2020-01-01T00:00:00Z');
  fs.utimesSync(first.output, aged, aged);
  const written = fs.readFileSync(first.output);
  const mtime = fs.statSync(first.output).mtimeMs;
  const second = execute(staged.dir, staged.payload);
  ok(second);
  assert.equal(second.out, first.out);
  assert.equal(Buffer.compare(fs.readFileSync(first.output), written), 0);
  assert.equal(fs.statSync(first.output).mtimeMs, mtime, 'the identical table is returned, never rewritten');
  assert.deepEqual(fs.readdirSync(staged.dir).sort(), ['input.json', 'r0-task-sources.json', 'source.md']);
});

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

test('a second run with a different approval reference, mode or turn key is refused and the table is unchanged', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const first = execute(staged.dir, staged.payload);
  ok(first);
  const written = fs.readFileSync(first.output);
  const variants = [
    { ...staged.payload, approvalRef: 'ap2' },
    { ...staged.payload, items: [{ mode: 'auto-plan', turns: ['01'] }] },
    { ...staged.payload, items: [{ mode: 'auto-execute', turns: ['01', '01a'] }] },
  ];
  for (const variant of variants) {
    refuseExisting(execute(staged.dir, variant));
    assert.equal(Buffer.compare(fs.readFileSync(first.output), written), 0);
  }
});

test('an existing file that differs from the table in any byte is refused and left as it was', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const first = execute(staged.dir, staged.payload);
  ok(first);
  const text = fs.readFileSync(first.output, 'utf8');
  const variants = [
    text.slice(0, -1),
    text + '\n',
    text.slice(0, -1) + '\r\n',
    JSON.stringify(JSON.parse(text), null, 2) + '\n',
    '\uFEFF' + text,
    '',
  ];
  for (const variant of variants) {
    fs.writeFileSync(first.output, variant);
    refuseExisting(execute(staged.dir, staged.payload));
    assert.equal(fs.readFileSync(first.output, 'utf8'), variant, JSON.stringify(variant));
  }
});

test('a directory at the output path is refused and left in place', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const target = path.join(staged.dir, 'r0-task-sources.json');
  fs.mkdirSync(target);
  fs.writeFileSync(path.join(target, 'keep.txt'), 'x');
  refuseExisting(execute(staged.dir, staged.payload));
  assert.deepEqual(fs.readdirSync(target), ['keep.txt']);
});

test('a symbolic link at the output path is refused even when its target holds the identical table', (t) => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const first = execute(staged.dir, staged.payload);
  ok(first);
  const real = path.join(staged.dir, 'real.json');
  fs.renameSync(first.output, real);
  try {
    fs.symlinkSync(real, first.output, 'file');
  } catch (error) {
    t.skip(`symbolic links are unavailable: ${error.code}`);
    return;
  }
  refuseExisting(execute(staged.dir, staged.payload));
  assert.equal(fs.lstatSync(first.output).isSymbolicLink(), true);
});

test('a second run is refused when the existing table cannot be read', () => {
  const staged = stage(lf('# Plan', '1. a'), { heading: 1 });
  const first = execute(staged.dir, staged.payload);
  ok(first);
  const written = fs.readFileSync(first.output);
  const res = inject("const fs = require('node:fs'); const read = fs.readFileSync; fs.readFileSync = (file, ...rest) => { if (String(file).endsWith('-task-sources.json')) throw Object.assign(new Error('denied'), { code: 'EACCES' }); return read(file, ...rest); };\n", staged);
  refuseExisting(res);
  assert.equal(Buffer.compare(fs.readFileSync(first.output), written), 0);
});

test('a refused run leaves no table behind', () => {
  const res = drive(lf('# Plan', '1. a', '2. b'), { heading: 1, count: 1 });
  assert.equal(res.status, 1);
  assert.deepEqual(fs.readdirSync(res.dir).sort(), ['input.json', 'source.md']);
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

test('a CRLF copy of a task file gives the same items and sha256 for taskflow-next-steps', () => {
  const { report, tasks } = flowRoot(stepsTask);
  const copy = path.join(tasks, 'crlf-copy.md');
  fs.writeFileSync(copy, crlf(stepsTask));
  const t = ok(flowRun(slashed(copy), 4));
  assert.deepEqual(texts(t), report.items);
  assert.equal(t.source.sha256, report.sha256);
});

test('taskflow-next-steps refuses a count that differs from the Next Steps items', () => {
  const { report } = flowRoot(stepsTask);
  refuse(flowRun(report.task, 3), /items has 3 entries but the source holds 4 items \(a source with no numbered line is one item\)/);
});

test('taskflow-next-steps refuses a task file without a Next Steps section', () => {
  const { tasks } = flowRoot(stepsTask);
  const bare = path.join(tasks, 'bare.md');
  fs.writeFileSync(bare, lf('# Task', '', '## Goal', '', '1. a'));
  refuse(flowRun(slashed(bare), 1), /no usable Next Steps \(no-next-steps\)/);
});

test('taskflow-next-steps refuses a Next Steps section without items', () => {
  const { tasks } = flowRoot(stepsTask);
  const empty = path.join(tasks, 'empty.md');
  fs.writeFileSync(empty, lf('# Task', '', '## Next Steps', '', 'prose only'));
  refuse(flowRun(slashed(empty), 1), /no usable Next Steps \(empty-next-steps\)/);
});

test('taskflow-next-steps refuses a task file that does not exist', () => {
  const { tasks } = flowRoot(stepsTask);
  refuse(flowRun(slashed(path.join(tasks, 'missing.md')), 1), /cannot read source file/);
});

test('taskflow-next-steps rejects a heading_line', () => {
  const { report } = flowRoot(stepsTask);
  reject(flowRun(report.task, 4, { heading_line: 0 }), /source has an unknown field "heading_line"/);
});

const interactiveModes = ['ask', 'discuss', 'brainstorm', 'organize', 'explain'];
const autonomousModes = ['survey', 'plan', 'execute', 'debug', 'review-process', 'review-dev', 'review-doc', 'auto-survey', 'auto-plan', 'auto-execute'];

test('an interactive item is a row with an empty turns array beside rows that keep their turns', () => {
  const staged = stage(lf('# Plan', '1. survey it', '2. discuss the options', '3. build it'), {
    heading: 1, rows: [{ mode: 'survey', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'execute', turns: ['02', '03'] }],
  });
  const t = ok(execute(staged.dir, staged.payload));
  assert.deepEqual(t.items.map((row) => [row.item, row.mode, row.turns]), [[1, 'survey', ['01']], [2, 'discuss', []], [3, 'execute', ['02', '03']]]);
  assert.deepEqual(Object.keys(t.items[1]), ['item', 'text', 'mode', 'turns', 'source', 'evidence']);
  assert.deepEqual([t.items[1].text, t.items[1].source, t.items[1].evidence], ['discuss the options', 'user', { approvalRef: 'ap1' }]);
});

test('an item only route-parent turns carry has a null mode and keeps its turns', () => {
  const staged = stage(lf('# Plan', '1. build it', '2. commit it'), { heading: 1, rows: [{ mode: 'execute', turns: ['01'] }, { mode: null, turns: ['02'] }] });
  assert.deepEqual(ok(execute(staged.dir, staged.payload)).items.map((row) => [row.mode, row.turns]), [['execute', ['01']], [null, ['02']]]);
});

test('a null-mode item still needs its turns', () => {
  reject(drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode: null, turns: [] }] }), /item 1 needs a non-empty turns array/);
});

test('a source table of interactive items only is accepted', () => {
  const staged = stage(lf('# Plan', '1. ask about it', '2. explain it'), { heading: 1, rows: [{ mode: 'ask', turns: [] }, { mode: 'explain', turns: [] }] });
  assert.deepEqual(ok(execute(staged.dir, staged.payload)).items.map((row) => row.turns), [[], []]);
});

for (const mode of interactiveModes) {
  test(`the interactive mode ${mode} takes an empty turns array`, () => {
    const t = ok(drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode, turns: [] }] }));
    assert.deepEqual(t.items[0].turns, []);
  });
  test(`rejects the interactive mode ${mode} with a turn key`, () => {
    reject(drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode, turns: ['01'] }] }), new RegExp(`item 1 is the interactive mode ${mode}: its turns must be an empty array`));
  });
  test(`rejects the interactive mode ${mode} without a turns array`, () => {
    reject(drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode }] }), /is the interactive mode .*: its turns must be an empty array/);
  });
}

for (const mode of autonomousModes) {
  test(`rejects the autonomous mode ${mode} with an empty turns array`, () => {
    reject(drive(lf('# Plan', '1. a'), { heading: 1, rows: [{ mode, turns: [] }] }), /item 1 needs a non-empty turns array/);
  });
}

function mutantScript(original, replacement) {
  const dir = workdir();
  for (const name of ['task_sources.js', 'gate_util.js', 'taskflow_pj.js']) {
    fs.copyFileSync(path.join(path.dirname(script), name), path.join(dir, name));
  }
  const file = path.join(dir, 'task_sources.js');
  const source = fs.readFileSync(file, 'utf8');
  assert.equal(source.includes(original), true, 'the mutation target is absent from task_sources.js');
  fs.writeFileSync(file, source.replace(original, replacement));
  return file;
}

const request = lf('Check the rollout notes, and if they pass,', '  apply the changes to the design note.');
const requestText = 'Check the rollout notes, and if they pass,\n  apply the changes to the design note.';

test('a source with no numbered line is one item holding its text', () => {
  const t = ok(drive(request));
  assert.deepEqual(texts(t), [requestText]);
  assert.equal(t.source.sha256, sha(request));
  assert.deepEqual(t.items[0], { item: 1, text: requestText, mode: 'auto-execute', turns: ['01'], source: 'user', evidence: { approvalRef: 'ap1' } });
});

test('the one item of a source without numbered lines is the same for CRLF text', () => {
  assert.deepEqual(texts(ok(drive(crlf(request)))), [requestText]);
});

test('blank lines around the text of a source without numbered lines are not part of the item', () => {
  assert.deepEqual(texts(ok(drive(lf('', '  ', 'one request', '', '  ')))), ['one request']);
});

test('a fenced block of a source without numbered lines stays in the item verbatim', () => {
  const doc = lf('Run this', '```', '1. not an item', '```');
  assert.deepEqual(texts(ok(drive(doc))), ['Run this\n```\n1. not an item\n```']);
});

test('a heading-scoped source without numbered lines is one item holding the text under the heading', () => {
  const t = ok(drive(lf('# Other', '1. unrelated', '# Request', 'one request', '# After', '2. unrelated'), { heading: 3 }));
  assert.deepEqual(texts(t), ['one request']);
});

test('a source with numbered lines still holds only its numbered items, whatever prose precedes them', () => {
  assert.deepEqual(texts(ok(drive(lf('prose before the steps', '1. a', '2. b'), { count: 2 }))), ['a', 'b']);
});

test('a taskflow Next Steps section without numbered steps is still refused', () => {
  const dir = workdir();
  const task = path.join(dir, 'task.md');
  fs.writeFileSync(task, lf('# Task', '', '## Next Steps', '', 'a request in prose', ''));
  const payload = { plan: 'r0', approvalRef: 'ap1', origin: 'initial', source: { kind: 'taskflow-next-steps', file: task }, items: rowsOf(1) };
  refuse(execute(dir, payload), /the task file has no usable Next Steps \(empty-next-steps\)/);
});

test('control: without the whole-text rule a source without numbered lines is refused', () => {
  const bin = mutantScript('if (items.length === 0 && !bulleted) {', 'if (false) {');
  const staged = stage(request);
  refuse(execute(staged.dir, staged.payload, { bin }), /items has 1 entries but the source holds 0 items \(a source with no numbered line is one item\)/);
});

const bulletedRequest = lf('Fix these:', '- the first', '- the second');
const bulletRefusal = /the source has list lines but no numbered line: number the steps, or launch again with --plan to have them designed/;

test('a source with bullet lines and no numbered line is refused, whatever the item row count', () => {
  refuse(drive(bulletedRequest), bulletRefusal);
  refuse(drive(bulletedRequest, { count: 2 }), bulletRefusal);
});

test('a heading-scoped source with bullet lines and no numbered line is refused', () => {
  const staged = stage(lf('# Request', '* one', '# After'), { heading: 1 });
  refuse(execute(staged.dir, staged.payload), bulletRefusal);
});

test('bullet lines inside a fenced block do not stop a source from being one item', () => {
  const doc = lf('Run this', '```', '- not a list', '```');
  assert.deepEqual(texts(ok(drive(doc))), ['Run this\n```\n- not a list\n```']);
});

test('a rule line and a dash without a space after it are not list lines', () => {
  assert.deepEqual(texts(ok(drive(lf('One request', '---', '-no space', '+1 more')))), ['One request\n---\n-no space\n+1 more']);
});

test('a source with bullet lines and numbered lines keeps only its numbered items', () => {
  assert.deepEqual(texts(ok(drive(lf('- context', '1. a', '2. b'), { count: 2 }))), ['a', 'b']);
});

test('control: without the list-line condition a bulleted source is one item', () => {
  const bin = mutantScript('if (!marks[i].fenced && LIST_LINE_RE.test(lines[i].text)) bulleted = true;', 'if (false) bulleted = true;');
  const staged = stage(bulletedRequest);
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 1);
});

test('a turn key still counts as owned when an interactive row sits between its two owners', () => {
  const staged = stage(lf('# Plan', '1. a', '2. discuss', '3. b'), {
    heading: 1, rows: [{ mode: 'execute', turns: ['01'] }, { mode: 'discuss', turns: [] }, { mode: 'execute', turns: ['01'] }],
  });
  reject(execute(staged.dir, staged.payload), /turn key 01 appears under items 1 and 3/);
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

test('from.sha256 equals the sha256 the same document gives as the source itself', () => {
  const layeredDoc = lf('# Top', '## Plan', '1. a', '2. b', '## Other', '3. c');
  const plain = ok(drive(layeredDoc, { heading: 2, count: 2 }));
  const t = ok(driveSteps(layeredDoc, lf('1. a and b'), { heading: 0, fromHeading: 2, count: 1 }));
  assert.equal(t.source.from.sha256, plain.source.sha256);
  assert.equal(t.source.from.items, 2);
  assert.equal(t.source.sha256, sha(lf('1. a and b')));
});

test('a document with no numbered line counts as one original item', () => {
  const t = ok(driveSteps(lf('Do the thing', 'in two parts'), lf('1. part one', '2. part two (split: context)', '   split-reason: reads other files'), { heading: 0, fromHeading: 0 }));
  assert.equal(t.source.from.items, 1);
});

test('a bulleted document is a valid original and counts no numbered line', () => {
  const t = ok(driveSteps(lf('- a', '- b'), lf('1. a', '2. b (split: context)', '   split-reason: reads other files'), { heading: 0, fromHeading: 0 }));
  assert.equal(t.source.from.items, 0);
});

test('a steps.md that stays beside the input is read whatever the working directory', () => {
  const staged = stageSteps(original, written);
  ok(execute(staged.dir, staged.payload, { cwd: workdir() }));
});

test('a repeated run with unchanged files reports the same OK and rewrites nothing', () => {
  const staged = stageSteps(original, written);
  ok(execute(staged.dir, staged.payload));
  const before = fs.statSync(path.join(staged.dir, 'r0-task-sources.json')).mtimeMs;
  ok(execute(staged.dir, staged.payload));
  assert.equal(fs.statSync(path.join(staged.dir, 'r0-task-sources.json')).mtimeMs, before);
});

const markedOriginal = lf('# Plan', '', '1. (model: opus) one', '2. (pj: proj) two (thinking: high)', '3. auto-plan three', '4. (workflow-step: build) four', '5. five (agent: reviewer)');

test('the marks of the original first lines are recorded in order with their item', () => {
  const t = ok(driveSteps(markedOriginal, lf('# S', '1. everything'), { count: 1 }));
  assert.deepEqual(t.source.from.marks, [
    { item: 1, mark: '(model: opus)' }, { item: 2, mark: '(pj: proj)' }, { item: 2, mark: '(thinking: high)' },
    { item: 3, mark: 'mode auto-plan' }, { item: 4, mark: '(workflow-step: build)' }, { item: 5, mark: '(agent: reviewer)' },
  ]);
});

test('a step may carry any mark the document carries, whatever the spacing, and on any number of steps', () => {
  const steps = lf('# S', '1. (model:  opus) one', '2. (model: opus) again and ( pj : proj ) too (split: context)', '   split-reason: reads other files', '3. auto-plan three (from: 3)');
  const t = ok(driveSteps(markedOriginal, steps, { count: 3 }));
  assert.equal(t.items.length, 3);
});

const autoOriginal = lf('# Plan', '1. auto-execute fix a', '2. review b');
const autoSteps = (...steps) => lf('# S', ...steps);
const splitTwo = ['   split-reason: reads other files'];

test('a step that carries an auto mode must name the document items it comes from', () => {
  reject(driveSteps(autoOriginal, autoSteps('1. fix a', '2. auto-execute review b (split: context)', ...splitTwo), { count: 2 }), /steps\.md step 2 carries mode auto-execute but names no origin/);
});

test('a step may not carry an auto mode that the item it comes from does not carry', () => {
  reject(driveSteps(autoOriginal, autoSteps('1. fix a', '2. auto-execute review b (from: 2) (split: context)', ...splitTwo), { count: 2 }), /steps\.md step 2 carries mode auto-execute, which document item 2 does not/);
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
  ['an item number past the document', '(from: 3)'], ['item number zero', '(from: 0)'], ['numbers out of order', '(from: 2, 1)'],
  ['a number twice', '(from: 1, 1)'], ['an empty list', '(from: )'], ['a word', '(from: first)'],
];
for (const [label, mark] of badOrigins) {
  test(`a step with ${label} in its origin is rejected`, () => {
    reject(driveSteps(autoOriginal, autoSteps(`1. fix a ${mark}`), { count: 1 }), /steps\.md step 1 \(from: \.\.\.\) must list document item numbers/);
  });
}

test('an origin on a step without any mark is recorded too, and a step with neither gets no origins field', () => {
  const t = ok(driveSteps(lf('# Plan', '1. one', '2. two'), lf('# S', '1. one (from: 1)', '2. two (split: context)', '   split-reason: reads other files'), { count: 2 }));
  assert.deepEqual(t.items[0].origins, [1]);
  assert.equal('origins' in t.items[1], false);
});

const basisOriginal = lf('# Plan', '1. one', '2. two');
const basisSplit = ['   split-reason: reads other files'];

test('a basis on a step is recorded as answer tokens beside the origin and is not part of the step text', () => {
  const t = ok(driveSteps(basisOriginal, lf('# S', '1. redo one (basis: gate:carried:02, decision:02a#1) (from: 1)', '2. two (basis: interrupt) (split: context)', ...basisSplit), { count: 2 }));
  assert.deepEqual(t.items[0].bases, ['gate:carried:02', 'decision:02a#1']);
  assert.deepEqual(t.items[0].origins, [1]);
  assert.deepEqual(t.items[1].bases, ['interrupt']);
  assert.equal('origins' in t.items[1], false);
  assert.deepEqual(texts(t), ['redo one', 'two']);
  const plain = ok(driveSteps(basisOriginal, lf('# S', '1. one (from: 1)', '2. two (from: 2) (split: context)', ...basisSplit), { count: 2 }));
  assert.equal('bases' in plain.items[0], false);
});

const badBases = [
  ['an empty list', '(basis: )'], ['a word', '(basis: first)'], ['a gate with no id', '(basis: gate:)'], ['a decision with no attempt', '(basis: decision:)'],
  ['a token twice', '(basis: interrupt, interrupt)'], ['an empty entry', '(basis: interrupt,)'], ['a space inside a token', '(basis: gate: 02)'],
];
for (const [label, mark] of badBases) {
  test(`a step with ${label} in its basis is rejected`, () => {
    reject(driveSteps(basisOriginal, lf('# S', `1. one ${mark}`), { count: 1 }), /steps\.md step 1 \(basis: \.\.\.\) must list answer tokens/);
  });
}

test('control: without the origin mark check a step takes an auto mode from an item that lacks it', () => {
  const bin = mutantScript('if (missing !== undefined) invalid(`${label} carries ${mark}, which document item', 'if (false) invalid(`${label} carries ${mark}, which document item');
  const staged = stageSteps(autoOriginal, autoSteps('1. fix a', '2. auto-execute review b (from: 2) (split: context)', ...splitTwo), { count: 2 });
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 2);
});

const addedMarks = [
  ['a model', '(model: haiku)'], ['a model under another case', '(model: Opus)'], ['an agent', '(agent: worker)'],
  ['a pj', '(pj: other)'], ['a thinking level', '(thinking: low)'], ['a workflow step', '(workflow-step: review)'], ['an auto mode', 'auto-execute'],
];
for (const [label, token] of addedMarks) {
  test(`a step that adds ${label} the document does not carry is rejected`, () => {
    reject(driveSteps(markedOriginal, lf('# S', `1. ${token} everything`), { count: 1 }), /steps\.md step 1 carries .*the document's steps do not/);
  });
}

test('the rejection names the step and the mark', () => {
  reject(driveSteps(markedOriginal, lf('# S', '1. one', '2. two (model: haiku)'), { count: 2 }), /steps\.md step 2 carries \(model: haiku\)/);
});

test('a mark on a continuation line of a step is not metadata and is not checked', () => {
  ok(driveSteps(lf('# Plan', '1. one'), lf('# S', '1. one', '   run with (model: haiku) in prose'), { count: 1 }));
});

test('a heading inside a step is rejected with its line number', () => {
  reject(driveSteps(original, lf('# Steps', '', '1. one and two', '### Part', '2. three to five (split: context)', '   split-reason: reads other files')), /steps\.md step 1 holds a heading line \(line 4\)/);
});

test('a heading above the list is rejected when heading_line is 0 and the list sits under a deeper heading', () => {
  reject(driveSteps(original, lf('1. a', '## Part', '2. b'), { heading: 0 }), /step 1 holds a heading line \(line 2\)/);
});

test('a heading above the first step is not inside any step', () => {
  ok(driveSteps(original, lf('# Steps', '', '1. one and two', '2. three to five (split: context)', '   split-reason: reads other files'), { heading: 0 }));
});

test('a heading in a code fence of a step is not a heading', () => {
  ok(driveSteps(original, lf('# Steps', '1. one', '   ```', '# not a heading', '   ```', '2. two (split: context)', '   split-reason: reads other files')));
});

test('a steps.md with no numbered line and a heading in its body is rejected', () => {
  reject(driveSteps(original, lf('# Steps', 'prose', '## Part', 'more'), { count: 1 }), /step 1 holds a heading line \(line 3\)/);
});

test('a step count that differs from items is exit 64 for steps.md and exit 1 for a document as it is', () => {
  reject(driveSteps(original, written, { count: 3 }), /items has 3 entries but the source holds 2 items/);
  refuse(drive(lf('# Plan', '1. a', '2. b'), { heading: 1, count: 3 }), /items has 3 entries but the source holds 2 items/);
});

test('a steps.md that holds bullet lines and no numbered line is rejected', () => {
  reject(driveSteps(original, lf('- a', '- b'), { heading: 0, count: 1 }), /steps\.md: the source has list lines but no numbered line/);
});

test('a missing steps.md is rejected before anything is read', () => {
  reject(driveSteps(original, null), /: the run directory holds no steps\.md: a steps\.md source names the file step_design\.js reply writes$/m);
});

test('a steps.md without from is rejected', () => {
  reject(driveSteps(original, written, { omitFrom: true }), /needs "from"/);
});

test('from on a source that is not steps.md beside the input is rejected', () => {
  const staged = stageSteps(original, written, { stepsName: 'other.md' });
  reject(execute(staged.dir, staged.payload), /accepted only for steps\.md beside the input file/);
});

test('from on a steps.md in another directory is rejected, and a steps.md elsewhere without from is a plain document', () => {
  const staged = stageSteps(original, written);
  const elsewhere = path.join(workdir(), 'steps.md');
  fs.writeFileSync(elsewhere, written);
  staged.payload.source.file = elsewhere;
  reject(execute(staged.dir, staged.payload), /accepted only for steps\.md beside the input file/);
  delete staged.payload.source.from;
  ok(execute(staged.dir, staged.payload));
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
  ['an unknown field', (dir) => ({ file: path.join(dir, 'document.md'), heading_line: 1, sha256: 'x' }), /source\.from has an unknown field "sha256"/],
  ['a text field', (dir) => ({ file: path.join(dir, 'document.md'), heading_line: 1, text: 'x' }), /source\.from field "text" is not accepted/],
];
for (const [label, make, pattern] of badFrom) {
  test(`from with ${label} is rejected`, () => {
    const staged = stageSteps(original, written);
    staged.payload.source.from = make(staged.dir);
    reject(execute(staged.dir, staged.payload), pattern);
  });
}

test('a from document that cannot be read, or a from heading that is not a heading, is a refusal', () => {
  refuse(driveSteps(original, written, { fromFile: path.join(workdir(), 'absent.md') }), /cannot read source file/);
  refuse(driveSteps(original, written, { fromHeading: 2 }), /heading_line 2 is not an ATX heading/);
});

test('control: without the heading check a step that holds a heading is accepted', () => {
  const bin = mutantScript('const stray = found.headings.findIndex((lines) => lines.length > 0);', 'const stray = -1;');
  const staged = stageSteps(original, lf('# Steps', '', '1. one and two', '### Part', '2. three to five (split: context)', '   split-reason: reads other files'));
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 2);
});

test('control: without the mark check a step that adds a model is accepted', () => {
  const bin = mutantScript('if (carried.has(mark)) return false;', 'return false;');
  const staged = stageSteps(original, lf('# S', '1. (model: haiku) one and two'), { count: 1 });
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 1);
});

test('control: without the exit-64 count check a wrong step count is a refusal', () => {
  const bin = mutantScript('if (steps) invalid(message);', '');
  const staged = stageSteps(original, written, { count: 3 });
  const res = execute(staged.dir, staged.payload, { bin });
  assert.equal(res.status, 1);
});

test('control: without the from requirement a steps.md without from is read as a plain document', () => {
  const bin = mutantScript('if (ownSteps && source.from === undefined) {', 'if (false) {');
  const staged = stageSteps(original, written, { omitFrom: true });
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).source.from, undefined);
});

test('control: from.sha256 is the document hash, not the steps hash', () => {
  const bin = mutantScript('sha256: original.sha256', 'sha256: found.sha256');
  const staged = stageSteps(original, written);
  assert.notEqual(ok(execute(staged.dir, staged.payload, { bin })).source.from.sha256, sha(original));
});
const withReason = (mark, reasonLine, first = '1. one and two') => lf('# Steps', '', first, `2. three to five${mark}`, reasonLine);
const boundaryAccepted = [
  ['deliverable', ' (split: deliverable)', '   split-reason: new: review notes; previous: patch'],
  ['context', ' (split: context)', '   split-reason: reads only the last three files'],
  ['parallel', ' (split: parallel)', '   split-reason: 1, runs beside it and saves a quarter of an hour'],
  ['deadline', ' (split: deadline)', '   split-reason: about 2400 seconds together'],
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
  ['a reason that is not in the set', withReason(' (split: because)', '   split-reason: x'), /names the split reason "because"/],
  ['a mark with no split-reason line', lf('# Steps', '', '1. one and two', '2. three to five (split: context)'), /no split-reason line right after it/],
  ['a split-reason line with no mark', lf('# Steps', '', '1. one and two', '2. three to five', '   split-reason: x'), /split-reason line but no \(split: \.\.\.\) mark/],
  ['a mark on the first step', lf('# Steps', '', '1. one and two (split: context)', '   split-reason: x', '2. three to five (split: context)', '   split-reason: y'), /first step has no boundary/],
  ['a deliverable with the same name on both sides', withReason(' (split: deliverable)', '   split-reason: new: Notes; previous: notes'), /same deliverable name/],
  ['a deliverable in the wrong form', withReason(' (split: deliverable)', '   split-reason: the notes'), /must read "new: <name>; previous: <name>"/],
  ['a parallel partner that does not exist', withReason(' (split: parallel)', '   split-reason: 7, saves time beside it'), /step 2 split-reason for parallel begins with 7, which is not the number of another existing step/],
  ['a parallel partner that is the step itself', withReason(' (split: parallel)', '   split-reason: 2, saves time'), /split-reason for parallel begins with 2, which is not the number of another existing step/],
  ['a parallel partner numbered 0', withReason(' (split: parallel)', '   split-reason: 0, saves time'), /split-reason for parallel begins with 0, which is not the number of another existing step/],
  ['a parallel reason that names its partner after other words', withReason(' (split: parallel)', '   split-reason: beside step 1, saves time'), /split-reason for parallel must begin with the number of the step it runs beside, then say what running them side by side gains/],
  ['a parallel reason whose only number is not at its start', withReason(' (split: parallel)', '   split-reason: runs beside the first step and saves 1 minute'), /split-reason for parallel must begin with the number of the step it runs beside/],
  ['a deadline with no number', withReason(' (split: deadline)', '   split-reason: too slow together'), /estimated seconds as a number/],
  ['a user reason with no quote', withReason(' (split: user)', '   split-reason: the user asked'), /split-reason for user must quote the user's words in ASCII double quotes \("\.\.\."\) or \u300c\u300d/],
  ['a user reason in curly quotes', withReason(' (split: user)', '   split-reason: \u201ckeep three to five apart\u201d'), /split-reason for user quotes in curly quotes \(\u201c \u201d\): quote the user's words in ASCII double quotes \("\.\.\."\) or \u300c\u300d/],
  ['a user quote of white space only', withReason(' (split: user)', '   split-reason: " " as asked'), /split-reason for user quotes nothing but white space/],
  ['a user quote in corner brackets of an ideographic space only', withReason(' (split: user)', '   split-reason: \u300c\u3000\u300d'), /split-reason for user quotes nothing but white space/],
  ['a user quote the request does not hold', withReason(' (split: user)', '   split-reason: "something else"'), /quotes "something else"/],
];
for (const [label, steps, pattern] of boundaryRefused) {
  test(`a boundary with ${label} is exit 64`, () => {
    const staged = stageSteps(original, steps);
    fs.writeFileSync(path.join(staged.dir, 'request.md'), 'keep three to five apart\n');
    reject(execute(staged.dir, staged.payload), pattern);
  });
}

test('control: without the curly-quote message a reason in curly quotes gets the general one', () => {
  const bin = mutantScript('if (/[\\u201c\\u201d]/.test(text)) invalid(', 'if (false) invalid(');
  const staged = stageSteps(original, withReason(' (split: user)', '   split-reason: \u201ckeep three to five apart\u201d'));
  fs.writeFileSync(path.join(staged.dir, 'request.md'), 'keep three to five apart\n');
  const res = execute(staged.dir, staged.payload, { bin });
  reject(res, /must quote the user's words in ASCII double quotes/);
  assert.doesNotMatch(res.err, /curly/);
});

test('a user reason with no request.md beside the input is exit 64', () => {
  reject(driveSteps(original, withReason(' (split: user)', '   split-reason: "three to five"')), /request\.md is not beside the input file/);
});

const mutantCases = [
  ['the missing-reason check', 'return invalid(`${label} has no reason for the boundary before it: give (split: <reason>) and a split-reason line, or merge it into the previous step`);', 'return { reason: null, exempt: "marks" };',
    lf('# Steps', '', '1. one and two', '2. three to five')],
  ['the same-deliverable check', 'if (squeeze(names[1]).toLowerCase() === squeeze(names[2]).toLowerCase()) {', 'if (false) {', withReason(' (split: deliverable)', '   split-reason: new: Notes; previous: notes')],
  ['the parallel partner check', 'if (partner < 1 || partner > count || partner === number) {', 'if (false) {', withReason(' (split: parallel)', '   split-reason: 7, saves time beside it')],
  ['the leading-number rule for parallel', 'const lead = /^(\\d+)/.exec(text);', 'const lead = /(\\d+)/.exec(text);', withReason(' (split: parallel)', '   split-reason: runs beside the first step and saves 1 minute')],
  ['the deadline number check', 'if (!/\\d/.test(text)) invalid(', 'if (false) invalid(', withReason(' (split: deadline)', '   split-reason: too slow together')],
  ['the user quote check', 'const missing = quotes.find((quote) => !request.includes(quote));', 'const missing = undefined;', withReason(' (split: user)', '   split-reason: "something else"')],
  ['the empty-quote check', 'if (quotes.includes("")) invalid(', 'if (false) invalid(', withReason(' (split: user)', '   split-reason: " " as asked')],
];
for (const [label, target, replacement, steps] of mutantCases) {
  test(`control: without ${label} a boundary it rejects is accepted`, () => {
    const bin = mutantScript(target, replacement);
    const staged = stageSteps(original, steps);
    fs.writeFileSync(path.join(staged.dir, 'request.md'), 'keep three to five apart\n');
    assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 2);
  });
}

const modeOriginal = lf('# Plan', '1. auto-survey look', '2. auto-execute change');
const modeSteps = lf('# S', '1. auto-survey look', '2. auto-execute change');
test('a different mode alone does not excuse a boundary', () => {
  reject(driveSteps(modeOriginal, modeSteps), /step 2 has no reason for the boundary before it/);
});

const markOriginal = lf('# Plan', '1. (model: opus) look', '2. change', '3. (effort: basic) a', '4. (effort: ultra) b');
test('a model the document gives to one side excuses the boundary without a reason', () => {
  const t = ok(driveSteps(lf('# Plan', '1. (model: opus) look', '2. change'), lf('# S', '1. (model: opus) look', '2. change'), { count: 2 }));
  assert.deepEqual(t.items[1].split, { reason: null, exempt: 'marks' });
});
test('two efforts the document gives excuse the boundary between them', () => {
  const t = ok(driveSteps(markOriginal, lf('# S', '1. (effort: basic) a', '2. (effort: ultra) b'), { count: 2 }));
  assert.deepEqual(t.items[1].split, { reason: null, exempt: 'marks' });
});
test('an effort the document does not give excuses nothing', () => {
  reject(driveSteps(markOriginal, lf('# S', '1. (effort: basic) a', '2. (effort: pro) b'), { count: 2 }), /step 2 has no reason for the boundary before it/);
});
test('control: without the marks excuse a differing model needs a reason', () => {
  const bin = mutantScript('if (marksDiffer) return { reason: null, exempt: "marks" };', '');
  const staged = stageSteps(lf('# Plan', '1. (model: opus) look', '2. change'), lf('# S', '1. (model: opus) look', '2. change'), { count: 2 });
  reject(execute(staged.dir, staged.payload, { bin }), /step 2 has no reason for the boundary/);
});

test('a steps.md the user edited needs no reasons and shows them as the user\'s own', () => {
  const staged = stageSteps(original, lf('# Steps', '', '1. one and two', '2. three to five'));
  staged.payload.userEdited = true;
  const t = ok(execute(staged.dir, staged.payload));
  assert.deepEqual(t.items[1].split, { reason: 'user-edited' });
  assert.equal(t.items[0].split, undefined);
});
test('a user-edited steps.md still has its marks taken out of the text', () => {
  const staged = stageSteps(original, written);
  staged.payload.userEdited = true;
  assert.deepEqual(texts(ok(execute(staged.dir, staged.payload))), ['one and two', 'three to five']);
});
test('control: without the user-edited exemption an edited steps.md without reasons is rejected', () => {
  const bin = mutantScript('if (input.userEdited === true) {', 'if (false) {');
  const staged = stageSteps(original, lf('# Steps', '', '1. one and two', '2. three to five'));
  staged.payload.userEdited = true;
  reject(execute(staged.dir, staged.payload, { bin }), /step 2 has no reason/);
});
const editedMarks = [
  ['a mark with no value', lf('# Steps', '', '1. one and two', '2. three to five (split:)', '   split-reason: x'), /names the split reason ""/],
  ['a reason that is not in the set', withReason(' (split: because)', '   split-reason: x'), /names the split reason "because"/],
  ['a split-reason line with no mark', lf('# Steps', '', '1. one and two', '2. three to five', '   split-reason: x'), /split-reason line but no \(split: \.\.\.\) mark/],
  ['a mark with no split-reason line', lf('# Steps', '', '1. one and two', '2. three to five (split: context)'), /no split-reason line right after it/],
  ['a mark with an empty split-reason line', withReason(' (split: context)', '   split-reason:'), /no split-reason line right after it/],
  ['a mark on the first step', lf('# Steps', '', '1. one and two (split: context)', '   split-reason: x', '2. three to five'), /first step has no boundary/],
];
for (const [label, steps, pattern] of editedMarks) {
  test(`a user-edited steps.md with ${label} is accepted, the mark taken out and the boundary shown as the user's`, () => {
    const staged = stageSteps(original, steps);
    staged.payload.userEdited = true;
    const t = ok(execute(staged.dir, staged.payload));
    assert.deepEqual(texts(t), ['one and two', 'three to five']);
    assert.deepEqual(t.items.map((row) => row.split), [undefined, { reason: 'user-edited' }]);
  });
  test(`a steps.md the child wrote with ${label} is exit 64`, () => {
    reject(driveSteps(original, steps), pattern);
  });
}
test('a user-edited steps.md is still checked for headings in a step, added marks and a late common mark', () => {
  const cases = [
    [lf('# S', '1. one', '### Part', '2. two'), /steps\.md step 1 holds a heading line \(line 3\)/],
    [lf('# S', '1. one', '2. two (model: haiku)'), /steps\.md step 2 carries \(model: haiku\)/],
    [lf('# S', '1. one', '2. two', 'Common to every step:', 'Keep to the document.'), /steps\.md has "Common to every step:" on line 4, inside step 2: the block common to every step goes before the first numbered line/],
  ];
  for (const [steps, pattern] of cases) {
    const staged = stageSteps(original, steps);
    staged.payload.userEdited = true;
    reject(execute(staged.dir, staged.payload), pattern);
  }
});
test('control: with the form of the marks checked a malformed user-edited steps.md is rejected', () => {
  const bin = mutantScript('texts[index] = withoutSplit(rows).join("\\n");', 'texts[index] = (readSplit(rows, label)?.body ?? rows).join("\\n");');
  const staged = stageSteps(original, lf('# Steps', '', '1. one and two', '2. three to five (split: context)'));
  staged.payload.userEdited = true;
  reject(execute(staged.dir, staged.payload, { bin }), /no split-reason line right after it/);
});
test('userEdited on a source that is not steps.md is exit 64', () => {
  const staged = stage(lf('1. a'), {});
  staged.payload.userEdited = true;
  reject(execute(staged.dir, staged.payload), /accepted only for steps\.md/);
});

const commonSteps = (...head) => lf('# Steps', '', ...head, '1. one and two', '2. three to five (split: context)', '   split-reason: reads other files');
test('a common block before the first numbered line is recorded for the whole run', () => {
  const t = ok(driveSteps(original, commonSteps('Common to every step:', 'Keep to the document.', 'Report once.', '')));
  assert.equal(t.common, 'Keep to the document.\nReport once.');
  assert.deepEqual(texts(t), ['one and two', 'three to five']);
});
test('a steps.md with no block records none', () => {
  assert.equal(Object.hasOwn(ok(driveSteps(original, written)), 'common'), false);
});
test('text before the first numbered line that does not start the common block is exit 64', () => {
  reject(driveSteps(original, commonSteps('Be careful here.', '')), /does not start with "Common to every step:"/);
});
test('a common block with nothing after its mark is exit 64', () => {
  reject(driveSteps(original, commonSteps('Common to every step:', '')), /with nothing after it/);
});
test('control: without the preamble check an unmarked preface is accepted', () => {
  const bin = mutantScript('if (loose[0].text.trim() !== COMMON_MARK) {', 'if (false) {');
  const staged = stageSteps(original, commonSteps('Be careful here.', 'Twice.', ''));
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 2);
});
test('text on the line of the common mark itself is exit 64 that says the rules go on the lines after it', () => {
  reject(driveSteps(original, commonSteps('Common to every step: Keep to the document.', '')),
    /steps\.md puts text on its "Common to every step:" line: that line holds the mark alone, and the rules common to every step go on the lines after it/);
});
test('control: without the same-line message text on the mark line gets the general preamble message', () => {
  const bin = mutantScript('if (loose[0].text.trim().startsWith(COMMON_MARK)) {', 'if (false) {');
  const staged = stageSteps(original, commonSteps('Common to every step: Keep to the document.', ''));
  reject(execute(staged.dir, staged.payload, { bin }), /does not start with "Common to every step:"/);
});
const lateCommon = lf('# Steps', '', '1. one and two', '2. three to five (split: context)', '   split-reason: reads other files', '', '  Common to every step:  ', 'Keep to the document.');
test('the common mark after the first numbered line is exit 64 that says the block goes before the list', () => {
  reject(driveSteps(original, lateCommon),
    /steps\.md has "Common to every step:" on line 7, inside step 2: the block common to every step goes before the first numbered line/);
});
test('the common mark in a code fence of a step is not the block', () => {
  const t = ok(driveSteps(original, lf('# Steps', '1. one', '   ```', 'Common to every step:', '   ```', '2. two (split: context)', '   split-reason: reads other files')));
  assert.equal(t.items[0].text, 'one\n   ```\nCommon to every step:\n   ```');
});
test('control: without the late-mark check the block becomes part of the last step', () => {
  const bin = mutantScript('if (found.lateCommon !== null) {', 'if (false) {');
  const staged = stageSteps(original, lateCommon);
  assert.match(ok(execute(staged.dir, staged.payload, { bin })).items[1].text, /Common to every step: *\nKeep to the document\.$/);
});

test('a document whose text before its first numbered line starts with the common mark records the block', () => {
  const t = ok(drive(lf('Common to every step:', 'Keep to the document.', 'Report once.', '', '1. a', '2. b'), { count: 2 }));
  assert.equal(t.common, 'Keep to the document.\nReport once.');
  assert.deepEqual(texts(t), ['a', 'b']);
  assert.deepEqual(Object.keys(t), ['plan', 'source', 'items', 'common']);
});
test('a heading above the common mark of a document does not hide the block', () => {
  const doc = lf('# Remaining', '', 'Common to every step:', 'Keep to the document.', '', '1. a');
  assert.equal(ok(drive(doc)).common, 'Keep to the document.');
  assert.equal(ok(drive(doc, { heading: 1 })).common, 'Keep to the document.');
});
test('a document whose text before its first numbered line does not start with the common mark records no block', () => {
  const docs = [
    lf('Some context.', 'Common to every step:', 'Keep to the document.', '', '1. a'),
    lf('Common to every step: Keep to the document.', '1. a'),
  ];
  for (const doc of docs) {
    const t = ok(drive(doc));
    assert.equal(Object.hasOwn(t, 'common'), false);
    assert.deepEqual(texts(t), ['a']);
  }
});
test('a document with the common mark and nothing after it is refused, naming what the user can change', () => {
  refuse(drive(lf('Common to every step:', '', '1. a')), /the source document has "Common to every step:" with nothing after it: write the rules common to every step under that line, or remove the line/);
});
test('control: without the document rule the block of a document is not recorded', () => {
  const bin = mutantScript('const common = document ? ', 'const common = steps ? ');
  const staged = stage(lf('Common to every step:', 'Keep to the document.', '', '1. a'));
  assert.equal(Object.hasOwn(ok(execute(staged.dir, staged.payload, { bin })), 'common'), false);
});
test('control: without the empty-block check a document with an empty block is accepted', () => {
  const bin = mutantScript('if (block === "") refuse(', 'if (false) refuse(');
  const staged = stage(lf('Common to every step:', '', '1. a'));
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 1);
});
test('control: with the steps.md rule a document with prose first is exit 64', () => {
  const bin = mutantScript('if (!strict) return null;', '');
  const staged = stage(lf('Some context.', '1. a'));
  reject(execute(staged.dir, staged.payload, { bin }), /the source document has text before its first numbered line/);
});

const specText = lf('# Workflow spec: x', '', '## Recommended step sequence', '', '| id | mode | effort | task |', '|---|---|---|---|', '| build | execute | (infer) | Build |', '| review | review-dev | (infer) | Review |', '', '## Other', '| zzz | a | b | c |');
function driveWorkflow(steps, { count = 2 } = {}) {
  const staged = stageSteps(original, steps, { count });
  const spec = path.join(staged.dir, 'spec.md');
  fs.writeFileSync(spec, specText);
  staged.payload.workflowSpec = spec;
  return staged;
}
test('steps tied to different rows of the workflow excuse the boundary and need no matching mark in the document', () => {
  const staged = driveWorkflow(lf('# S', '1. one (workflow-step: build)', '2. two (workflow-step: review)'));
  const t = ok(execute(staged.dir, staged.payload));
  assert.deepEqual(t.items[1].split, { reason: null, exempt: 'workflow-step' });
});
test('a workflow step the spec does not list is exit 64', () => {
  const staged = driveWorkflow(lf('# S', '1. one (workflow-step: build)', '2. two (workflow-step: other)'));
  reject(execute(staged.dir, staged.payload), /an ID the workflow spec does not list/);
});
test('the same workflow step on two next steps needs a reason on that boundary', () => {
  const staged = driveWorkflow(lf('# S', '1. one (workflow-step: build)', '2. two (workflow-step: build) (split: deliverable)', '   split-reason: new: tests; previous: code'));
  assert.equal(ok(execute(staged.dir, staged.payload)).items[1].split.reason, 'deliverable');
  const bare = driveWorkflow(lf('# S', '1. one (workflow-step: build)', '2. two (workflow-step: build)'));
  reject(execute(bare.dir, bare.payload), /step 2 has no reason for the boundary before it/);
});
test('the same workflow step on steps that are not next to each other is exit 64', () => {
  const staged = driveWorkflow(lf('# S', '1. a (workflow-step: build)', '2. b (workflow-step: review)', '3. c (workflow-step: build)'), { count: 3 });
  reject(execute(staged.dir, staged.payload), /repeats workflow step build without being next to/);
});
test('control: without the unknown-ID check a step the spec does not list is accepted', () => {
  const bin = mutantScript('if (!workflowIds.has(step[1])) invalid(', 'if (false) invalid(');
  const staged = driveWorkflow(lf('# S', '1. one (workflow-step: build)', '2. two (workflow-step: other)'));
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 2);
});
test('control: without the adjacency check a repeated step is accepted', () => {
  const bin = mutantScript('if (seen.has(id) && seen.get(id) !== index - 1) {', 'if (false) {');
  const staged = driveWorkflow(lf('# S', '1. a (workflow-step: build)', '2. b (workflow-step: review)', '3. c (workflow-step: build) (split: context)', '   split-reason: reads other files'), { count: 3 });
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 3);
});
test('workflowSpec that is not an absolute path is exit 64', () => {
  const staged = stageSteps(original, written);
  staged.payload.workflowSpec = 'spec.md';
  reject(execute(staged.dir, staged.payload), /workflowSpec must be an absolute path/);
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
test('a document with no split-reasons.md records no reasons and is checked for none', () => {
  const staged = stageReasons(null);
  const t = ok(execute(staged.dir, staged.payload));
  assert.equal(t.items.some((row) => row.split !== undefined), false);
});
test('a boundary of a document with no entry in split-reasons.md is exit 64', () => {
  const staged = stageReasons(lf('2. (split: context)', '   split-reason: reads other files'));
  reject(execute(staged.dir, staged.payload), /split-reasons\.md entry 3 has no reason for the boundary/);
});
test('an entry of split-reasons.md that names no boundary is exit 64', () => {
  const staged = stageReasons(`${reasonsFile}5. (split: context)\n   split-reason: x\n`);
  reject(execute(staged.dir, staged.payload), /entry numbered 5: the boundaries are before steps 2 to 3/);
});
test('an entry of split-reasons.md with a reason outside the set is exit 64', () => {
  const staged = stageReasons(lf('2. (split: whim)', '   split-reason: x', '3. (split: context)', '   split-reason: y'));
  reject(execute(staged.dir, staged.payload), /names the split reason "whim"/);
});
test('control: without the entry check a boundary missing from split-reasons.md is accepted', () => {
  const bin = mutantScript('return invalid(`${label} has no reason for the boundary before it: give (split: <reason>) and a split-reason line, or merge it into the previous step`);', 'return { reason: null, exempt: "marks" };');
  const staged = stageReasons(lf('2. (split: context)', '   split-reason: reads other files'));
  assert.equal(ok(execute(staged.dir, staged.payload, { bin })).items.length, 3);
});
NODE
