"use strict";

const path = require("path");

const { buildCall } = require("./assemble_turn");
const { callFields, insertedFields } = require("./binding");
const { Refusal } = require("./gate_util");
const { readRecords, replay } = require("./run_state");
const { withoutMetadata } = require("./task_sources");

const slashed = (p) => p.split(path.sep).join("/");
const autoless = (mode) => mode.replace(/^auto-/, "");

function deliverablePath(run, turn, n = 1) {
  return `${slashed(path.resolve(run))}/${turn.key}-${autoless(turn.mode ?? "parent")}${n > 1 ? `-attempt${n}` : ""}.md`;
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

function projectOf(found, turn) {
  return turn.project === null ? null : { name: turn.project, ...found.plan.projects[turn.project] };
}

function followupsFor(plan, row) {
  return plan.items.filter((item) => item.when === row.item).map((item) => ({ step: item.item, text: withoutMetadata(item.text).split("\n", 1)[0].trim() }));
}

function deriveCall({ run, plan, turn: turnKey, description, inputs: given, attempt = 1, approvals = [] }) {
  const { absolute, found, start, sources } = startedPlan(run, plan);
  const turn = found.plan.turns.find((candidate) => candidate.key === turnKey);
  const row = found.plan.items.find((item) => item.turns.includes(turnKey));
  const byKey = new Map(found.plan.turns.map((candidate) => [candidate.key, candidate]));
  const followups = followupsFor(found.plan, row);
  const inputs = given !== undefined ? given : turn.inputs.map((key) => {
    if (byKey.get(key).mode === null) throw new Refusal(`turn ${turnKey} takes input ${key}, a parent step with no deliverable path`);
    return deliverablePath(absolute, byKey.get(key));
  });
  return buildCall({
    ...callFields(found.plan, turn, description),
    kind: "planned",
    mode: turn.mode,
    role: turn.role,
    task: withoutMetadata(row.text),
    part: turn.part,
    inputs,
    ...(followups.length === 0 ? {} : { followups }),
    project: projectOf(found, turn),
    deliverable: deliverablePath(absolute, turn, attempt),
    sources,
    taskSource: "user",
    approval: start.data.approval,
    ...(approvals.length === 0 ? {} : { approvals }),
  });
}

function deriveInsertedCall({ run, plan, insert, description, lastReply = null, attempt = 1, approvals = [] }) {
  const { absolute, found, start, sources } = startedPlan(run, plan);
  const origin = found.plan.turns.find((candidate) => candidate.key === insert.origin);
  if (origin === undefined) throw new Refusal(`plan ${plan} has no turn ${insert.origin}`);
  const diagnosis = insert.kind === "recovery-debug" || insert.kind === "decision-turn" || (insert.kind === "decision-rerun" && insert.role === "debug");
  const row = found.plan.items.find((item) => item.turns.includes(origin.key));
  const followups = diagnosis ? [] : followupsFor(found.plan, row);
  return buildCall({
    ...insertedFields(found.plan, origin, diagnosis, description),
    kind: insert.kind,
    mode: insert.mode,
    role: diagnosis ? null : origin.role,
    task: withoutMetadata(row.text),
    part: origin.part,
    inputs: insert.inputs,
    ...(followups.length === 0 ? {} : { followups }),
    project: projectOf(found, origin),
    deliverable: deliverablePath(absolute, insert, attempt),
    ...(insert.kind === "decision-turn" ? { remaining: insert.remaining } : {}),
    ...(lastReply === null ? {} : { lastReply }),
    ...(insert.recovery === undefined ? {} : { recovery: insert.recovery }),
    sources,
    taskSource: "user",
    approval: start.data.approval,
    ...(approvals.length === 0 ? {} : { approvals }),
  });
}

module.exports = { Refusal, deriveCall, deriveInsertedCall, deliverablePath };
