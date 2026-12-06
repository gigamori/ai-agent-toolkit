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

const fail = (message) => { throw new Error(message); };
const invalid = (message) => { throw new UsageError(message); };
const refuse = (message) => { throw new Refusal(message); };
const nonempty = (value) => typeof value === "string" && value.trim() !== "";
const modes = new Set(["auto-plan", "auto-survey", "auto-execute"]);
const INTERACTIVE_MODES = new Set(["ask", "discuss", "brainstorm", "organize", "explain"]);
const interactive = (mode) => INTERACTIVE_MODES.has(mode);

function items(rows, withSource) {
  if (!Array.isArray(rows)) fail("expected item rows");
  const ids = new Set();
  for (const row of rows) {
    if (!row || !Number.isSafeInteger(row.item) || row.item < 1 || ids.has(row.item) || !nonempty(row.text)) {
      fail("missing, invalid or duplicate source item");
    }
    if (withSource && (!['user', 'model'].includes(row.source) || !row.evidence ||
        !(nonempty(row.evidence.approvalRef) || (nonempty(row.evidence.plan) &&
            Number.isSafeInteger(row.evidence.item) && row.evidence.item > 0)))) {
      fail("previous item has no valid provenance");
    }
    ids.add(row.item);
  }
  return rows;
}

function byText(rows) {
  const groups = new Map();
  for (const row of rows) groups.set(row.text, [...(groups.get(row.text) ?? []), row]);
  return groups;
}

function derive(input) {
  const { plan, approvalRef, origin, next, prior, remaining, approvedItems } = input;
  if (!nonempty(plan) || !nonempty(approvalRef) || !['human', 'model'].includes(origin)) {
    fail("invalid plan origin or approval reference");
  }
  const rows = items(next, false);
  if (!prior || !nonempty(prior.plan) || prior.plan === plan) fail("missing or invalid prior plan");
  const old = new Map(items(prior.items, true).map((row) => [row.item, row]));
  const available = items(remaining, false).map(({ item, text }) => {
    const row = old.get(item);
    if (!row || row.text !== text) fail(`remaining item ${item} does not match its prior provenance`);
    return row;
  });
  if (origin === 'model' && approvedItems != null) fail("model cannot approve items as user work");
  const explicit = new Set(approvedItems ?? []);
  if ([...explicit].some((id) => !rows.some(({ item }) => item === id))) fail("unknown explicitly approved item");
  const previousGroup = byText(available);
  const newGroup = byText(rows);
  return { plan, items: rows.map(({ item, text, mode }) => {
    const matches = previousGroup.get(text);
    const from = matches?.length === 1 && newGroup.get(text).length === 1 ? matches[0] : null;
    const restricted = /\(\s*(model|pj|thinking|agent):/.test(text.split('\n', 1)[0]);
    if (origin === 'model' && ((modes.has(mode) && from?.mode !== mode) || (restricted && !from))) {
      fail(`model tail item ${item} requires an unchanged, unique prior item for its authority`);
    }
    if (explicit.has(item)) return { item, text, mode, source: 'user', evidence: { approvalRef } };
    if (from) return { item, text, mode, source: from.source, evidence: { plan: prior.plan, item: from.item } };
    return { item, text, mode, source: 'model', evidence: { approvalRef } };
  }) };
}

const REFUSED_FIELDS = ["next", "text", "prior", "remaining", "approvedItems"];
const INPUT_FIELDS = ["plan", "approvalRef", "origin", "source", "items"];
const ROW_FIELDS = ["mode", "turns"];
const DOCUMENT_FIELDS = ["kind", "file", "heading_line"];
const TASKFLOW_FIELDS = ["kind", "file"];
const PLAN_RE = /^[A-Za-z0-9_][A-Za-z0-9._-]*$/;
const FENCE_OPEN_RE = /^ {0,3}(`{3,}|~{3,})(.*)$/;
const FENCE_CLOSE_RE = /^ {0,3}(`{3,}|~{3,})[ \t]*$/;
const HEADING_RE = /^ {0,3}(#{1,6})(?:[ \t]|$)/;
const TASK_REGION_RE = /^<!--\s*@(?:log|notes):begin/;
const ITEM_START_RE = /^\d+[.)][ \t]+\S/;
const LIST_LINE_RE = /^(?:[-*+]|\d+[.)])[ \t]/;
const ORDINAL_RE = /^\d+[.)][ \t]+/;
const DRAFTED_FILE = "drafted-todolist.md";
const WORKFLOW_STEP_RE = /\(\s*workflow-step\s*:\s*[^)\s][^)]*\)/;

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);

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
  for (let i = first; i < last; i++) {
    if (!marks[i].fenced && ITEM_START_RE.test(lines[i].text)) found.push([lines[i].text.replace(ORDINAL_RE, "")]);
    else if (found.length > 0) found[found.length - 1].push(lines[i].text);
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
    if (body.length > 0) items.push(body.join("\n"));
  }
  return { items, bulleted, sha256: crypto.createHash("sha256").update(text.slice(from, to), "utf8").digest("hex") };
}

function extractTaskflow(file) {
  const steps = stepsOf(slurp(file, readText));
  if (steps.reason) refuse(`the task file has no usable Next Steps (${steps.reason})`);
  return { items: steps.items, sha256: steps.sha256 };
}

function checkSource(source) {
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

function publish(inputFile, table) {
  const target = path.join(path.dirname(path.resolve(inputFile)), `${table.plan}-task-sources.json`);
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
    invalid('origin must be "initial": amendments go through delegation_plan.js amend-todolist');
  }
  if (typeof input.plan !== "string" || !PLAN_RE.test(input.plan)) invalid("plan must be a plain name without path separators");
  if (!nonempty(input.approvalRef)) invalid("approvalRef must be a non-empty string");
  const source = checkSource(input.source);
  const rows = checkRows(input.items);
  const document = source.kind === "document";
  const found = document ? extractDocument(source.file, source.heading_line) : extractTaskflow(source.file);
  if (found.bulleted) {
    refuse("the source has list lines but no numbered line: number the steps (a source with no list line at all is read as one step)");
  }
  if (document && path.basename(source.file).toLowerCase() === DRAFTED_FILE) {
    const bare = found.items.findIndex((text) => !WORKFLOW_STEP_RE.test(text.split("\n", 1)[0]));
    if (bare !== -1) refuse(`${DRAFTED_FILE} item ${bare + 1} has no (workflow-step: ID): a drafted todolist is a workflow skeleton, and a request is saved as input-todolist.md`);
  }
  if (rows.length !== found.items.length) {
    refuse(`items has ${rows.length} entries but the source holds ${found.items.length} items (a source with no numbered line is one item)`);
  }
  return {
    plan: input.plan,
    source: { kind: source.kind, file: source.file, heading_line: document ? source.heading_line : null, sha256: found.sha256 },
    items: found.items.map((text, index) => ({
      item: index + 1, text, mode: rows[index].mode, turns: rows[index].turns,
      source: "user", evidence: { approvalRef: input.approvalRef },
    })),
  };
}

module.exports = { derive, interactive };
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
