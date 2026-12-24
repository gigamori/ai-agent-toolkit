"use strict";

// The one place that builds what a person is asked: a decision a child raised,
// a stop a child reported, a host end with no report, a decider's needs-human,
// and a gate. `next`, `report` and the decision file all read from here.

const path = require("path");

const { askKindOfView, askReadOf, carriedGate, decide, decisionRequestOf, deliverableProblem, gateReadOf, loadRun, outputsOf, replyTextOf, workStateOf } = require("./exec_state");
const { deliverablePath } = require("./turn_call");
const { withoutMetadata } = require("./task_sources");

const slashed = (p) => p.split(path.sep).join("/");

const DECISION_ANSWER = "Answer with the number of an option, or give your own proposal.";
const STOP_ANSWERS = [
  "The run can take one of these answers:",
  "1. Go on: do what the child asks, or take the work as it stands. When its Work state is complete the work is judged next; otherwise the turn runs again with your answer.",
  "2. Change the plan: say what to change. The remaining steps are planned again in a new run.",
  "3. Stop the run.",
].join("\n");
const GATE_TARGET_NOTE = "This work is also the target of a human gate. If your answer approves the work as well, the gate is answered with the same words.";
const UNTIL_ANSWERS = [
  "1. Go on: the steps after the range start. A human gate among them still asks.",
  "2. Reject: the plan is made again; say what to change.",
].join("\n");
const GATE_ANSWERS = [
  "1. Approve: the work above stands and the held turns start.",
  "2. Reject: the plan is made again; say what to change.",
].join("\n");

const readerApi = () => require("./reader");

function readerPart(st, wanted) {
  return wanted === null ? null : readerApi().readerSummary(st.run, wanted.id);
}

// The read a person's question still waits for: what a reader child would be
// asked, when the deliverable reads and no answer or skip is on record.
function readRequestOf(st, decided) {
  let wanted = null;
  if (decided.action === "decision-question") wanted = askReadOf(st, decided.view, decided.ask);
  else if (decided.action === "gate-question") wanted = gateReadOf(st, decided, decided.gate);
  if (wanted === null || readerApi().readerResult(st.run, wanted.id) !== null) return null;
  return readerApi().readerRequest(st.run, wanted.id, wanted.file, wanted.kind, wanted.status);
}

function stepOf(st, turn) {
  if (turn === undefined) return "(unknown step)";
  const origin = turn.origin ?? turn.key;
  const row = st.plan.items.find((item) => item.turns.includes(origin));
  return row === undefined ? "(no step text)" : withoutMetadata(row.text).split("\n", 1)[0].trim();
}

function labelled(text, label) {
  const lines = String(text).split(/\r?\n/);
  const opener = new RegExp(`^[\\s>*_-]*${label}\\s*:\\s*`, "i");
  const start = lines.findIndex((line) => opener.test(line));
  if (start < 0) return null;
  const found = [lines[start].replace(opener, "")];
  for (const line of lines.slice(start + 1)) {
    if (/^[\s>*_-]*(Reason|Human request|Work state)\s*:/i.test(line)) break;
    found.push(line);
  }
  return found.join("\n").trim();
}

const gistOf = (view) => (view.reported === null || view.reported.gist === "" ? "(the reply has no gist)" : view.reported.gist);
const hasWork = (st, view) => deliverableProblem(st.run, view.turn, view.n) === null;
const deliverableLine = (st, view) => {
  const file = slashed(deliverablePath(st.run, view.turn, view.n));
  return hasWork(st, view) ? `Deliverable: ${file}` : `Deliverable: none (${file} does not exist or is empty)`;
};

function stopBody(view, kind) {
  if (kind === "host-end") {
    const end = view.hostEnd;
    const lines = ["The host ended the child with no status line in its reply. The host's own lines:", ...end.lines];
    if (end.child) lines.push("The child's last text:", replyTextOf(view.attempt));
    return lines.join("\n");
  }
  const said = view.reported;
  const read = said !== null && said.status !== view.effective ? ` (read by the code as \`${view.effective}\`)` : "";
  const lines = [`The child reported \`${said === null ? "nothing" : said.status}\`${read}:`, gistOf(view)];
  if (view.incomplete !== null) lines.push(`The code read the report as incomplete: ${view.incomplete.detail}`);
  return lines.join("\n");
}

function deciderPart(via) {
  const gist = via.reported === null ? "" : via.reported.gist;
  const reason = labelled(gist, "Reason");
  const human = labelled(gist, "Human request");
  const lines = [`The decider (turn ${via.turn.key}) could not adjudicate this and asks a person:`];
  if (reason !== null) lines.push(`Reason: ${reason}`);
  if (human !== null) lines.push(`Human request: ${human}`);
  if (reason === null && human === null) lines.push(gist === "" ? "(its reply has no gist)" : gist);
  return lines.join("\n");
}

// What a person is asked about one attempt. kind is the attempt's ask kind
// (`decision`, `reported` or `host-end`); a view the code stops on for another
// reason is shown as `reported` with answerable false.
function questionOf(st, view, options = {}) {
  const via = options.via ?? null;
  const answerable = options.answerable !== false;
  const kind = options.kind ?? askKindOfView(view) ?? "reported";
  const head = `Step: ${stepOf(st, view.turn)} (turn ${view.turn.key}, attempt ${view.id})`;
  const file = slashed(deliverablePath(st.run, view.turn, view.n));
  let request;
  let workState;
  let body;
  if (kind === "decision") {
    const asked = decisionRequestOf(st.run, view);
    request = asked.request;
    workState = asked.workState;
    body = request !== null ? request : [
      `The child asked for a decision, but its \`## Decision request\` section could not be read (${hasWork(st, view) ? "the deliverable has no such section" : "the deliverable file is missing"}). Its reply:`,
      gistOf(view),
    ].join("\n");
  } else {
    request = stopBody(view, kind);
    workState = answerable ? workStateOf(st.run, view.attempt, view.turn, view.reported, kind) : null;
    body = request;
  }
  const parts = [head, body];
  const filed = kind === "decision" ? null : decisionRequestOf(st.run, view).request;
  if (filed !== null) parts.push(`The deliverable's Decision request, verbatim:\n${filed}`);
  if (kind !== "decision" || request === null) parts.push(deliverableLine(st, view));
  else parts.push(`Deliverable: ${file}`);
  const read = readerPart(st, askReadOf(st, view, kind));
  if (read !== null) parts.push(read);
  if (kind !== "decision" && workState !== null) parts.push(`Work state (read by the code): ${workState}`);
  const decider = via === null ? null : deciderPart(via);
  if (decider !== null) parts.push(decider);
  if (answerable) parts.push(kind === "decision" ? DECISION_ANSWER : STOP_ANSWERS);
  if (answerable && opensGate(st, view)) parts.push(GATE_TARGET_NOTE);
  return { kind, step: stepOf(st, view.turn), request, decider, workState, deliverable: file, ask: parts.join("\n\n") };
}

function priorWork(st, carried) {
  if (carried === null || carried.target === null || carried.target === undefined) return null;
  try {
    const prior = loadRun(st.plan.continues.run);
    const frontier = decide(prior).frontiers.get(carried.target);
    return { st: prior, view: frontier !== undefined && frontier.view !== undefined ? frontier.view : null, turn: prior.turns.get(carried.target) };
  } catch {
    return null;
  }
}

function opensGate(st, view) {
  const released = new Set(st.startData !== null && Array.isArray(st.startData.released) ? st.startData.released : []);
  return st.plan.gates.some((gate) => gate.target !== null && gate.target === view.turn.origin && !st.answers.has(gate.target) && !released.has(gate.target));
}

// What a person is asked when the run finished the range it was approved for:
// each accepted step in the range, the steps that wait, and the two answers.
function untilQuestionOf(st, decided, gate) {
  const parts = [`Approval needed to go on: this run was approved only through step ${gate.until}, and that range is finished.`];
  const done = [];
  for (const turn of st.plan.turns) {
    const frontier = decided.frontiers.get(turn.key);
    if (decided.skipped.has(turn.key) || frontier === undefined || frontier.view === undefined || !decided.completeKeys.has(turn.key)) continue;
    if (Number(st.plan.items.find((row) => row.turns.includes(turn.key)).item) > gate.until) continue;
    done.push(`- step: ${stepOf(st, turn)} (turn ${turn.key})\n${gistOf(frontier.view)}`);
  }
  parts.push(done.length === 0 ? "No step of the range ran." : `The steps of the range that ran, and what each reported:\n${done.join("\n")}`);
  const held = gate.holds.map((key) => `- turn ${key}: ${stepOf(st, st.turns.get(key))}`);
  parts.push(`Going on lets these turns start:\n${held.join("\n")}`);
  parts.push(UNTIL_ANSWERS);
  return parts.join("\n\n");
}

// What a person is asked at a gate: the work awaiting approval, its reply,
// the Decision request it carries if any, the turns held, and the two answers.
function gateQuestionOf(st, decided, gate) {
  if (gate.until !== undefined) return untilQuestionOf(st, decided, gate);
  const carried = carriedGate(st, gate);
  let work;
  if (gate.target !== null) {
    const frontier = decided.frontiers.get(gate.target);
    work = { st, turn: st.turns.get(gate.target), view: frontier !== undefined && frontier.view !== undefined ? frontier.view : null };
  } else work = priorWork(st, carried);
  const parts = [];
  if (work === null || work.turn === undefined) parts.push("Approval needed: the work this gate carries over from the run this plan continues.");
  else parts.push(`Approval needed: the work of step: ${stepOf(work.st, work.turn)} (turn ${work.turn.key})`);
  if (work !== null && work.view !== null) {
    parts.push(`It reported:\n${gistOf(work.view)}`);
    const asked = decisionRequestOf(work.st.run, work.view);
    if (asked.request !== null) parts.push(asked.request);
  } else parts.push("Its reply is not available here.");
  const files = gate.target !== null ? outputsOf(st, decided, gate.target) : carried === null ? [] : carried.outputs;
  parts.push(files.length === 0 ? "Deliverable: none recorded" : `Deliverable: ${files[0]}`);
  const read = readerPart(st, gateReadOf(st, decided, gate));
  if (read !== null) parts.push(read);
  const held = gate.holds.map((key) => `- turn ${key}: ${stepOf(st, st.turns.get(key))}`);
  parts.push(`Approving lets these turns start:\n${held.join("\n")}`);
  parts.push(GATE_ANSWERS);
  return parts.join("\n\n");
}

// Every ask a person has not answered: the questions the run waits at, the
// reports a stopped run ended on, the gates that wait. Each is one block.
function waitingOf(st, decided) {
  const found = [];
  const seen = new Set();
  for (const frontier of decided.frontiers.values()) {
    if (frontier.state !== "question" || seen.has(frontier.view.id)) continue;
    seen.add(frontier.view.id);
    found.push(questionOf(st, frontier.view, { kind: frontier.ask, via: frontier.via }).ask);
  }
  if (decided.action === "stop") {
    for (const cause of decided.causes) {
      if (cause.why !== "reported" || cause.attempt === null || seen.has(cause.attempt)) continue;
      const view = decided.views.find((entry) => entry.id === cause.attempt);
      if (view === undefined || view.reported === null) continue;
      seen.add(cause.attempt);
      found.push(questionOf(st, view, { kind: "reported", answerable: false }).ask);
    }
  }
  for (const entry of decided.gates) if (entry.state === "question") found.push(gateQuestionOf(st, decided, entry.gate));
  if (decided.action === "gate-question" && decided.gate.until !== undefined) found.push(gateQuestionOf(st, decided, decided.gate));
  return found;
}

module.exports = { questionOf, gateQuestionOf, readRequestOf, waitingOf };
