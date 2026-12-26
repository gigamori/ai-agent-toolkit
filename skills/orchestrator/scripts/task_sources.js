#!/usr/bin/env node
"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");
const { EXIT_REFUSED, Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { readText, stepsOf } = require("./taskflow_pj");

const EXIT_USAGE = 64;
const EXIT_INTERNAL = 70;
const USAGE_LINE = "usage: node task_sources.js <plan-sources-input.json>";
const FOLLOW_UP_USAGE = "usage: node task_sources.js follow-up --run <earlier run dir> [--name <deliverable>]";
const DELIVERABLE_RE = /^[0-9]{2,}-(?:survey|plan|execute|debug|review-process|review-dev|review-doc)(?:-attempt[0-9]+)?\.md$/;

const invalid = (message) => { throw new UsageError(message); };
const refuse = (message) => { throw new Refusal(message); };
const INTERACTIVE_MODES = new Set(["ask", "discuss", "brainstorm", "organize", "explain"]);
const interactive = (mode) => INTERACTIVE_MODES.has(mode);

const STEPS_FILE = "steps.md";
const PAREN_MARK_RE = /\(\s*(model|thinking|pj|agent|workflow-step)\s*:\s*([^)]*?)\s*\)/g;
const AUTO_MARK_RE = /\bauto-(?:survey|plan|execute)\b/g;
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
const SPLIT_REASON_NAMES = ["boundary", "review", "parallel", "capacity", "deliverable", "user", "approval"];
const SPLIT_MARK_RE = /[ \t]*\(\s*split\s*:\s*([^)]*?)\s*\)/;
const FROM_MARK_RE = /[ \t]*\(\s*from\s*:\s*([^)]*?)\s*\)/;
const BASIS_MARK_RE = /[ \t]*\(\s*basis\s*:\s*([^)]*?)\s*\)/;
const CARRIES_MARK_RE = /[ \t]*\(\s*carries\s*:\s*([^)]*?)\s*\)/g;
const WHEN_MARK_RE = /[ \t]*\(\s*when\s*:\s*([^)]*?)\s*\)/g;
const SPLIT_REASON_RE = /^[ \t]*split-reason:[ \t]*(.*?)[ \t]*$/;
const EXPLICIT_RE = /\(\s*(model|thinking|agent|effort|workflow-step)\s*:\s*([^)]*?)\s*\)/g;
const METADATA_RE = /[ \t]*\(\s*(?:model|thinking|pj|agent|effort|workflow-step)\s*:\s*[^)]*?\s*\)/g;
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

function slurp(file, read) {
  return read(file);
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
    if (mark.fenced || mark.level === 0) {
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
  let firstItem = -1;
  let lateCommon = null;
  for (let i = first; i < last; i++) {
    if (!marks[i].fenced && ITEM_START_RE.test(lines[i].text)) {
      if (firstItem === -1) firstItem = i;
      found.push([lines[i].text.replace(ORDINAL_RE, "")]);
    } else if (found.length > 0) {
      found[found.length - 1].push(lines[i].text);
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
    }
  }
  const preamble = firstItem === -1 ? [] : lines.slice(headingLine === 0 ? first : first + 1, firstItem)
    .map(({ text: line }, offset) => ({ text: line, heading: marks[(headingLine === 0 ? first : first + 1) + offset].level > 0 }));
  return { items, preamble, lateCommon, bulleted, numbered: found.length > 0, sha256: crypto.createHash("sha256").update(text.slice(from, to), "utf8").digest("hex") };
}

function extractTaskflow(file) {
  const steps = stepsOf(slurp(file, readText));
  if (steps.reason) refuse(`the task file has no usable Next Steps (${steps.reason})`);
  return { items: steps.items, sha256: steps.sha256 };
}

const itemSha256 = (text) => crypto.createHash("sha256").update(text, "utf8").digest("hex");

function checkFrom(from) {
  if (!isObject(from)) invalid("source.from must be an object");
  if (typeof from.file !== "string" || !path.isAbsolute(from.file)) invalid("source.from file must be an absolute path");
  if (!(Number.isSafeInteger(from.heading_line) && from.heading_line >= 0)) {
    invalid("source.from heading_line must be an integer of 0 or more");
  }
  if (from.taskflow !== undefined && typeof from.taskflow !== "boolean") invalid("source.from taskflow must be true or false");
}

function checkSource(source, inputFile) {
  const document = source.kind === "document";
  if (document) {
    const ownSteps = sameFile(source.file, path.join(path.dirname(path.resolve(inputFile)), STEPS_FILE));
    if (ownSteps && source.from === undefined) {
      invalid(`source ${STEPS_FILE} in the run directory needs "from": the document and heading line its steps were written from`);
    }
    if (source.from !== undefined) {
      checkFrom(source.from);
      if (sameFile(source.from.file, source.file)) invalid(`source.from must name the document, not ${STEPS_FILE} itself`);
    }
  }
  return source;
}

function checkRows(rows) {
  const owner = new Map();
  rows.forEach((row, index) => {
    const label = `item ${index + 1}`;
    if (interactive(row.mode)) {
      if (row.turns.length > 0) {
        invalid(`${label} is the interactive mode ${row.mode}: its turns must be an empty array`);
      }
    } else if (row.turns.length === 0) {
      invalid(`${label} needs a non-empty turns array`);
    }
    for (const key of row.turns) {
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
    return fs.readFileSync(file).equals(Buffer.from(content, "utf8"));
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
    if (error.code !== "EEXIST") throw error;
    if (holdsExactly(target, content)) return reported;
    refuse(`output file already exists: ${target}`);
  }
  fs.writeFileSync(fd, content);
  fs.closeSync(fd);
  return reported;
}

const squeeze = (text) => text.replace(/\s+/g, " ").trim();

// The words a split-reason quotes, in ASCII double quotes or \u300c\u300d.
const quotesOf = (text) => [...text.matchAll(QUOTE_RE)].map((match) => squeeze(match[1] ?? match[2]));

function explicitOf(line) {
  const found = {};
  for (const match of line.matchAll(EXPLICIT_RE)) found[match[1]] = squeeze(match[2]);
  return found;
}

const cellsOf = (line) => {
  const parts = line.split("|").map((cell) => cell.trim());
  parts.shift();
  if (line.trimEnd().endsWith("|")) parts.pop();
  return parts;
};
const idsIn = (cell) => cell.split(",").map((part) => part.trim()).filter((part) => part !== "");

function readWorkflow(file) {
  const lines = slurp(file, (name) => fs.readFileSync(name, "utf8")).replace(/\r\n/g, "\n").split("\n");
  const rows = new Map();
  const apart = [];
  let section = null;
  let header = null;
  for (const line of lines) {
    if (/^##[ \t]/.test(line)) {
      section = /^##[ \t]+Recommended step sequence[ \t]*$/.test(line) ? "sequence" : /^##[ \t]+Rows kept in separate turns[ \t]*$/.test(line) ? "apart" : null;
      header = null;
      continue;
    }
    if (section === null || !line.startsWith("|")) continue;
    const cells = cellsOf(line);
    if (cells.every((cell) => /^:?-+:?$/.test(cell) || cell === "")) continue;
    if (header === null) {
      header = cells.map((cell) => cell.toLowerCase());
      continue;
    }
    if (section === "apart") {
      apart.push({ left: idsIn(cells[0] ?? ""), right: idsIn(cells[1] ?? ""), reason: cells[2] ?? "" });
      continue;
    }
    const at = (name) => header.indexOf(name);
    const id = cells[at("id")] ?? "";
    if (id === "") continue;
    if (rows.has(id)) refuse(`workflowSpec ${file} lists row ${id} twice`);
    const effort = at("effort") === -1 ? "" : cells[at("effort")] ?? "";
    const when = at("when") === -1 ? "" : cells[at("when")] ?? "";
    rows.set(id, { pin: ["basic", "pro", "ultra"].includes(effort) ? effort : null, when: when === "" || when === "-" ? null : when });
  }
  if (rows.size === 0) refuse(`workflowSpec ${file} has no recommended step table`);
  for (const [id, row] of rows) {
    if (row.when !== null && !rows.has(row.when)) refuse(`workflowSpec ${file}: row ${id}: its when cell names ${row.when}, which the sequence lacks`);
  }
  for (const pair of apart) {
    const unknown = [...pair.left, ...pair.right].find((id) => !rows.has(id));
    if (unknown !== undefined) refuse(`workflowSpec ${file}: Rows kept in separate turns names row ${unknown}, which the sequence lacks`);
  }
  return { rows, apart };
}

// The rows of the workflow a step's first line covers: the first is its main
// row, the others are rows it handles in the same turn.
function checkWorkflowRows(line, workflow, label, fail) {
  const named = explicitOf(line)["workflow-step"];
  if (named === undefined) return [];
  const ids = named.split(",").map((part) => part.trim());
  const seen = new Set();
  for (const id of ids) {
    if (id === "") fail(`${label} names an empty workflow row`);
    if (seen.has(id)) fail(`${label} lists row ${id} twice`);
    seen.add(id);
    if (!workflow.rows.has(id)) fail(`${label} names row ${id}, which the workflow spec does not list`);
  }
  for (let i = 0; i < ids.length; i++) {
    for (let j = i + 1; j < ids.length; j++) {
      const pair = workflow.apart.find((entry) => (entry.left.includes(ids[i]) && entry.right.includes(ids[j])) || (entry.left.includes(ids[j]) && entry.right.includes(ids[i])));
      if (pair !== undefined) fail(`${label} covers rows ${ids[i]} and ${ids[j]} of the workflow, which it keeps in separate turns (${pair.reason})`);
    }
  }
  const main = workflow.rows.get(ids[0]).pin;
  for (const id of ids.slice(1)) {
    const pin = workflow.rows.get(id).pin;
    if (pin !== null && pin !== main) fail(`${label} covers row ${id}, which pins effort ${pin}, beside its main row ${ids[0]}, which ${main === null ? "does not pin it" : `pins ${main}`}: split them`);
  }
  return ids;
}

function readSplit(rows, label) {
  const mark = SPLIT_MARK_RE.exec(rows[0]);
  if (mark === null) return null;
  const reason = squeeze(mark[1]);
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
    invalid(`${label} has text before its first numbered line that does not start with "${COMMON_MARK}"`);
  }
  return preamble.slice(preamble.indexOf(loose[0]) + 1).map((line) => line.text).join("\n").trim();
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

function judgeSplit({ label, previous, current, split, carriedEfforts, requestFile, conditionDiffers = false }) {
  const before = explicitOf(previous);
  const after = explicitOf(current);
  let marksDiffer = ["model", "thinking", "agent"].some((key) => (before[key] ?? null) !== (after[key] ?? null));
  if (!marksDiffer && before.effort !== undefined && after.effort !== undefined && before.effort !== after.effort
    && (carriedEfforts === null || (carriedEfforts.has(before.effort) && carriedEfforts.has(after.effort)))) {
    marksDiffer = true;
  }
  if (split === null) {
    if (conditionDiffers) return { reason: null, exempt: "run condition" };
    if (marksDiffer) return { reason: null, exempt: "marks" };
    return invalid(`${label} has no reason for the boundary before it: give (split: <reason>) and a split-reason line, or merge it into the previous step`);
  }
  const { reason, text } = split;
  if (!SPLIT_REASON_NAMES.includes(reason)) invalid(`${label} has (split: ${reason}), which is not one of ${SPLIT_REASON_NAMES.join(", ")}`);
  if (reason === "approval" && quotesOf(text).length === 0) {
    invalid(`${label} has (split: approval), and its split-reason quotes nothing: quote the user's words in ASCII double quotes ("...") or \u300c\u300d`);
  }
  if (reason === "user") {
    const quotes = quotesOf(text);
    if (quotes.length === 0) {
      invalid(`${label} split-reason for user must quote the user's words in ASCII double quotes ("...") or \u300c\u300d`);
    }
    const request = squeeze(fs.readFileSync(requestFile, "utf8"));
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

// Every (carries:) mark of a first line, taken together: the step numbers in
// any order, each once, ascending.
function readCarries(lists, label) {
  const numbers = lists.flatMap((list) => list.split(",").map((part) => part.trim()));
  if (numbers.some((part) => !/^[1-9][0-9]*$/.test(part))) {
    invalid(`${label} (carries: ...) must list step numbers of the run it continues, each from 1`);
  }
  return [...new Set(numbers.map(Number))].sort((a, b) => a - b);
}

function readBases(list) {
  return list.split(",").map((part) => part.trim());
}

function initialTable(inputFile) {
  const input = JSON.parse(fs.readFileSync(inputFile, "utf8").replace(/^\uFEFF/, ""));
  if (input.userEdited !== undefined && typeof input.userEdited !== "boolean") invalid("userEdited must be true or false");
  if (input.continuing !== undefined && typeof input.continuing !== "boolean") invalid("continuing must be true or false");
  const source = checkSource(input.source, inputFile);
  const rows = checkRows(input.items);
  const document = source.kind === "document";
  const steps = source.from !== undefined;
  const found = document ? extractDocument(source.file, source.heading_line) : extractTaskflow(source.file);
  const original = !steps ? null
    : source.from.taskflow === true ? extractTaskflow(source.from.file) : extractDocument(source.from.file, source.from.heading_line);
  if (found.bulleted) {
    const message = "the source has list lines but no numbered line: number the steps";
    const whole = "(a source with no list line at all is read as one step)";
    if (steps) invalid(`${STEPS_FILE}: ${message} ${whole}`);
    refuse(`${message}, or launch again with --plan to have them designed ${whole}`);
  }
  const workflow = input.workflowSpec === undefined ? null : readWorkflow(input.workflowSpec);
  if (steps) {
    if (found.lateCommon !== null) {
      invalid(`${STEPS_FILE} has "${COMMON_MARK}" on line ${found.lateCommon.line}, inside step ${found.lateCommon.step}: the block common to every step goes before the first numbered line`);
    }
    const carried = new Set(original.items.flatMap((text) => marksOfLine(text.split("\n", 1)[0])));
    for (let index = 0; index < found.items.length; index++) {
      const added = marksOfLine(found.items[index].split("\n", 1)[0]).find((mark) => {
        if (carried.has(mark)) return false;
        const step = /^\(workflow-step: (.*)\)$/.exec(mark);
        if (step === null || workflow === null) return true;
        return false;
      });
      if (added !== undefined) {
        invalid(`${STEPS_FILE} step ${index + 1} carries ${added}, which the document's steps do not: a step takes only the metadata the document gives`);
      }
    }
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
  const carries = new Array(count).fill(null);
  const common = document ? readCommon(found.preamble, steps ? STEPS_FILE : "the source document", steps) : null;
  const whens = new Array(count).fill(null);
  const judge = (index, split, label, carriedEfforts) => judgeSplit({
    label, previous: found.items[index - 1].split("\n", 1)[0],
    current: found.items[index].split("\n", 1)[0], split, carriedEfforts, requestFile,
    conditionDiffers: whens[index - 1] !== whens[index],
  });
  if (steps) {
    found.items.forEach((text, index) => {
      const label = `${STEPS_FILE} step ${index + 1}`;
      const marks = [...text.split("\n", 1)[0].matchAll(WHEN_MARK_RE)];
      if (marks.length === 0) return;
      const value = squeeze(marks[0][1]);
      if (marks.length > 1) invalid(`${label} carries more than one (when:) mark`);
      if (!/^[1-9][0-9]*$/.test(value) || Number(value) >= index + 1) invalid(`${label} (when: ${value}) must name one earlier step of this list by its number`);
      whens[index] = Number(value);
    });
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
        texts[index] = split.body.join("\n");
      }
      if (index === 0) return;
      splits[index] = judge(index, split, label, carriedEfforts);
    });
    found.items.forEach((text, index) => {
      const label = `${STEPS_FILE} step ${index + 1}`;
      const first = text.split("\n", 1)[0];
      const given = FROM_MARK_RE.exec(first);
      if (given !== null) origins[index] = readOrigins(given[1], original.items.length, label);
      if (origins[index] === null && source.from.taskflow === true && input.userEdited !== true && input.continuing !== true) {
        invalid(`${label} names no item of the task's Next Steps: end its first line with (from: <numbers of the task items it comes from>)`);
      }
      const based = BASIS_MARK_RE.exec(first);
      if (based !== null) bases[index] = readBases(based[1]);
      const carried = [...first.matchAll(CARRIES_MARK_RE)].map((match) => match[1]);
      if (carried.length > 0) {
        if (input.continuing !== true) invalid(`${label} carries a (carries: ...) mark, which only a plan that continues a run takes`);
        carries[index] = readCarries(carried, label);
      }
      const rowsOfText = texts[index].split("\n");
      rowsOfText[0] = rowsOfText[0].replace(FROM_MARK_RE, "").replace(BASIS_MARK_RE, "").replace(CARRIES_MARK_RE, "").replace(WHEN_MARK_RE, "");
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
    for (let index = 1; index < count; index++) {
      const rowsOfEntry = entries.get(index + 1);
      const label = `${SPLIT_REASONS_FILE} entry ${index + 1}`;
      const split = rowsOfEntry === undefined ? null : readSplit(rowsOfEntry, label);
      if (rowsOfEntry !== undefined && split === null) invalid(`${label} has no (split: ...) mark`);
      splits[index] = judge(index, split, label, null);
    }
  }
  if (workflow !== null) {
    found.items.forEach((text, index) => {
      const label = steps ? `${STEPS_FILE} step ${index + 1}` : `item ${index + 1}`;
      const fail = (message) => (steps ? invalid(message) : refuse(message));
      const covered = checkWorkflowRows(text.split("\n", 1)[0], workflow, label, fail);
      const plain = covered.find((id) => workflow.rows.get(id).when === null);
      if (whens[index] !== null && plain !== undefined) fail(`${label} carries (when: ${whens[index]}) but covers row ${plain}, which the workflow does not declare conditional`);
    });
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
      ...(carries[index] === null ? {} : { carries: carries[index] }),
      ...(whens[index] === null ? {} : { when: whens[index] }),
    })),
    ...(common === null ? {} : { common }),
  };
  if (steps) {
    table.source.from = {
      file: source.from.file, heading_line: source.from.heading_line, sha256: original.sha256, items: original.items.length,
      marks: original.items.flatMap((text, index) => marksOfLine(text.split("\n", 1)[0]).map((mark) => ({ item: index + 1, mark }))),
      ...(source.from.taskflow === true ? { taskflow: true, item_sha256: original.items.map(itemSha256) } : {}),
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

function listsOf(file) {
  const lines = splitLines(slurp(file, (name) => fs.readFileSync(name, "utf8")).replace(/\r\n/g, "\n"));
  const marks = classify(lines);
  const found = new Map();
  let heading = { line: 0, text: "(the whole file)" };
  for (let index = 0; index < lines.length; index++) {
    if (marks[index].fenced) continue;
    if (TASK_REGION_RE.test(lines[index].text)) break;
    if (marks[index].level > 0) heading = { line: index + 1, text: lines[index].text.trim() };
    else if (ITEM_START_RE.test(lines[index].text) && !found.has(heading.line)) found.set(heading.line, heading);
  }
  return [...found.values()].map((entry) => ({ heading_line: entry.line, heading: entry.text, items: extractDocument(file, entry.line).items.length }));
}

function followUp(runDir, name) {
  const { decide, loadRun, outputsOf } = require("./exec_state");
  const st = loadRun(runDir);
  const files = fs.readdirSync(st.run).filter((entry) => DELIVERABLE_RE.test(entry)).sort();
  let chosen = null;
  let from = "none";
  if (name !== undefined) {
    const resolved = path.isAbsolute(name) ? path.resolve(name) : path.join(st.run, name);
    const hit = files.find((entry) => sameFile(path.join(st.run, entry), resolved));
    if (hit === undefined) refuse(`${name} is no deliverable of this run; its deliverables are: ${files.join(", ") || "none"}`);
    chosen = path.join(st.run, hit);
    from = "named";
  } else {
    const decided = decide(st);
    const planned = st.plan.turns.filter((turn) => turn.mode !== null && turn.mode.replace(/^auto-/, "") === "plan" && decided.completeKeys.has(turn.key) && !decided.skipped.has(turn.key));
    const last = planned[planned.length - 1];
    const written = last === undefined ? undefined : outputsOf(st, decided, last.key)[0];
    if (written !== undefined && fs.existsSync(written)) {
      chosen = path.resolve(written);
      from = "last-accepted-plan";
    }
  }
  const lists = chosen === null ? [] : listsOf(chosen);
  return { deliverable: chosen === null ? null : chosen.split(path.sep).join("/"), from, lists };
}

function opFollowUp(args) {
  const { flags, positional } = parseArguments(args, ["run", "name"]);
  if (positional.length > 0) invalid(`unexpected argument: ${positional[0]}`);
  const found = followUp(requireFlag(flags, "run"), flags.name);
  const rows = found.lists.map((entry) => `list heading_line=${entry.heading_line} items=${entry.items} heading=${entry.heading}\n`);
  process.stdout.write(`OK follow-up deliverable=${found.deliverable ?? "none"} from=${found.from} lists=${found.lists.length}\n${rows.join("")}`);
}

module.exports = { interactive, marksOfLine, withoutMetadata, currentSha256, extractDocument, extractTaskflow, itemSha256, initialTable, publish, publishProblem, listsOf, followUp, quotesOf };
if (require.main === module) {
  const oneLine = (text) => String(text).replace(/[\r\n]+/g, " ");
  const following = process.argv[2] === "follow-up";
  try {
    if (following) opFollowUp(process.argv.slice(3));
    else {
      const table = initialTable(process.argv[2]);
      const file = publish(process.argv[2], table);
      process.stdout.write(`OK task-sources plan=${table.plan} items=${table.items.length} file=${file}\n`);
    }
  } catch (error) {
    if (error instanceof UsageError) {
      process.stderr.write(`task_sources: ${oneLine(error.message)}\n${following ? FOLLOW_UP_USAGE : USAGE_LINE}\n`);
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
