"use strict";

const { gateId, usageOf } = require("./exec_state");

const INSERTED_KINDS = ["recovery-debug", "recovery-reexecute", "decision-turn", "decision-rerun"];

const finite = Number.isFinite;
const seconds = (ms) => (ms / 1000).toFixed(1);
const plural = (count, one, many) => `${count} ${count === 1 ? one : many}`;
const launches = (count) => plural(count, "launch", "launches");
const sum = (list) => list.reduce((total, value) => total + value, 0);
const gap = (from, to) => (finite(from) && finite(to) && to >= from ? to - from : null);

function launchesOf(launched) {
  const found = { planned: 0, retries: 0, inserted: {} };
  const seen = new Set();
  for (const view of launched) {
    if (seen.has(view.turn.key)) {
      found.retries += 1;
      continue;
    }
    seen.add(view.turn.key);
    if (view.turn.kind === "planned") found.planned += 1;
    else found.inserted[view.turn.kind] = (found.inserted[view.turn.kind] ?? 0) + 1;
  }
  return found;
}

function humanOf(st, views) {
  const decisions = views.filter((view) => view.decision !== null && view.decision.by === "human");
  const waits = decisions.map((view) => gap(view.attempt.response?.at, view.decision.at));
  for (const [id, row] of st.answers) {
    const gate = st.plan.gates.find((entry) => gateId(entry) === id);
    const accepted = gate === undefined || gate.target === null
      ? undefined
      : views.find((view) => view.turn.origin === gate.target && view.judgement !== null && view.judgement.accept === true);
    waits.push(gap(accepted?.judgement.at, row.at));
  }
  const measured = waits.filter((wait) => wait !== null);
  return { gates: st.answers.size, decisions: decisions.length, measured: measured.length, waited: sum(measured) };
}

function timeOf(st, launched) {
  const stamps = [];
  for (const { record: row } of st.entries) {
    const at = row.record === "claim" ? row.data?.at : row.at;
    if (finite(at)) stamps.push(at);
  }
  const ran = launched.map((view) => gap(view.attempt.sent?.at, view.attempt.response?.at)).filter((value) => value !== null);
  return { span: stamps.length < 2 ? null : Math.max(...stamps) - Math.min(...stamps), children: ran.length === 0 ? null : sum(ran) };
}

function tokensOf(st, launched) {
  const usages = launched.map((view) => usageOf(st, view)).filter((usage) => usage !== null);
  const fees = usages.filter((usage) => usage.cost_usd !== null);
  return {
    measured: usages.length,
    input: sum(usages.map((usage) => usage.input)), output: sum(usages.map((usage) => usage.output)),
    cache_read: sum(usages.map((usage) => usage.cache_read)), cache_write: sum(usages.map((usage) => usage.cache_write)),
    partial: sum(usages.map((usage) => usage.partial)),
    fees: fees.length, fee_usd: sum(fees.map((usage) => usage.cost_usd)),
  };
}

function costOf(st, decided) {
  const all = decided.views;
  const views = all.filter((view) => view.turn.mode !== null);
  const launched = views.filter((view) => view.phase === "sent" || view.phase === "responded");
  const judged = views.filter((view) => view.judgement !== null);
  const refused = judged.filter((view) => view.judgement.accept === false);
  return {
    launched: launched.length,
    ...launchesOf(launched),
    cancelled: views.filter((view) => view.phase === "cancelled").length,
    refusedAtLaunch: views.filter((view) => view.phase === "refused").length,
    skipped: decided.skipped.size,
    reserved: views.filter((view) => view.phase === "reserved").length,
    unknown: views.filter((view) => view.phase === "abandoned").length,
    human: humanOf(st, all),
    parentSteps: all.filter((view) => view.turn.mode === null && view.phase === "responded" && view.effective === "ok").length,
    accepted: judged.length - refused.length,
    refused: refused.length,
    refusedByParent: refused.filter((view) => view.judgement.by === "parent").length,
    refusedByCode: refused.filter((view) => view.judgement.by === "code").length,
    recoveries: new Set(launched.filter((view) => view.turn.kind === "recovery-debug").map((view) => view.turn.key)).size,
    time: timeOf(st, launched),
    tokens: tokensOf(st, launched),
  };
}

function costLines(cost) {
  const kinds = [...INSERTED_KINDS, ...Object.keys(cost.inserted).filter((kind) => !INSERTED_KINDS.includes(kind))].filter((kind) => (cost.inserted[kind] ?? 0) > 0);
  const inserted = sum(kinds.map((kind) => cost.inserted[kind]));
  const lines = [
    `- Launches: ${cost.launched} (planned ${cost.planned}, retries ${cost.retries}, inserted ${inserted}${inserted === 0 ? "" : `: ${kinds.map((kind) => `${kind} ${cost.inserted[kind]}`).join(", ")}`})`,
    `- Not launches: ${cost.cancelled} cancelled, ${cost.reserved} reserved and not sent, ${cost.unknown} with unknown start${cost.refusedAtLaunch === 0 ? "" : `, ${cost.refusedAtLaunch} refused at launch`}${cost.skipped === 0 ? "" : `, ${cost.skipped} skipped as conditional`}`,
  ];
  const answers = cost.human.gates + cost.human.decisions;
  if (answers === 0) lines.push("- Human: 0 answers");
  else {
    const waited = cost.human.measured === 0 ? "waited not measured" : `waited ${seconds(cost.human.waited)} s on ${cost.human.measured} of ${answers}`;
    lines.push(`- Human: ${plural(answers, "answer", "answers")} (gate ${cost.human.gates}, decision ${cost.human.decisions}), ${waited}`);
  }
  lines.push(`- Parent: ${cost.accepted} accepted, ${cost.refused} not accepted (by the parent ${cost.refusedByParent}, by the code ${cost.refusedByCode}), ${plural(cost.recoveries, "recovery", "recoveries")}${cost.parentSteps === 0 ? "" : `, ${plural(cost.parentSteps, "parent step", "parent steps")} done`}`);
  if (cost.time.span === null) lines.push("- Time: not measured");
  else {
    const children = cost.time.children === null ? "children not measured" : `children ${seconds(cost.time.children)} s summed from send to response`;
    lines.push(`- Time: ${seconds(cost.time.span)} s from the first to the last record; ${children}`);
  }
  const tokens = cost.tokens;
  if (cost.launched === 0) {
    lines.push("- Tokens: none (nothing was launched); parent not measured", "- Fees: none (nothing was launched)");
    return lines;
  }
  if (tokens.measured === 0) lines.push(`- Tokens: not measured on any of ${launches(cost.launched)} (no matched child record holds usage); parent not measured`);
  else {
    const bound = tokens.partial === 0 ? "" : `; output is a lower bound on ${plural(tokens.partial, "message", "messages")}`;
    lines.push(`- Tokens: children input ${tokens.input} output ${tokens.output} cache-read ${tokens.cache_read} cache-write ${tokens.cache_write} on ${tokens.measured} of ${launches(cost.launched)}${bound}; parent not measured`);
  }
  lines.push(tokens.fees === 0
    ? `- Fees: not observed on any of ${launches(cost.launched)}`
    : `- Fees: $${tokens.fee_usd.toFixed(4)} observed on ${tokens.fees} of ${launches(cost.launched)}`);
  return lines;
}

module.exports = { costOf, costLines };
