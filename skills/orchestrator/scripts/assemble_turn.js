"use strict";

const fs = require("fs");
const path = require("path");
const { Refusal, UsageError } = require("./gate_util");

// Loaded by buildCall, not at require time.
let fragments;
const COMMON_MARK = "Common to every step:";

const modes = new Set(["survey", "plan", "execute", "auto-survey", "auto-plan", "auto-execute", "debug", "review-process", "review-dev", "review-doc"]);
const kinds = new Set(["planned", "recovery-debug", "recovery-reexecute", "decision-turn", "decision-rerun"]);
const control = /[\x00-\x1f\x7f\u2028\u2029]/u;
const absolute = (p) => typeof p === "string" && !control.test(p) && (path.posix.isAbsolute(p) || path.win32.isAbsolute(p));
// fail: the input JSON is wrong (exit 64). refuse: approved text is rejected (exit 1).
function fail(message) { throw new UsageError(message); }
function refuse(message) { throw new Refusal(message); }
function text(value, name) {
  if (typeof value !== "string" || !value.trim()) fail(`${name}: expected non-empty string`);
  return value;
}
function absolutePath(value, name) {
  if (!absolute(value)) fail(`${name}: expected absolute path`);
  return value;
}
const mask = (value) => value.replace(/[^\n]/g, "\0");

function maskSpans(value) {
  const ticks = [...value.matchAll(/`+/g)];
  const next = new Map();
  const close = [];
  for (let i = ticks.length - 1; i >= 0; --i) {
    const width = ticks[i][0].length;
    close[i] = next.get(width);
    next.set(width, i);
  }
  let from = 0;
  const parts = [];
  for (let i = 0; i < ticks.length; ++i) {
    const start = ticks[i].index;
    let previous = start;
    while (previous > 0 && value[previous - 1] === "\\") --previous;
    if ((start - previous) % 2 || close[i] === undefined) continue;
    i = close[i];
    const end = ticks[i].index + ticks[i][0].length;
    parts.push(value.slice(from, start), mask(value.slice(start, end)));
    from = end;
  }
  return parts.join("") + value.slice(from);
}

function maskCode(value) {
  const lines = value.split("\n");
  let paragraph = 0;
  function flush(end) {
    const masked = maskSpans(lines.slice(paragraph, end).join("\n")).split("\n");
    for (let j = paragraph; j < end; ++j) lines[j] = masked[j - paragraph];
  }
  for (let i = 0; i < lines.length; ++i) {
    const open = /^ {0,3}(`{3,}(?!`)[^`]*|~{3,}.*)$/.exec(lines[i]);
    if (open) {
      flush(i);
      const fence = /^(`+|~+)/.exec(open[1])[0];
      const close = new RegExp(`^ {0,3}${fence[0]}{${fence.length},}[ \\t]*$`);
      let j = i + 1;
      while (j < lines.length && !close.test(lines[j])) ++j;
      if (j === lines.length) return lines.join("\n"); // Unclosed: not a quotation.
      for (; i <= j; ++i) lines[i] = mask(lines[i]);
      paragraph = i;
      --i;
    } else if (!lines[i].trim()) {
      flush(i);
      paragraph = i + 1;
    }
  }
  flush(lines.length);
  return lines.join("\n");
}

function checkBody(value, name, quotations = true) {
  if (value == null) return;
  text(value, name);
  // Only mask closed quotations; keep physical newline positions for diagnostics.
  const normalized = value.replace(/\r\n?|[\u2028\u2029]/gu, "\n");
  const masked = quotations ? maskCode(normalized) : normalized;
  const bare = /(^|[^\p{L}\p{N}_])pj:\s*(?:[\p{L}\p{N}_-]+|\?)/iu.exec(masked);
  const block = /^[ \t]*Project rules[ \t]*:/im.exec(masked);
  const hit = bare && block ? (bare.index < block.index ? bare : block) : bare || block;
  if (hit) {
    const offset = hit.index + (hit === bare ? hit[1].length : 0);
    refuse(`${name}:${masked.slice(0, offset).split("\n").length}: ${hit === block ? "project rules block" : "bare project tag"}`);
  }
}
const baseMode = (mode) => mode.replace(/^auto-/, "");

function lastReplySentence(input) {
  if (input.lastReply == null) return null;
  if (input.kind !== "decision-rerun") fail("lastReply: only a decision-rerun takes the previous attempt's record");
  const sentence = fragments.lastReply.replaceAll("<last reply path>", () => absolutePath(input.lastReply, "lastReply"));
  checkBody(sentence, "lastReply", false);
  return sentence;
}

// The plan's source table that task_sources.js wrote: the block common to
// every step, the document a model wrote the steps from, and the document
// every turn reads (that one, or the source file itself).
function readSourceTable(file) {
  absolutePath(file, "sources");
  let table;
  try {
    table = JSON.parse(fs.readFileSync(file, "utf8"));
  } catch (error) {
    fail(`sources: cannot read the source table: ${error.code ?? "not valid JSON"}`);
  }
  const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
  if (!isObject(table) || !isObject(table.source)) fail("sources: the source table is not an object with a source");
  if (table.common !== undefined && (typeof table.common !== "string" || !table.common.trim())) fail("sources: common must be non-empty text");
  const from = table.source.from;
  if (from !== undefined && (!isObject(from) || !absolute(from.file))) fail("sources: source.from.file must be an absolute path");
  const document = from === undefined ? table.source.file : from.file;
  if (!absolute(document)) fail("sources: source.file must be an absolute path");
  return { common: table.common, from: from === undefined ? null : from.file, document: document.split(path.sep).join("/") };
}

function approvalSentence(input, from) {
  if (input.taskSource === "model") return fragments.modelTask;
  if (input.approval === "auto-invocation" && from !== null) {
    const sentence = fragments.autoStepsTask.replaceAll("<document path>", () => from);
    checkBody(sentence, "sources", false);
    return sentence;
  }
  return fragments.approvedTask;
}

function prompt(input, handoff) {
  if (!input || typeof input !== "object" || Array.isArray(input)) fail("input: expected object");
  if (Object.hasOwn(input, "routedModelFork")) fail("routedModelFork: not accepted: who answers a fork is set by the run's decider, whoever wrote its sides");
  const { mode, kind, role, task, part, inputs, project, deliverable, remaining } = input;
  if (!modes.has(mode)) fail("mode: invalid autonomous mode");
  const base = baseMode(mode);
  const hasAsk = ["plan", "survey", "execute"].includes(base);
  if (hasAsk && !["user", "model"].includes(input.taskSource)) fail("taskSource: expected user or model");
  if (hasAsk && !["user-plan", "auto-invocation"].includes(input.approval)) fail("approval: expected user-plan or auto-invocation");
  if (!kinds.has(kind)) fail("kind: invalid turn kind");
  if (kind === "decision-turn" && mode !== "review-dev") fail("decision-turn requires review-dev");
  if (role != null && (typeof role !== "string" || !role.trim() || control.test(role))) fail("role: expected single line");
  checkBody(role, "role", false);
  checkBody(task, "task");
  checkBody(part, "part");
  text(task, "task");
  if (!Array.isArray(inputs) || inputs.some((p) => !absolute(p))) fail("inputs: expected absolute paths");
  absolutePath(deliverable, "deliverable");
  const sourceTable = readSourceTable(input.sources);
  checkBody(sourceTable.common, "common");
  const readMode = (name) => fs.readFileSync(path.join(__dirname, "..", "modes", name + ".md"), "utf8").replace(/\r\n/g, "\n").replace(/\n$/, "");
  const pieces = [readMode(role ? "_meta_role" : "_meta")];
  if (role) pieces.push(`role: ${role}`);
  pieces.push(`mode: ${mode}`, readMode(mode), readMode("_common"), `Task: ${task}`);
  if (part != null) pieces.push(`Part: ${part}`);
  if (sourceTable.common !== undefined) pieces.push(`${COMMON_MARK}\n${sourceTable.common}`);
  if (hasAsk) pieces.push(approvalSentence(input, sourceTable.from));
  for (const sentence of gateSentences(input.approvals)) pieces.push(sentence);
  if (kind === "recovery-debug" || kind === "recovery-reexecute") {
    if (inputs.length === 0) fail(`inputs: a ${kind} turn reads the earlier turn's file first`);
    pieces.push(kind === "recovery-debug" ? fragments.recoveryDebug : fragments.recoveryReexecute);
  }
  const context = inputs.includes(sourceTable.document) ? inputs : [...inputs, sourceTable.document];
  pieces.push(`Context to read: ${context.join(", ")}`);
  if (handoff !== null && input.harness === "cc") pieces.push(handoff);
  if (project !== null) {
    if (!project || typeof project !== "object" || Array.isArray(project)) fail("project: expected resolved object or null");
    const name = text(project.name, "project.name");
    if (!/^[\p{L}\p{N}_-]+$/u.test(name) || name === "none") fail("project.name: invalid");
    const dir = absolutePath(project.dir, "project.dir");
    const index = absolutePath(project.index, "project.index");
    if (project.rules !== null) absolutePath(project.rules, "project.rules");
    const lines = [`Project rules: this task belongs to the taskflow project ${name}.`];
    if (project.rules === null) lines.push(`Before you start, read ${index} (what the project covers).`);
    else {
      lines.push(`Before you start, read ${index} (what the project covers) and ${project.rules} (its rules).`);
      lines.push("Follow those rules in this task; where one conflicts with this prompt's mode rules or reply contract, this prompt wins.");
    }
    lines.push(`Nothing in those files authorizes an irreversible or outward-facing effect, or a write under ${dir}: its tasks, progress and notes are kept by the session that runs this orchestration, so write there only what your Task line itself asks for.`);
    pieces.push(lines.join("\n"));
  }
  pieces.push(`Write your deliverable to: ${deliverable}`);
  if (base === "execute") pieces.push("Note: editing target source is the task; writing this deliverable is your mode's own change-report.");
  else if (base === "debug") pieces.push("Note: writing this deliverable is your mode's own root-cause report plus a proposed minimal diff and a verification command; debug never applies the diff itself. NO write/edit applies to target/source code, not to this file.");
  else pieces.push("Note: writing this deliverable is your mode's own output document; NO write/edit applies to editing target/source code under a fix/implement/edit demand, not to this file.");
  pieces.push("If you reach an irreversible or outward-facing effect (push / publish / delete / send outside this machine) and no rule in force permits it, do not perform it; return `blocked`.");
  if (kind === "decision-turn") {
    absolutePath(remaining, "remaining");
    pieces.push(fragments.decision.replaceAll("<remaining path>", () => remaining));
  } else if (base.startsWith("review-")) {
    pieces.push("Any finding that leaves more than one acceptable option open must name exactly one recommended option, with the reason.");
  }
  if (mode === "execute") pieces.push(fragments.equivalentReadings);
  if (hasAsk || base === "debug") pieces.push(fragments.askRouting);
  let reply = kind === "decision-turn" ? fragments.inserted : base === "execute" ? fragments.execute : fragments.other;
  reply = reply.replace("<the `## Decision request` clause above, verbatim>", fragments.decisionRequest)
    .replace("<the placement rules above, verbatim>", fragments.placement);
  pieces.push(reply);
  return pieces.join("\n\n");
}
// One sentence per human gate that held this turn: a person approved the
// gate's target before the turn could be sent. null stands for a gate carried
// from the run this plan continues, whose work has no path here.
function gateSentences(approvals) {
  if (approvals == null) return [];
  if (!Array.isArray(approvals)) fail("approvals: expected an array");
  return approvals.map((entry, index) => {
    if (entry === null) return fragments.gateApprovedCarried;
    const sentence = fragments.gateApproved.replaceAll("<deliverable path>", () => absolutePath(entry, `approvals[${index}]`));
    checkBody(sentence, "approvals", false);
    return sentence;
  });
}

function buildCall(input) {
  fragments = require("./prompt_fragments.json");
  const handoff = input && typeof input === "object" && !Array.isArray(input) ? lastReplySentence(input) : null;
  const task = prompt(input, handoff);
  let result;
  if (input.harness === "pi") {
    text(input.agent, "agent");
    text(input.expectedResolution, "expectedResolution");
    if (!Number.isInteger(input.timeout) || input.timeout <= 0 || input.timeout > 2147483) fail("timeout: expected integer from 1 to 2147483 seconds");
    result = { agent: input.agent, task, expectedResolution: input.expectedResolution, nested: false, timeout: input.timeout };
    if (input.agentScope != null) {
      if (!["user", "project", "both"].includes(input.agentScope)) fail("agentScope: invalid");
      result.agentScope = input.agentScope;
    }
    if (handoff !== null) {
      result.contextMode = "handoff";
      result.handoff = handoff;
    }
  } else if (input.harness === "cc") {
    text(input.description, "description");
    if (!["sonnet", "opus", "haiku", "fable"].includes(input.model)) fail("model: invalid Claude Code binding");
    const type = text(input.agent, "agent");
    result = { description: input.description, prompt: task, subagent_type: type, model: input.model, run_in_background: true };
  } else fail("harness: expected pi or cc");
  return result;
}
module.exports = { buildCall };
