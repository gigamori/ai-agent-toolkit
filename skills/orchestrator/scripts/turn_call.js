"use strict";

const fs = require("fs");
const path = require("path");

const { buildTurn } = require("./assemble_turn");
const { callFields, insertedFields } = require("./binding");
const { Refusal } = require("./gate_util");
const { readRecords, replay } = require("./run_state");
const { withoutMetadata } = require("./task_sources");

const slashed = (p) => p.split(path.sep).join("/");
const autoless = (mode) => mode.replace(/^auto-/, "");

function deliverablePath(run, turn, n = 1) {
  return `${slashed(path.resolve(run))}/${turn.key}-${autoless(turn.mode ?? "parent")}${n > 1 ? `-attempt${n}` : ""}.md`;
}

function taskPath(run, turn, n = 1) {
  return `${slashed(path.resolve(run))}/${turn.key}-task${n > 1 ? `-attempt${n}` : ""}.md`;
}

function transportOf(absolute, turn, attempt, deadline, write) {
  if (deadline === undefined && write !== true) return { fields: {}, commit() {} };
  const file = taskPath(absolute, turn, attempt);
  return {
    fields: { taskFile: file, deadline },
    commit(text) {
      if (write !== true) return;
      try {
        fs.writeFileSync(file, text, { flag: "wx" });
      } catch (error) {
        if (error.code !== "EEXIST") throw error;
        if (fs.readFileSync(file, "utf8") !== text) throw new Refusal(`the task file ${file} already holds a different task and is never overwritten`);
      }
    },
  };
}

function readPlan(entries, planId) {
  return entries.map((entry) => entry.record).find((row) => row.record === "plan" && row.id === planId);
}

function startedPlan(run, plan) {
  const absolute = path.resolve(run);
  const ledgerFile = path.join(absolute, "ledger.jsonl");
  const entries = readRecords(ledgerFile);
  const found = readPlan(entries, plan);
  const replayed = replay(entries);
  return { absolute, found, start: replayed.holders.get(`start\u0000${plan}`), sources: slashed(path.join(absolute, `${found.id}-task-sources.json`)) };
}

const AUTO_TOKEN = /^--auto(=|$)/;
const REPLANS_TOKEN = /^--(auto|replans)(=|$)/;

function readRequest(absolute) {
  try {
    return fs.readFileSync(path.join(absolute, "request.md"), "utf8");
  } catch {
    return "";
  }
}

// The user's own words as one line of inline code: line breaks become one
// space, and the fence is one backtick longer than the longest run inside.
function codeQuoted(value) {
  const line = String(value).replace(/[ \t]*[\r\n\u2028\u2029]+\s*/g, " ").trim();
  const fence = "`".repeat(1 + Math.max(0, ...[...line.matchAll(/`+/g)].map((run) => run[0].length)));
  const pad = /^`|`$/.test(line) ? " " : "";
  return `${fence}${pad}${line}${pad}${fence}`;
}

// The words that say why this run started without waiting for the plan to be
// approved: the user's own launch flag, one carried over, the re-plan
// allowance, or the user's request to continue, quoted.
function startBasisOf(found, start, absolute) {
  const plan = found.plan;
  const kind = start.data.approval;
  if (kind === "user-plan") return null;
  if (kind === "continue-request") {
    return `the user's request to continue the earlier run: ${codeQuoted(start.data.evidence)}`;
  }
  const request = readRequest(absolute);
  if ((plan.continues ?? null) !== null) {
    const token = plan.flags.find((entry) => REPLANS_TOKEN.test(entry));
    return token === undefined ? "an automatic re-plan within the default allowance for a task's Next Steps" : `an automatic re-plan within the allowance \`${token}\` sets`;
  }
  const token = plan.flags.find((entry) => AUTO_TOKEN.test(entry));
  if (token === undefined) return "an automatic start the plan's flags allow";
  return request.includes(token) ? `the user launched this run with \`${token}\`` : `this run carries \`${token}\` over from the run it follows`;
}

function projectOf(found, turn) {
  return turn.project === null ? null : { name: turn.project, ...found.plan.projects[turn.project] };
}

function followupsFor(plan, row) {
  return plan.items.filter((item) => item.when === row.item).map((item) => ({ step: item.item, text: withoutMetadata(item.text).split("\n", 1)[0].trim() }));
}

// The turn whose work a human gate holds for approval writes, for that
// person, what they should decide first.
const gateTarget = (plan, key) => (plan.gates ?? []).some((gate) => gate.target === key);

function deriveCall({ run, plan, turn: turnKey, description, inputs: given, attempt = 1, approvals = [], state, deadline, write }) {
  const { absolute, found, start, sources } = state ?? startedPlan(run, plan);
  const turn = found.plan.turns.find((candidate) => candidate.key === turnKey);
  const row = found.plan.items.find((item) => item.turns.includes(turnKey));
  const byKey = new Map(found.plan.turns.map((candidate) => [candidate.key, candidate]));
  const followups = followupsFor(found.plan, row);
  const inputs = given !== undefined ? given : turn.inputs.map((key) => {
    if (byKey.get(key).mode === null) throw new Refusal(`turn ${turnKey} takes input ${key}, a parent step with no deliverable path`);
    return deliverablePath(absolute, byKey.get(key));
  });
  const transport = transportOf(absolute, turn, attempt, deadline, write);
  const built = buildTurn({
    ...callFields(found.plan, turn, description),
    ...transport.fields,
    kind: "planned",
    mode: turn.mode,
    role: turn.role,
    task: withoutMetadata(row.text),
    part: turn.part,
    inputs,
    ...(followups.length === 0 ? {} : { followups }),
    project: projectOf(found, turn),
    deliverable: deliverablePath(absolute, turn, attempt),
    ...(gateTarget(found.plan, turnKey) ? { approver: true } : {}),
    sources,
    taskSource: "user",
    approval: start.data.approval,
    startBasis: startBasisOf(found, start, absolute),
    ...(approvals.length === 0 ? {} : { approvals }),
  });
  transport.commit(built.task);
  return built.call;
}

function deriveInsertedCall({ run, plan, insert, description, lastReply = null, attempt = 1, approvals = [], state, deadline, write }) {
  const { absolute, found, start, sources } = state ?? startedPlan(run, plan);
  const origin = found.plan.turns.find((candidate) => candidate.key === insert.origin);
  if (origin === undefined) throw new Refusal(`plan ${plan} has no turn ${insert.origin}`);
  const diagnosis = insert.kind === "recovery-debug" || insert.kind === "decision-turn" || (insert.kind === "decision-rerun" && insert.role === "debug");
  const row = found.plan.items.find((item) => item.turns.includes(origin.key));
  const followups = diagnosis ? [] : followupsFor(found.plan, row);
  const transport = transportOf(absolute, insert, attempt, deadline, write);
  const built = buildTurn({
    ...insertedFields(found.plan, origin, diagnosis, description),
    ...transport.fields,
    kind: insert.kind,
    mode: insert.mode,
    role: diagnosis ? null : origin.role,
    task: withoutMetadata(row.text),
    part: origin.part,
    inputs: insert.inputs,
    ...(followups.length === 0 ? {} : { followups }),
    project: projectOf(found, origin),
    deliverable: deliverablePath(absolute, insert, attempt),
    ...(!diagnosis && gateTarget(found.plan, origin.key) ? { approver: true } : {}),
    ...(insert.kind === "decision-turn" ? { remaining: insert.remaining } : {}),
    ...(insert.kind === "decision-turn" && insert.from_reply !== undefined ? { fromReply: insert.from_reply, workState: insert.work_state } : {}),
    ...(lastReply === null ? {} : { lastReply }),
    ...(insert.recovery === undefined ? {} : { recovery: insert.recovery }),
    sources,
    taskSource: "user",
    approval: start.data.approval,
    startBasis: startBasisOf(found, start, absolute),
    ...(approvals.length === 0 ? {} : { approvals }),
  });
  transport.commit(built.task);
  return built.call;
}

module.exports = { Refusal, deriveCall, deriveInsertedCall, deliverablePath, taskPath };
