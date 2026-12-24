"use strict";

const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { canonical, claim, holds, readRecords, replay } = require("./run_state");
const { answersOf, decide, gateId, loadRun } = require("./exec_state");
const { extractTaskflow, itemSha256 } = require("./task_sources");
const { itemLines, readText, sectionBody, stepsOf } = require("./taskflow_pj");
const { originsOfItem, rootOf, taskFileOf } = require("./plan_ops");

const REPLANNED = "the run re-planned: its remaining work is written back when the run that continues it ends or stops";
const NUMBERED = /^\d+(?=[.)] )/;

const slashed = (p) => p.split(path.sep).join("/");
const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const plannedCount = (st) => (isObject(st.plan.source.from) ? st.plan.source.from.items : st.plan.items.length);

function isFile(file) {
  try {
    return fs.statSync(file).isFile();
  } catch {
    return false;
  }
}

function endedRun(runDir, seen = {}) {
  const st = loadRun(runDir);
  seen.st = st;
  const task = taskFileOf(st.plan.source);
  if (task === null) throw new Refusal(`plan ${st.planId} was not made from a taskflow task's Next Steps: there is nothing to write back`);
  seen.task = task;
  const after = "a task's Next Steps are written back after its run ended or stopped";
  if (!st.started) throw new Refusal(`plan ${st.planId} has not been started (state not-started): ${after}`);
  if (st.replanned !== null) throw new Refusal(REPLANNED);
  const decided = decide(st);
  if (decided.action === "replan") throw new Refusal(REPLANNED);
  if (decided.action !== "done" && decided.action !== "stop") throw new Refusal(`the run is still going (state waiting, next ${decided.action}): ${after}`);
  const unplanned = answersOf(st).filter((entry) => entry.changes_plan);
  if (unplanned.length > 0) {
    const named = unplanned.map((entry) => `${entry.token} (evidence: ${entry.kind === "decision" ? entry.evidence : slashed(st.ledgerFile)})`).join(", ");
    throw new Refusal(`the run holds an answer that changes its remaining steps, and no re-plan took it up: ${named}; a person must carry it into the task's Next Steps, so nothing is written back`);
  }
  if (!isFile(task)) throw new Refusal(`the task file is no longer at ${slashed(task)}: it moved, to another status folder perhaps, so nothing is written back`);
  return { st, decided, task };
}

const chainDirs = (st) => ((st.plan.continues ?? null) === null ? [] : st.plan.continues.chain);

const openGates = (gates) => gates.filter((entry) => entry.state !== "released").map((entry) => ({ id: gateId(entry.gate), target: entry.gate.target }));

// This run and every run it continues, the earliest first. A re-planned run
// counts what its re-plan recorded as done and as unresolved; a run that
// stopped, what it holds now. `open` lists the gates not released at the end
// of the run.
function chainOf(st, decided) {
  const earlier = chainDirs(st).map((dir) => {
    const run = loadRun(dir);
    const ended = decide(run);
    if (run.replanned === null) return { st: run, complete: ended.completeKeys, views: ended.views, open: openGates(ended.gates) };
    const { remaining } = run.replanned.data;
    return { st: run, complete: new Set(remaining.done.map((entry) => entry.turn)), views: ended.views, open: remaining.gates.map((gate) => ({ id: gate.id, target: gate.target })) };
  });
  return [...earlier, { st, complete: decided.completeKeys, views: decided.views, open: openGates(decided.gates) }];
}

// The task items whose work stands behind a gate nobody released: a gate of a
// run is resolved when it was released or when a gate of the next run that
// carries it is, and a gate nothing carries is not.
function heldItems(runs) {
  const held = new Set();
  let unresolved = new Set(runs[runs.length - 1].open.map((gate) => gate.id));
  for (let index = runs.length - 1; index >= 0; index -= 1) {
    const { st: run, open } = runs[index];
    const standing = open.filter((gate) => unresolved.has(gate.id));
    for (const gate of standing) {
      const step = gate.target === null ? undefined : run.plan.items.find((row) => row.turns.includes(gate.target));
      for (const item of step === undefined ? [] : originsOfItem(run.plan, step) ?? []) held.add(item);
    }
    if (index === 0) break;
    const carriers = runs[index].st.plan.gates;
    unresolved = new Set(runs[index - 1].open.filter((gate) => {
      const carrier = carriers.find((entry) => entry.carries === gate.id);
      return carrier === undefined || unresolved.has(gateId(carrier));
    }).map((gate) => gate.id));
  }
  return held;
}

function checkPlannedFrom(runs, task, current) {
  for (const { st: run } of runs) {
    if (rootOf(run.plan).sha256 !== current.sha256) {
      throw new Refusal(`the Next Steps of ${slashed(task)} changed since ${slashed(run.run)} was planned from them, so their item numbers cannot be compared: nothing is written back`);
    }
  }
}

// A task item is done when, in the latest run of the chain that has steps
// from it, every such step has turns and all of them are complete; an item no
// run has a step from is kept, and so is an item behind a gate nobody released.
function settledItems(runs, count) {
  const held = heldItems(runs);
  const latest = new Map();
  const tried = new Set();
  runs.forEach(({ st: run, views }, index) => {
    for (const step of run.plan.items) {
      const origins = originsOfItem(run.plan, step);
      if (origins === null) throw new Refusal(`step ${step.item} of ${slashed(run.run)} names no item of the task's Next Steps, so what it did cannot be attributed: nothing is written back`);
      const attempted = views.some((view) => step.turns.includes(view.turn.origin) && view.phase !== "cancelled" && view.phase !== "refused");
      for (const item of origins) {
        latest.set(item, index);
        if (attempted) tried.add(item);
      }
    }
  });
  const done = (item) => {
    if (!latest.has(item) || held.has(item)) return false;
    const { st: run, complete } = runs[latest.get(item)];
    return run.plan.items.filter((step) => originsOfItem(run.plan, step).includes(item)).every((step) => step.turns.length > 0 && step.turns.every((key) => complete.has(key)));
  };
  const numbers = Array.from({ length: count }, (_, index) => index + 1);
  const kept = numbers.filter((item) => !done(item));
  return { kept, removed: numbers.filter(done), attempted: kept.some((item) => tried.has(item)) };
}

// The hashes of the task's items that the chain's plans were made from, in
// order, or null when no plan of the chain records them.
function plannedItemHashes(runs) {
  for (const { st: run } of runs) {
    const { source } = run.plan;
    if (source.kind === "taskflow-next-steps") return run.plan.items.map((step) => itemSha256(step.text));
    if (isObject(source.from) && Array.isArray(source.from.item_sha256)) return source.from.item_sha256;
  }
  return null;
}

function renderBody(body, kept) {
  const { preamble, items } = itemLines(body);
  const parts = items.map((lines) => {
    let end = lines.length;
    while (end > 1 && lines[end - 1].trim() === "") end -= 1;
    return { content: lines.slice(0, end), gap: lines.slice(end) };
  });
  const tail = parts.length === 0 ? [] : parts[parts.length - 1].gap;
  const shown = parts.filter((_, index) => kept.includes(index + 1));
  if (shown.length === 0) return preamble.map((line) => `${line}\n`).join("");
  const out = [...preamble];
  let number = 0;
  shown.forEach(({ content: [first, ...rest], gap }, index) => {
    const line = NUMBERED.test(first) ? first.replace(NUMBERED, () => String(++number)) : first;
    out.push(line, ...rest, ...(index === shown.length - 1 ? tail : gap));
  });
  return out.join("\n");
}

function actualHashes(task) {
  const found = stepsOf(readText(task));
  if (found.reason === "empty-next-steps") return [];
  return found.reason === undefined ? found.items.map(itemSha256) : null;
}

const holdsExpected = (planned, kept, task) => {
  const actual = actualHashes(task);
  return actual !== null && canonical(actual) === canonical(kept.map((item) => planned[item - 1]));
};

function runOf(args) {
  const { flags, positional } = parseArguments(args, ["run"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const { st, decided, task } = endedRun(requireFlag(flags, "run"));
  return { st, task, runs: chainOf(st, decided) };
}

function plannedProblem(runs, task) {
  try {
    checkPlannedFrom(runs, task, extractTaskflow(task));
    return null;
  } catch (error) {
    return error instanceof Refusal ? error.message : `cannot compare the Next Steps: ${error && error.message}`;
  }
}

// Whether the run's task has anything left to write back, and what: "applies"
// (next-steps, then the body, then settle where it says settles=yes), "settle"
// (the body is already replaced: settle alone) or "none". It reads and never
// writes or throws. `unchanged` tells whether the task's Next Steps are still
// the ones every run of the chain was planned from.
function writebackOf(runDir) {
  const seen = {};
  const none = (reason, unchanged, counts = {}) => ({ writeback: "none", step: null, reason, unchanged, task: seen.task === undefined ? null : slashed(seen.task), kept: null, removed: null, settles: null, ...counts });
  try {
    const { st, decided, task } = endedRun(runDir, seen);
    const runs = chainOf(st, decided);
    seen.runs = runs;
    const problem = plannedProblem(runs, task);
    const unchanged = problem === null;
    const { kept, removed, attempted } = settledItems(runs, plannedCount(st));
    const planned = plannedItemHashes(runs);
    const settles = !attempted && planned !== null;
    const counts = { kept: kept.length, removed: removed.length, settles };
    const result = (writeback, step) => ({ writeback, step, reason: null, unchanged, task: slashed(task), ...counts });
    if (runs.every(({ st: run }) => holds(run.replayed, "settle", run.planId))) return none("the run is settled: its Next Steps were written back and recorded", unchanged, counts);
    if (unchanged && removed.length > 0) return result("applies", "next-steps");
    if (settles && holdsExpected(planned, kept, task)) return result("settle", "settle");
    return none(problem ?? "no item of the task's Next Steps was finished by this run's chain", unchanged, counts);
  } catch (error) {
    let unchanged = false;
    if (seen.st !== undefined && seen.task !== undefined) {
      try {
        unchanged = plannedProblem(seen.runs ?? [...chainDirs(seen.st).map((dir) => ({ st: loadRun(dir) })), { st: seen.st }], seen.task) === null;
      } catch {
        unchanged = false;
      }
    }
    return none(error instanceof Refusal ? error.message : `cannot read the run: ${error && error.message}`, unchanged);
  }
}

function opNextSteps(args) {
  const { st, task, runs } = runOf(args);
  checkPlannedFrom(runs, task, extractTaskflow(task));
  const { kept, removed, attempted } = settledItems(runs, plannedCount(st));
  const settles = !attempted && plannedItemHashes(runs) !== null;
  const body = renderBody(sectionBody(readText(task)), kept);
  process.stdout.write(`OK next-steps task=${slashed(task)} kept=${kept.length} removed=${removed.length} settles=${settles ? "yes" : "no"}\n${body}`);
  return 0;
}

function opSettle(args) {
  const { st, task, runs } = runOf(args);
  const { kept, removed, attempted } = settledItems(runs, plannedCount(st));
  if (attempted) throw new Refusal("work of an item the task's Next Steps keep was attempted in this run's chain, so the run stays listed under Same todolist: settle applies only where next-steps prints settles=yes");
  const planned = plannedItemHashes(runs);
  if (planned === null) throw new Refusal("no plan of this run's chain holds the text of the task's items, since its steps were designed from them: the written-back Next Steps cannot be checked, so the run stays listed under Same todolist");
  if (!holdsExpected(planned, kept, task)) {
    throw new Refusal(`the Next Steps of ${slashed(task)} are not the ones next-steps printed: replace the section's body with the printed body exactly, then settle again`);
  }
  const data = { run: slashed(st.run), task: slashed(task), kept, removed };
  let added = 0;
  for (const { st: run } of runs) {
    if (holds(replay(readRecords(run.ledgerFile)), "settle", run.planId)) continue;
    if (claim(run.ledgerFile, { kind: "settle", keys: [run.planId], data }).won) added += 1;
  }
  process.stdout.write(`OK settle task=${slashed(task)} runs=${runs.length}${added === 0 ? " duplicate" : ""}\n`);
  return 0;
}

module.exports = { opNextSteps, opSettle, writebackOf };
