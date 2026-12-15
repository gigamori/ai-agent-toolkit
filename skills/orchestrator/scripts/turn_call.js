"use strict";

const fs = require("fs");
const path = require("path");

const { buildCall } = require("./assemble_turn");
const { callFields, insertedFields } = require("./binding");
const { Refusal } = require("./gate_util");
const { canonical, holds, planHash, readRecords, replay } = require("./run_state");
const { withoutMetadata } = require("./task_sources");

const slashed = (p) => p.split(path.sep).join("/");
const autoless = (mode) => mode.replace(/^auto-/, "");

function deliverablePath(run, turn, n = 1) {
  return `${slashed(path.resolve(run))}/${turn.key}-${autoless(turn.mode ?? "parent")}${n > 1 ? `-attempt${n}` : ""}.md`;
}

function itemView(row) {
  return { item: row.item, text: row.text, mode: row.mode, turns: row.turns, origins: row.origins ?? null };
}

function readPlan(entries, planId, ledgerFile) {
  const found = entries.map((entry) => entry.record).find((row) => row.record === "plan" && row.id === planId);
  if (found === undefined) throw new Refusal(`${ledgerFile} holds no plan ${planId}`);
  if (planHash(found.plan) !== found.hash) throw new Refusal(`the stored plan ${planId} no longer matches its own hash: it was altered after init`);
  return found;
}

function checkTable(run, found) {
  const file = path.join(run, `${found.id}-task-sources.json`);
  let table;
  try {
    table = JSON.parse(fs.readFileSync(file, "utf8"));
  } catch {
    throw new Refusal(`cannot read ${file}`);
  }
  const tableItems = Array.isArray(table.items) ? table.items.map(itemView) : null;
  if (canonical(tableItems) !== canonical(found.plan.items.map(itemView))) {
    throw new Refusal(`the source table ${file} no longer matches plan ${found.id}`);
  }
  if (canonical(table.common ?? null) !== canonical(found.plan.common ?? null)) {
    throw new Refusal(`the source table ${file} no longer matches plan ${found.id}`);
  }
  return slashed(file);
}

function startedPlan(run, plan) {
  const absolute = path.resolve(run);
  const ledgerFile = path.join(absolute, "ledger.jsonl");
  const entries = readRecords(ledgerFile);
  const found = readPlan(entries, plan, ledgerFile);
  const replayed = replay(entries);
  if (!holds(replayed, "start", plan)) throw new Refusal(`plan ${plan} has not been started: approve it first`);
  return { absolute, found, start: replayed.holders.get(`start\u0000${plan}`), sources: checkTable(absolute, found) };
}

function projectOf(found, turn) {
  return turn.project === null ? null : { name: turn.project, ...found.plan.projects[turn.project] };
}

function deriveCall({ run, plan, turn: turnKey, description, inputs: given, attempt = 1, approvals = [] }) {
  const { absolute, found, start, sources } = startedPlan(run, plan);
  const turn = found.plan.turns.find((candidate) => candidate.key === turnKey);
  if (turn === undefined) throw new Refusal(`plan ${plan} has no turn ${turnKey}`);
  if (turn.mode === null) throw new Refusal(`turn ${turnKey} is a parent step: the parent does it itself and it is never dispatched`);
  const row = found.plan.items.find((item) => item.turns.includes(turnKey));
  const byKey = new Map(found.plan.turns.map((candidate) => [candidate.key, candidate]));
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
  return buildCall({
    ...insertedFields(found.plan, origin, diagnosis, description),
    kind: insert.kind,
    mode: insert.mode,
    role: diagnosis ? null : origin.role,
    task: withoutMetadata(row.text),
    part: origin.part,
    inputs: insert.inputs,
    project: projectOf(found, origin),
    deliverable: deliverablePath(absolute, insert, attempt),
    ...(insert.kind === "decision-turn" ? { remaining: insert.remaining } : {}),
    ...(lastReply === null ? {} : { lastReply }),
    sources,
    taskSource: "user",
    approval: start.data.approval,
    ...(approvals.length === 0 ? {} : { approvals }),
  });
}

module.exports = { Refusal, deriveCall, deriveInsertedCall, deliverablePath };
