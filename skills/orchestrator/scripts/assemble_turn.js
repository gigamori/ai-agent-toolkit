"use strict";

const fs = require("fs");
const path = require("path");
const { Refusal, UsageError } = require("./gate_util");

// Loaded by buildCall, not at require time.
let fragments;
const COMMON_MARK = "Common to every step:";

const control = /[\x00-\x1f\x7f\u2028\u2029]/u;
const absolute = (p) => typeof p === "string" && (path.posix.isAbsolute(p) || path.win32.isAbsolute(p));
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
const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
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
  const sentence = fragments.lastReply.replaceAll("<last reply path>", () => input.lastReply);
  checkBody(sentence, "lastReply", false);
  return sentence;
}

// The plan's source table that task_sources.js wrote: the block common to
// every step, the document a model wrote the steps from, and the document
// every turn reads (that one, or the source file itself).
function readSourceTable(file) {
  const table = JSON.parse(fs.readFileSync(file, "utf8"));
  const from = table.source.from;
  const document = from === undefined ? table.source.file : from.file;
  return { common: table.common, from: from === undefined ? null : from.file, document: document.split(path.sep).join("/") };
}

const UNPLANNED_APPROVALS = ["auto-invocation", "continue-request"];

function approvalSentence(input, from) {
  if (UNPLANNED_APPROVALS.includes(input.approval) && from !== null) {
    const basis = text(input.startBasis, "startBasis");
    const sentence = fragments.autoStepsTask.replaceAll("<document path>", () => from).replaceAll("<start basis>", () => basis);
    checkBody(sentence, "sources");
    return sentence;
  }
  return fragments.approvedTask;
}

function fragmentOf(name) {
  if (typeof fragments[name] !== "string") throw new Error(`prompt_fragments.json has no ${name}`);
  return fragments[name];
}

// The sentence that opens a decision turn: the ordinary one, or, when the turn
// reads a stop the child reported or a host end with no report, the one that
// names the file holding the child's last reply and the Work state the code read.
function decisionIntro(input) {
  if (input.fromReply == null) return fragmentOf("decisionIntro");
  if (input.workState !== "complete" && input.workState !== "stopped") fail("workState: expected complete or stopped");
  const reply = absolutePath(input.fromReply, "fromReply");
  return fragmentOf("decisionFromReply").replaceAll("<last reply path>", () => reply).replaceAll("<work state>", () => input.workState);
}

function taskFileOf(input) {
  if (input.taskFile == null) return null;
  const file = absolutePath(input.taskFile, "taskFile");
  const seconds = input.deadline;
  if (typeof seconds !== "number" || !Number.isFinite(seconds) || seconds <= 0) fail("deadline: expected a positive number of seconds");
  return { file, seconds };
}

function statusShape(reply) {
  const lines = reply.split("\n");
  if (!/^status: </.test(lines[1] ?? "")) throw new Error("prompt_fragments.json: a reply contract fragment must hold its status line as its second line");
  return lines.slice(0, 2).join("\n");
}

function prompt(input, handoff) {
  const { mode, kind, role, task, part, inputs, project, deliverable, remaining, followups } = input;
  const base = baseMode(mode);
  const hasAsk = ["plan", "survey", "execute"].includes(base);
  if (hasAsk && !["user-plan", ...UNPLANNED_APPROVALS].includes(input.approval)) fail("approval: expected user-plan, auto-invocation or continue-request");
  if (role != null && control.test(role)) fail("role: expected single line");
  checkBody(task, "task");
  checkBody(part, "part");
  const sourceTable = readSourceTable(input.sources);
  checkBody(sourceTable.common, "common");
  const readMode = (name) => fs.readFileSync(path.join(__dirname, "..", "modes", name + ".md"), "utf8").replace(/\r\n/g, "\n").replace(/\n$/, "");
  const viaFile = taskFileOf(input);
  const lead = [readMode(role ? "_meta_role" : "_meta")];
  if (role) lead.push(`role: ${role}`);
  lead.push(`mode: ${mode}`, readMode(mode), readMode("_common"));
  const pieces = [`Task: ${task}`];
  if (part != null) pieces.push(`Part: ${part}`);
  if (sourceTable.common !== undefined) pieces.push(`${COMMON_MARK}\n${sourceTable.common}`);
  if (hasAsk) pieces.push(approvalSentence(input, sourceTable.from));
  for (const sentence of gateSentences(input.approvals)) pieces.push(sentence);
  const recovery = kind === "recovery-debug" || kind === "recovery-reexecute" ? kind : input.recovery;
  if (recovery === "recovery-debug" || recovery === "recovery-reexecute") {
    if (inputs.length === 0) fail(`inputs: a ${recovery} turn reads the earlier turn's file first`);
    pieces.push(recovery === "recovery-debug" ? fragments.recoveryDebug : fragments.recoveryReexecute);
  }
  const context = inputs.includes(sourceTable.document) ? inputs : [...inputs, sourceTable.document];
  pieces.push(`Context to read: ${context.join(", ")}`);
  if (handoff !== null && input.harness === "cc" && viaFile === null) pieces.push(handoff);
  if (project !== null) {
    const { name, dir, index } = project;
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
  if (input.approver !== undefined && typeof input.approver !== "boolean") fail("approver: expected a boolean");
  if (input.approver === true) pieces.push(fragments.approverSection);
  if (base === "execute") pieces.push("Note: editing target source is the task; writing this deliverable is your mode's own change-report.");
  else if (base === "debug") pieces.push("Note: writing this deliverable is your mode's diagnosis. Report the evidence even if you find no defect. Only for a reachable violation, propose a minimal diff and a verification command; never apply the diff. NO write/edit applies to target/source code, not to this file.");
  else pieces.push("Note: writing this deliverable is your mode's own output document; NO write/edit applies to editing target/source code under a fix/implement/edit demand, not to this file.");
  pieces.push("If you reach an irreversible or outward-facing effect (push / publish / delete / send outside this machine) and no rule in force permits it, do not perform it; return `blocked`.");
  if (kind === "decision-turn") {
    pieces.push(decisionIntro(input), fragmentOf("decision").replaceAll("<remaining path>", () => remaining));
  } else if (base.startsWith("review-")) {
    pieces.push("Any finding that leaves more than one acceptable option open must name exactly one recommended option, with the reason.");
  }
  if (mode === "execute") pieces.push(fragments.equivalentReadings);
  if (hasAsk || base === "debug") pieces.push(fragments.askRouting);
  if (Array.isArray(followups) && followups.length > 0) {
    const listed = followups.map((entry) => `- followup ${entry.step} (step ${entry.step}: ${entry.text})`).join("\n");
    const sentence = fragments.followup.replaceAll("<steps>", () => listed);
    checkBody(sentence, "followups", false);
    pieces.push(sentence);
  }
  let reply = kind === "decision-turn" ? fragments.inserted : base === "execute" ? fragments.execute : fragments.other;
  reply = reply.replace("<the `## Decision request` clause above, verbatim>", fragments.decisionRequest)
    .replace("<the placement rules above, verbatim>", fragments.placement);
  if (viaFile === null) return { text: [...lead, ...pieces, reply].join("\n\n"), file: null };
  const pointer = fragmentOf("taskPointer").replaceAll("<task path>", () => viaFile.file);
  checkBody(pointer, "taskPointer", false);
  const deadline = fragmentOf("turnDeadline").replaceAll("<seconds>", () => String(viaFile.seconds));
  const kept = [...lead, pointer, ...(handoff !== null && input.harness === "cc" ? [handoff] : []), statusShape(reply)];
  return { text: kept.join("\n\n"), file: `${[...pieces, deadline, reply].join("\n\n")}\n` };
}
// One sentence per human gate that held this turn: a person approved the
// gate's target before the turn could be sent. null stands for a gate carried
// from the run this plan continues, whose work has no path here.
function gateSentences(approvals) {
  if (approvals == null) return [];
  if (!Array.isArray(approvals)) fail("approvals: expected an array");
  return approvals.map((entry, index) => {
    if (entry === null) return fragments.gateApprovedCarried;
    if (isObject(entry) && entry.early === true) return fragments.gateReleasedEarly;
    const sentence = fragments.gateApproved.replaceAll("<deliverable path>", () => absolutePath(entry, `approvals[${index}]`));
    checkBody(sentence, "approvals", false);
    return sentence;
  });
}

// { call, task }: the native arguments, and the text of the task file they
// point to (null when the turn carries its task inline).
function buildTurn(input) {
  fragments = require("./prompt_fragments.json");
  const handoff = lastReplySentence(input);
  const { text: task, file } = prompt(input, handoff);
  let result;
  if (input.harness === "pi") {
    text(input.agent, "agent");
    text(input.expectedResolution, "expectedResolution");
    result = { agent: input.agent, task, expectedResolution: input.expectedResolution, nested: false, timeout: input.timeout };
    if (input.agentScope != null) {
      result.agentScope = input.agentScope;
    }
    if (handoff !== null) {
      result.contextMode = "handoff";
      result.handoff = handoff;
    }
  } else if (input.harness === "cc") {
    if (!["sonnet", "opus", "haiku", "fable"].includes(input.model)) fail("model: invalid Claude Code binding");
    const type = text(input.agent, "agent");
    result = { description: input.description, prompt: task, subagent_type: type, model: input.model, run_in_background: true };
  }
  return { call: result, task: file };
}

const buildCall = (input) => buildTurn(input).call;
module.exports = { buildCall, buildTurn, checkBody };
