#!/usr/bin/env node
"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const { EXIT_REFUSED, Refusal, UsageError } = require("./gate_util");
const { readText, stepsOf } = require("./taskflow_pj");

const EXIT_USAGE = 64;
const EXIT_INTERNAL = 70;
const USAGE_LINE = "usage: node task_sources.js <plan-sources-input.json>";

const invalid = (message) => { throw new UsageError(message); };
const refuse = (message) => { throw new Refusal(message); };
const nonempty = (value) => typeof value === "string" && value.trim() !== "";
const INTERACTIVE_MODES = new Set(["ask", "discuss", "brainstorm", "organize", "explain"]);
const interactive = (mode) => INTERACTIVE_MODES.has(mode);

const REFUSED_FIELDS = ["next", "text", "prior", "remaining"];
const INPUT_FIELDS = ["plan", "approvalRef", "origin", "source", "items", "userEdited", "workflowSpec"];
const ROW_FIELDS = ["mode", "turns"];
const DOCUMENT_FIELDS = ["kind", "file", "heading_line", "from"];
const FROM_FIELDS = ["file", "heading_line", "taskflow"];
const TASKFLOW_FIELDS = ["kind", "file"];
const STEPS_FILE = "steps.md";
const PAREN_MARK_RE = /\(\s*(model|thinking|pj|agent|workflow-step)\s*:\s*([^)]*?)\s*\)/g;
const AUTO_MARK_RE = /\bauto-(?:survey|plan|execute)\b/g;
const PLAN_RE = /^[A-Za-z0-9_][A-Za-z0-9._-]*$/;
const FENCE_OPEN_RE = /^ {0,3}(`{3,}|~{3,})(.*)$/;
const FENCE_CLOSE_RE = /^ {0,3}(`{3,}|~{3,})[ \t]*$/;
const HEADING_RE = /^ {0,3}(#{1,6})(?:[ \t]|$)/;
const TASK_REGION_RE = /^<!--\s*@(?:log|notes):begin/;
const ITEM_START_RE = /^\d+[.)][ \t]+\S/;
const LIST_LINE_RE = /^(?:[-*+]|\d+[.)])[ \t]/;
const ORDINAL_RE = /^\d+[.)][ \t]+/;
const REQUEST_FILE = "request.md";
const SPLIT_REASONS_FILE = "split-reasons.md";
const COMMON_MARK = "Common to every step:";
const SPLIT_REASONS = ["deliverable", "context", "parallel", "deadline", "user"];
const SPLIT_MARK_RE = /[ \t]*\(\s*split\s*:\s*([^)]*?)\s*\)/;
const FROM_MARK_RE = /[ \t]*\(\s*from\s*:\s*([^)]*?)\s*\)/;
const BASIS_MARK_RE = /[ \t]*\(\s*basis\s*:\s*([^)]*?)\s*\)/;
const BASIS_TOKEN_RE = /^(?:interrupt|(?:gate|decision):[^\s,()]+)$/;
const SPLIT_REASON_RE = /^[ \t]*split-reason:[ \t]*(.*?)[ \t]*$/;
const EXPLICIT_RE = /\(\s*(model|thinking|agent|effort|workflow-step)\s*:\s*([^)]*?)\s*\)/g;
const METADATA_RE = /[ \t]*\(\s*(?:model|thinking|pj|agent|effort|workflow-step)\s*:\s*[^)]*?\s*\)/g;
const DELIVERABLE_RE = /^new:\s*(.+?)\s*;\s*previous:\s*(.+?)\s*$/i;
const QUOTE_RE = /"([^"]+)"|\u300c([^\u300d]+)\u300d/g;
const ORDINAL_CAPTURE_RE = /^(\d+)[.)][ \t]+/;

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);

const sameFile = (a, b) => {
  const left = path.resolve(a);
  const right = path.resolve(b);
  return process.platform === "win32" ? left.toLowerCase() === right.toLowerCase() : left === right;
};

// An item's text without the metadata marks on its first line: the work a
// turn is asked to do, as the turn's Task line gives it.
function withoutMetadata(text) {
  const [first, ...rest] = text.split("\n");
  return [first.replace(METADATA_RE, "").replace(/[ \t]+$/, ""), ...rest].join("\n");
}

function marksOfLine(line) {
  const marks = [...line.matchAll(PAREN_MARK_RE)].map((match) => `(${match[1]}: ${match[2].replace(/\s+/g, " ")})`);
  for (const match of line.matchAll(AUTO_MARK_RE)) marks.push(`mode ${match[0]}`);
  return marks;
}

function checkFields(object, allowed, where) {
  for (const field of REFUSED_FIELDS) {
    if (Object.hasOwn(object, field)) {
      invalid(`${where} field "${field}" is not accepted: the item text is taken from the source, not from the input`);
    }
  }
  for (const field of Object.keys(object)) {
    if (!allowed.includes(field)) invalid(`${where} has an unknown field "${field}"`);
  }
}

function slurp(file, read) {
  try {
    return read(file);
  } catch (error) {
    return refuse(`cannot read source file: ${error.code ?? "read error"}`);
  }
}

function splitLines(text) {
  const lines = [];
  let offset = 0;
  while (offset < text.length) {
    const newline = text.indexOf("\n", offset);
    const end = newline === -1 ? text.length : newline;
    lines.push({ text: text.slice(offset, end), start: offset });
    offset = newline === -1 ? text.length : newline + 1;
  }
  return lines;
}

function classify(lines) {
  let fence = null;
  return lines.map(({ text }) => {
    if (fence) {
      const close = FENCE_CLOSE_RE.exec(text);
      if (close && close[1][0] === fence.char && close[1].length >= fence.length) fence = null;
      return { fenced: true, level: 0 };
    }
    const open = FENCE_OPEN_RE.exec(text);
    if (open && !(open[1][0] === "`" && open[2].includes("`"))) {
      fence = { char: open[1][0], length: open[1].length };
      return { fenced: true, level: 0 };
    }
    const heading = HEADING_RE.exec(text);
    return { fenced: false, level: heading ? heading[1].length : 0 };
  });
}

function extractDocument(file, headingLine) {
  const text = slurp(file, (name) => fs.readFileSync(name, "utf8")).replace(/\r\n/g, "\n");
  const lines = splitLines(text);
  const marks = classify(lines);
  let first = 0;
  let last = lines.length;
  if (headingLine !== 0) {
    const mark = marks[headingLine - 1];
    if (!mark || mark.fenced || mark.level === 0) {
      refuse(`heading_line ${headingLine} is not an ATX heading outside a code fence`);
    }
    first = headingLine - 1;
    for (let i = first + 1; i < lines.length; i++) {
      if (!marks[i].fenced && marks[i].level > 0 && marks[i].level <= mark.level) {
        last = i;
        break;
      }
    }
  }
  for (let i = first; i < last; i++) {
    if (!marks[i].fenced && TASK_REGION_RE.test(lines[i].text)) {
      last = i;
      break;
    }
  }
  const from = lines[first]?.start ?? text.length;
  const to = last < lines.length ? lines[last].start : text.length;
  const found = [];
  const headings = [];
  let firstItem = -1;
  let lateCommon = null;
  for (let i = first; i < last; i++) {
    if (!marks[i].fenced && ITEM_START_RE.test(lines[i].text)) {
      if (firstItem === -1) firstItem = i;
      found.push([lines[i].text.replace(ORDINAL_RE, "")]);
      headings.push([]);
    } else if (found.length > 0) {
      found[found.length - 1].push(lines[i].text);
      if (!marks[i].fenced && marks[i].level > 0) headings[headings.length - 1].push(i + 1);
      if (lateCommon === null && !marks[i].fenced && lines[i].text.trim() === COMMON_MARK) lateCommon = { step: found.length, line: i + 1 };
    }
  }
  const items = found.map((rows) => {
    while (rows.length > 1 && rows[rows.length - 1].trim() === "") rows.pop();
    return rows.join("\n");
  });
  let bulleted = false;
  if (items.length === 0) {
    for (let i = first; i < last; i++) {
      if (!marks[i].fenced && LIST_LINE_RE.test(lines[i].text)) bulleted = true;
    }
  }
  if (items.length === 0 && !bulleted) {
    const body = lines.slice(headingLine === 0 ? first : first + 1, last).map(({ text: line }) => line);
    while (body.length > 0 && body[0].trim() === "") body.shift();
    while (body.length > 0 && body[body.length - 1].trim() === "") body.pop();
    if (body.length > 0) {
      items.push(body.join("\n"));
      const lone = [];
      for (let i = headingLine === 0 ? first : first + 1; i < last; i++) {
        if (!marks[i].fenced && marks[i].level > 0) lone.push(i + 1);
      }
      headings.push(lone);
    }
  }
  const preamble = firstItem === -1 ? [] : lines.slice(headingLine === 0 ? first : first + 1, firstItem)
    .map(({ text: line }, offset) => ({ text: line, heading: marks[(headingLine === 0 ? first : first + 1) + offset].level > 0 }));
  return { items, headings, preamble, lateCommon, bulleted, sha256: crypto.createHash("sha256").update(text.slice(from, to), "utf8").digest("hex") };
}

function extractTaskflow(file) {
  const steps = stepsOf(slurp(file, readText));
  if (steps.reason) refuse(`the task file has no usable Next Steps (${steps.reason})`);
  return { items: steps.items, sha256: steps.sha256 };
}

function checkFrom(from) {
  if (!isObject(from)) invalid("source.from must be an object");
  checkFields(from, FROM_FIELDS, "source.from");
  if (typeof from.file !== "string" || !path.isAbsolute(from.file)) invalid("source.from file must be an absolute path");
  if (!(Number.isSafeInteger(from.heading_line) && from.heading_line >= 0)) {
    invalid("source.from heading_line must be an integer of 0 or more");
  }
  if (from.taskflow !== undefined && typeof from.taskflow !== "boolean") invalid("source.from taskflow must be true or false");
}

function checkSource(source, inputFile) {
  if (!isObject(source)) invalid("source must be an object");
  if (source.kind !== "document" && source.kind !== "taskflow-next-steps") {
    invalid(`unknown source kind ${JSON.stringify(source.kind)}`);
  }
  const document = source.kind === "document";
  checkFields(source, document ? DOCUMENT_FIELDS : TASKFLOW_FIELDS, "source");
  if (typeof source.file !== "string" || !path.isAbsolute(source.file)) invalid("source file must be an absolute path");
  if (document && !(Number.isSafeInteger(source.heading_line) && source.heading_line >= 0)) {
    invalid("source heading_line must be an integer of 0 or more");
  }
  if (document) {
    const ownSteps = sameFile(source.file, path.join(path.dirname(path.resolve(inputFile)), STEPS_FILE));
    if (ownSteps && source.from === undefined) {
      invalid(`source ${STEPS_FILE} in the run directory needs "from": the document and heading line its steps were written from`);
    }
    if (!ownSteps && source.from !== undefined) {
      invalid(`source.from is accepted only for ${STEPS_FILE} beside the input file`);
    }
    if (source.from !== undefined) {
      checkFrom(source.from);
      if (sameFile(source.from.file, source.file)) invalid(`source.from must name the document, not ${STEPS_FILE} itself`);
    }
  }
  return source;
}

function checkRows(rows) {
  if (!Array.isArray(rows) || rows.length === 0) invalid("items must be a non-empty array");
  const owner = new Map();
  rows.forEach((row, index) => {
    const label = `item ${index + 1}`;
    if (!isObject(row)) invalid(`${label} must be an object`);
    checkFields(row, ROW_FIELDS, label);
    if (row.mode !== null && !nonempty(row.mode)) invalid(`${label} needs a non-empty mode string, or null for a step only route-parent turns carry`);
    if (interactive(row.mode)) {
      if (!Array.isArray(row.turns) || row.turns.length > 0) {
        invalid(`${label} is the interactive mode ${row.mode}: its turns must be an empty array`);
      }
    } else if (!Array.isArray(row.turns) || row.turns.length === 0) {
      invalid(`${label} needs a non-empty turns array`);
    }
    for (const key of row.turns) {
      if (!nonempty(key)) invalid(`${label} has an empty or non-string turn key`);
      if (owner.has(key)) {
        invalid(owner.get(key) === index ? `${label} repeats turn key ${key}` : `turn key ${key} appears under items ${owner.get(key) + 1} and ${index + 1}`);
      }
      owner.set(key, index);
    }
  });
  return rows;
}

function holdsExactly(file, content) {
  try {
    return fs.lstatSync(file).isFile() && fs.readFileSync(file).equals(Buffer.from(content, "utf8"));
  } catch {
    return false;
  }
}

const publishedFile = (inputFile, table) => path.join(path.dirname(path.resolve(inputFile)), `${table.plan}-task-sources.json`);

function publishProblem(inputFile, table) {
  const target = publishedFile(inputFile, table);
  return !fs.existsSync(target) || holdsExactly(target, JSON.stringify(table) + "\n") ? null : `output file already exists: ${target}`;
}

function publish(inputFile, table) {
  const target = publishedFile(inputFile, table);
  const content = JSON.stringify(table) + "\n";
  const reported = target.split(path.sep).join("/");
  let fd;
  try {
    fd = fs.openSync(target, "wx");
  } catch (error) {
    if (error.code === "EEXIST" && holdsExactly(target, content)) return reported;
    refuse(error.code === "EEXIST" ? `output file already exists: ${target}` : `cannot create output file: ${error.code ?? "error"}`);
  }
  try {
    fs.writeFileSync(fd, content);
  } catch (error) {
    fs.closeSync(fd);
    fs.rmSync(target, { force: true });
    refuse(`cannot write output file: ${error.code ?? "error"}`);
  }
  fs.closeSync(fd);
  return reported;
}

const squeeze = (text) => text.replace(/\s+/g, " ").trim();

function explicitOf(line) {
  const found = {};
  for (const match of line.matchAll(EXPLICIT_RE)) found[match[1]] = squeeze(match[2]);
  return found;
}

function readWorkflowIds(file) {
  const text = slurp(file, (name) => fs.readFileSync(name, "utf8")).replace(/\r\n/g, "\n");
  const ids = new Set();
  let inTable = false;
  for (const line of text.split("\n")) {
    if (/^##[ \t]+Recommended step sequence[ \t]*$/.test(line)) {
      inTable = true;
    } else if (inTable && /^##[ \t]/.test(line)) {
      break;
    } else if (inTable && line.startsWith("|")) {
      const cell = (line.split("|")[1] ?? "").trim();
      if (cell !== "" && cell !== "id" && !/^:?-+:?$/.test(cell)) ids.add(cell);
    }
  }
  if (ids.size === 0) refuse(`workflowSpec ${file} has no recommended step table`);
  return ids;
}

function readSplit(rows, label) {
  const mark = SPLIT_MARK_RE.exec(rows[0]);
  if (mark === null) {
    if (rows.some((row) => SPLIT_REASON_RE.test(row))) invalid(`${label} has a split-reason line but no (split: ...) mark`);
    return null;
  }
  const reason = squeeze(mark[1]);
  if (!SPLIT_REASONS.includes(reason)) invalid(`${label} names the split reason "${reason}": use one of ${SPLIT_REASONS.join(", ")}`);
  const line = rows.length > 1 ? SPLIT_REASON_RE.exec(rows[1]) : null;
  if (line === null || line[1] === "") invalid(`${label} has (split: ${reason}) but no split-reason line right after it`);
  return { reason, text: line[1], body: [rows[0].replace(SPLIT_MARK_RE, ""), ...rows.slice(2)] };
}

const withoutSplit = (rows) => [rows[0].replace(SPLIT_MARK_RE, ""), ...rows.slice(1).filter((row) => !SPLIT_REASON_RE.test(row))];

function readCommon(preamble, label, strict) {
  const loose = preamble.filter((line) => line.text.trim() !== "" && !line.heading);
  if (loose.length === 0) return null;
  if (loose[0].text.trim() !== COMMON_MARK) {
    if (!strict) return null;
    if (loose[0].text.trim().startsWith(COMMON_MARK)) {
      invalid(`${label} puts text on its "${COMMON_MARK}" line: that line holds the mark alone, and the rules common to every step go on the lines after it`);
    }
    invalid(`${label} has text before its first numbered line that does not start with "${COMMON_MARK}"`);
  }
  const block = preamble.slice(preamble.indexOf(loose[0]) + 1).map((line) => line.text).join("\n").trim();
  if (block === "" && strict) invalid(`${label} has "${COMMON_MARK}" with nothing after it`);
  if (block === "") refuse(`${label} has "${COMMON_MARK}" with nothing after it: write the rules common to every step under that line, or remove the line`);
  return block;
}

function readSplitReasons(file) {
  const text = fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n");
  const lines = splitLines(text);
  const marks = classify(lines);
  const entries = new Map();
  let current = null;
  lines.forEach(({ text: line }, index) => {
    const head = marks[index].fenced ? null : ORDINAL_CAPTURE_RE.exec(line);
    if (head) {
      const ordinal = Number(head[1]);
      if (entries.has(ordinal)) invalid(`${SPLIT_REASONS_FILE} has two entries numbered ${ordinal}`);
      current = [line.slice(head[0].length)];
      entries.set(ordinal, current);
    } else if (current) {
      current.push(line);
    } else if (line.trim() !== "") {
      invalid(`${SPLIT_REASONS_FILE} holds text before its first numbered line`);
    }
  });
  return entries;
}

function judgeSplit({ label, number, count, previous, current, split, carriedEfforts, requestFile }) {
  const before = explicitOf(previous);
  const after = explicitOf(current);
  const workflowDiffers = before["workflow-step"] !== undefined && after["workflow-step"] !== undefined
    && before["workflow-step"] !== after["workflow-step"];
  let marksDiffer = ["model", "thinking", "agent"].some((key) => (before[key] ?? null) !== (after[key] ?? null));
  if (!marksDiffer && before.effort !== undefined && after.effort !== undefined && before.effort !== after.effort
    && (carriedEfforts === null || (carriedEfforts.has(before.effort) && carriedEfforts.has(after.effort)))) {
    marksDiffer = true;
  }
  if (split === null) {
    if (workflowDiffers) return { reason: null, exempt: "workflow-step" };
    if (marksDiffer) return { reason: null, exempt: "marks" };
    return invalid(`${label} has no reason for the boundary before it: give (split: <reason>) and a split-reason line, or merge it into the previous step`);
  }
  const { reason, text } = split;
  if (reason === "deliverable") {
    const names = DELIVERABLE_RE.exec(text);
    if (names === null) invalid(`${label} split-reason for deliverable must read "new: <name>; previous: <name>"`);
    if (squeeze(names[1]).toLowerCase() === squeeze(names[2]).toLowerCase()) {
      invalid(`${label} gives the same deliverable name on both sides of the boundary: ${squeeze(names[1])}`);
    }
  } else if (reason === "parallel") {
    const lead = /^(\d+)/.exec(text);
    if (lead === null) invalid(`${label} split-reason for parallel must begin with the number of the step it runs beside, then say what running them side by side gains`);
    const partner = Number(lead[1]);
    if (partner < 1 || partner > count || partner === number) {
      invalid(`${label} split-reason for parallel begins with ${partner}, which is not the number of another existing step`);
    }
  } else if (reason === "deadline") {
    if (!/\d/.test(text)) invalid(`${label} split-reason for deadline must state the estimated seconds as a number`);
  } else if (reason === "user") {
    const quotes = [...text.matchAll(QUOTE_RE)].map((match) => squeeze(match[1] ?? match[2]));
    if (quotes.length === 0) {
      if (/[\u201c\u201d]/.test(text)) invalid(`${label} split-reason for user quotes in curly quotes (\u201c \u201d): quote the user's words in ASCII double quotes ("...") or \u300c\u300d`);
      invalid(`${label} split-reason for user must quote the user's words in ASCII double quotes ("...") or \u300c\u300d`);
    }
    if (quotes.includes("")) invalid(`${label} split-reason for user quotes nothing but white space: quote the user's words from ${REQUEST_FILE}`);
    let request;
    try {
      request = squeeze(fs.readFileSync(requestFile, "utf8"));
    } catch {
      invalid(`${label} cites the user's request but ${REQUEST_FILE} is not beside the input file`);
    }
    const missing = quotes.find((quote) => !request.includes(quote));
    if (missing !== undefined) invalid(`${label} quotes "${missing}", which ${REQUEST_FILE} does not hold`);
  }
  return { reason, text };
}

function readOrigins(list, itemCount, label) {
  const numbers = list.split(",").map((part) => part.trim());
  const bad = numbers.length === 0 || numbers.some((part) => !/^[1-9][0-9]*$/.test(part));
  const values = bad ? [] : numbers.map(Number);
  const ordered = values.every((value, index) => index === 0 || value > values[index - 1]);
  if (bad || !ordered || values.some((value) => value > itemCount)) {
    invalid(`${label} (from: ...) must list document item numbers, ascending, each from 1 to ${itemCount}`);
  }
  return values;
}

function readBases(list, label) {
  const tokens = list.split(",").map((part) => part.trim());
  if (tokens.some((token) => !BASIS_TOKEN_RE.test(token)) || new Set(tokens).size !== tokens.length) {
    invalid(`${label} (basis: ...) must list answer tokens (interrupt, gate:<id> or decision:<attempt>), each once`);
  }
  return tokens;
}

function initialTable(inputFile) {
  let input;
  try {
    input = JSON.parse(fs.readFileSync(inputFile, "utf8").replace(/^\uFEFF/, ""));
  } catch (error) {
    invalid(`cannot read input: ${error.code ?? "not valid JSON"}`);
  }
  if (!isObject(input)) invalid("input must be a JSON object");
  checkFields(input, INPUT_FIELDS, "input");
  if (input.origin !== "initial") {
    invalid('origin must be "initial"');
  }
  if (typeof input.plan !== "string" || !PLAN_RE.test(input.plan)) invalid("plan must be a plain name without path separators");
  if (!nonempty(input.approvalRef)) invalid("approvalRef must be a non-empty string");
  if (input.userEdited !== undefined && typeof input.userEdited !== "boolean") invalid("userEdited must be true or false");
  if (input.workflowSpec !== undefined && (typeof input.workflowSpec !== "string" || !path.isAbsolute(input.workflowSpec))) {
    invalid("workflowSpec must be an absolute path");
  }
  const source = checkSource(input.source, inputFile);
  const rows = checkRows(input.items);
  const document = source.kind === "document";
  const steps = source.from !== undefined;
  if (steps && !fs.existsSync(source.file)) invalid(`the run directory holds no ${STEPS_FILE}: a ${STEPS_FILE} source names the file step_design.js reply writes`);
  const found = document ? extractDocument(source.file, source.heading_line) : extractTaskflow(source.file);
  const original = !steps ? null
    : source.from.taskflow === true ? extractTaskflow(source.from.file) : extractDocument(source.from.file, source.from.heading_line);
  if (found.bulleted) {
    const message = "the source has list lines but no numbered line: number the steps";
    const whole = "(a source with no list line at all is read as one step)";
    if (steps) invalid(`${STEPS_FILE}: ${message} ${whole}`);
    refuse(`${message}, or launch again with --plan to have them designed ${whole}`);
  }
  if (steps) {
    const stray = found.headings.findIndex((lines) => lines.length > 0);
    if (stray !== -1) {
      invalid(`${STEPS_FILE} step ${stray + 1} holds a heading line (line ${found.headings[stray][0]}): steps.md is one numbered list with no heading between its steps, and heading_line is the heading above the list, or 0`);
    }
    if (found.lateCommon !== null) {
      invalid(`${STEPS_FILE} has "${COMMON_MARK}" on line ${found.lateCommon.line}, inside step ${found.lateCommon.step}: the block common to every step goes before the first numbered line`);
    }
    const carried = new Set(original.items.flatMap((text) => marksOfLine(text.split("\n", 1)[0])));
    const workflowIds = input.workflowSpec === undefined ? null : readWorkflowIds(input.workflowSpec);
    for (let index = 0; index < found.items.length; index++) {
      const added = marksOfLine(found.items[index].split("\n", 1)[0]).find((mark) => {
        if (carried.has(mark)) return false;
        const step = /^\(workflow-step: (.*)\)$/.exec(mark);
        if (step === null || workflowIds === null) return true;
        if (!workflowIds.has(step[1])) invalid(`${STEPS_FILE} step ${index + 1} carries ${mark}, an ID the workflow spec does not list`);
        return false;
      });
      if (added !== undefined) {
        invalid(`${STEPS_FILE} step ${index + 1} carries ${added}, which the document's steps do not: a step takes only the metadata the document gives`);
      }
    }
  }
  if (!steps && (input.userEdited !== undefined || input.workflowSpec !== undefined)) {
    invalid(`userEdited and workflowSpec are accepted only for ${STEPS_FILE} beside the input file`);
  }
  if (rows.length !== found.items.length) {
    const message = `items has ${rows.length} entries but the source holds ${found.items.length} items (a source with no numbered line is one item)`;
    if (steps) invalid(message);
    refuse(message);
  }
  const count = found.items.length;
  const inputDir = path.dirname(path.resolve(inputFile));
  const requestFile = path.join(inputDir, REQUEST_FILE);
  const texts = found.items.slice();
  const splits = new Array(count).fill(null);
  const origins = new Array(count).fill(null);
  const bases = new Array(count).fill(null);
  const common = document ? readCommon(found.preamble, steps ? STEPS_FILE : "the source document", steps) : null;
  const judge = (index, split, label, carriedEfforts) => judgeSplit({
    label, number: index + 1, count, previous: found.items[index - 1].split("\n", 1)[0],
    current: found.items[index].split("\n", 1)[0], split, carriedEfforts, requestFile,
  });
  if (steps) {
    const workflowIds = input.workflowSpec === undefined ? null : readWorkflowIds(input.workflowSpec);
    const carriedEfforts = new Set(original.items.map((text) => explicitOf(text.split("\n", 1)[0]).effort).filter((value) => value !== undefined));
    found.items.forEach((text, index) => {
      const label = `${STEPS_FILE} step ${index + 1}`;
      const rows = text.split("\n");
      if (input.userEdited === true) {
        texts[index] = withoutSplit(rows).join("\n");
        if (index > 0) splits[index] = { reason: "user-edited" };
        return;
      }
      const split = readSplit(rows, label);
      if (split !== null) {
        if (index === 0) invalid(`${label} has (split: ...) but the first step has no boundary before it`);
        texts[index] = split.body.join("\n");
      }
      if (index === 0) return;
      splits[index] = judge(index, split, label, carriedEfforts);
    });
    if (workflowIds !== null) {
      const seen = new Map();
      found.items.forEach((text, index) => {
        const id = explicitOf(text.split("\n", 1)[0])["workflow-step"];
        if (id === undefined) return;
        if (seen.has(id) && seen.get(id) !== index - 1) {
          invalid(`${STEPS_FILE} step ${index + 1} repeats workflow step ${id} without being next to the step that carries it`);
        }
        seen.set(id, index);
      });
    }
    found.items.forEach((text, index) => {
      const label = `${STEPS_FILE} step ${index + 1}`;
      const first = text.split("\n", 1)[0];
      const given = FROM_MARK_RE.exec(first);
      if (given !== null) origins[index] = readOrigins(given[1], original.items.length, label);
      const based = BASIS_MARK_RE.exec(first);
      if (based !== null) bases[index] = readBases(based[1], label);
      const rowsOfText = texts[index].split("\n");
      rowsOfText[0] = rowsOfText[0].replace(FROM_MARK_RE, "").replace(BASIS_MARK_RE, "");
      texts[index] = rowsOfText.join("\n");
      const autos = marksOfLine(first).filter((mark) => mark.startsWith("mode auto-"));
      if (autos.length === 0) return;
      if (origins[index] === null) invalid(`${label} carries ${autos[0]} but names no origin: add (from: <numbers of the document items it comes from>)`);
      for (const mark of autos) {
        const missing = origins[index].find((number) => !marksOfLine(original.items[number - 1].split("\n", 1)[0]).includes(mark));
        if (missing !== undefined) invalid(`${label} carries ${mark}, which document item ${missing} does not`);
      }
    });
  } else if (count > 1 && fs.existsSync(path.join(inputDir, SPLIT_REASONS_FILE))) {
    const entries = readSplitReasons(path.join(inputDir, SPLIT_REASONS_FILE));
    for (const ordinal of entries.keys()) {
      if (ordinal < 2 || ordinal > count) invalid(`${SPLIT_REASONS_FILE} has an entry numbered ${ordinal}: the boundaries are before steps 2 to ${count}`);
    }
    for (let index = 1; index < count; index++) {
      const rowsOfEntry = entries.get(index + 1);
      const label = `${SPLIT_REASONS_FILE} entry ${index + 1}`;
      const split = rowsOfEntry === undefined ? null : readSplit(rowsOfEntry, label);
      if (rowsOfEntry !== undefined && split === null) invalid(`${label} has no (split: ...) mark`);
      splits[index] = judge(index, split, label, null);
    }
  }
  const table = {
    plan: input.plan,
    source: { kind: source.kind, file: source.file, heading_line: document ? source.heading_line : null, sha256: found.sha256 },
    items: texts.map((text, index) => ({
      item: index + 1, text, mode: rows[index].mode, turns: rows[index].turns,
      source: "user", evidence: { approvalRef: input.approvalRef },
      ...(splits[index] === null ? {} : { split: splits[index] }),
      ...(origins[index] === null ? {} : { origins: origins[index] }),
      ...(bases[index] === null ? {} : { bases: bases[index] }),
    })),
    ...(common === null ? {} : { common }),
  };
  if (steps) {
    table.source.from = {
      file: source.from.file, heading_line: source.from.heading_line, sha256: original.sha256, items: original.items.length,
      marks: original.items.flatMap((text, index) => marksOfLine(text.split("\n", 1)[0]).map((mark) => ({ item: index + 1, mark }))),
      ...(source.from.taskflow === true ? { taskflow: true } : {}),
    };
  }
  return table;
}

function currentSha256(source) {
  try {
    if (source.kind === "taskflow-next-steps") return extractTaskflow(source.file).sha256;
    return extractDocument(source.file, source.heading_line).sha256;
  } catch {
    return null;
  }
}

module.exports = { interactive, marksOfLine, withoutMetadata, currentSha256, extractDocument, extractTaskflow, initialTable, publish, publishProblem };
if (require.main === module) {
  const oneLine = (text) => String(text).replace(/[\r\n]+/g, " ");
  try {
    if (process.argv.length !== 3) invalid("wrong number of arguments");
    const table = initialTable(process.argv[2]);
    const file = publish(process.argv[2], table);
    process.stdout.write(`OK task-sources plan=${table.plan} items=${table.items.length} file=${file}\n`);
  } catch (error) {
    if (error instanceof UsageError) {
      process.stderr.write(`task_sources: ${oneLine(error.message)}\n${USAGE_LINE}\n`);
      process.exitCode = EXIT_USAGE;
    } else if (error instanceof Refusal) {
      process.stderr.write(`task_sources: ${oneLine(error.message)}\n`);
      process.exitCode = EXIT_REFUSED;
    } else {
      process.stderr.write(`task_sources: internal error: ${oneLine(error && error.stack ? error.stack : error)}\n`);
      process.exitCode = EXIT_INTERNAL;
    }
  }
}
