"use strict";

const fs = require("fs");
const path = require("path");

const { renderPolicy, renderResolutions } = require("./binding");
const { Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { canonical, readRecords } = require("./run_state");
const { decide, loadRun } = require("./exec_state");
const { buildCalls, readJsonFile } = require("./exec_ops");

const MAX_PRINTED = 20;
const RECORD_KINDS = ["plan", "claim", "sent", "cancel", "abandon", "response", "observation", "judgement", "answer", "decision", "interrupt", "conflict"];
const PRECEDES = { response: ["sent"], judgement: ["response"], decision: ["response"] };
const OBSERVATION_PRECEDES = {
  "deny-scan": ["response", "stop-observed"], "record-reply": ["response"], "report-incomplete": ["response"], "tree-after": ["response"],
  "child-session": ["sent"], "steer-accepted": ["sent"], "tree-before": ["claim"],
  "time-bound": ["sent"], "stop-observed": ["time-bound", "response"], "restart-judge": ["stop-observed"], "launch-refused": ["claim"],
};
const TEXT_SHOWN = 80;

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const shown = (value) => JSON.stringify(value);

function readCalls(file) {
  const calls = readJsonFile(file, "calls file");
  if (!Array.isArray(calls)) throw new UsageError("the calls file must be a JSON list");
  for (const call of calls) {
    if (!isObject(call) || typeof call.attempt !== "string" || call.attempt === "" || !isObject(call.args) || Object.keys(call).length !== 2) {
      throw new UsageError("each call is {attempt, args}");
    }
  }
  return calls;
}

function differences(expected, actual, where) {
  if (typeof expected === "string" && typeof actual === "string") {
    if (expected === actual) return [];
    if (expected.length <= TEXT_SHOWN && actual.length <= TEXT_SHOWN) return [`${where} is ${shown(actual)}, the plan derives ${shown(expected)}`];
    let at = 0;
    while (at < expected.length && at < actual.length && expected[at] === actual[at]) at += 1;
    return [`${where} differs at character ${at + 1}`];
  }
  if (Array.isArray(expected) && Array.isArray(actual)) {
    const found = [];
    for (let index = 0; index < Math.max(expected.length, actual.length); index += 1) {
      if (index >= actual.length) found.push(`${where}[${index}] is missing (the plan derives ${shown(expected[index])})`);
      else if (index >= expected.length) found.push(`${where}[${index}] is not in the call the plan derives`);
      else found.push(...differences(expected[index], actual[index], `${where}[${index}]`));
    }
    return found;
  }
  if (isObject(expected) && isObject(actual)) {
    const found = [];
    for (const key of Object.keys(expected)) {
      if (!Object.hasOwn(actual, key)) found.push(`${where}.${key} is missing (the plan derives ${shown(expected[key])})`);
      else found.push(...differences(expected[key], actual[key], `${where}.${key}`));
    }
    for (const key of Object.keys(actual)) if (!Object.hasOwn(expected, key)) found.push(`${where}.${key} is not in the call the plan derives`);
    return found;
  }
  return canonical(expected) === canonical(actual) ? [] : [`${where} is ${shown(actual)}, the plan derives ${shown(expected)}`];
}

function keyOf(line) {
  try {
    return JSON.parse(line).key ?? "a line with no key";
  } catch {
    return "a line that is not JSON";
  }
}

function evidenceProblems(run, name, planId, wanted) {
  const file = path.join(run, name);
  let held;
  try {
    held = fs.readFileSync(file, "utf8");
  } catch {
    return [`${name} cannot be read: the evidence of plan ${planId} is missing`];
  }
  if (held === wanted) return [];
  const have = held.split("\n").filter((line) => line !== "");
  const want = wanted.split("\n").filter((line) => line !== "");
  const found = [];
  for (const line of want) if (!have.includes(line)) found.push(`${name} has no line equal to the plan's ${keyOf(line)}`);
  for (const line of have) if (!want.includes(line)) found.push(`${name} holds a line the plan does not derive: ${keyOf(line)}`);
  return found.length > 0 ? found : [`${name} holds the plan's lines in another order or repeats a line`];
}

function opAudit(args) {
  const { flags, positional } = parseArguments(args, ["run", "calls"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = path.resolve(requireFlag(flags, "run"));
  const actual = flags.calls === undefined ? null : readCalls(flags.calls);
  const entries = readRecords(path.join(run, "ledger.jsonl"));
  const full = loadRun(run, entries);
  const found = [];
  let checks = 0;
  const check = (ok, entry, text) => {
    checks += 1;
    if (!ok) found.push(`line ${entry.line}: ${text}`);
    return ok;
  };
  const planned = entries.find((entry) => entry.record.record === "plan");
  if (planned !== undefined) {
    const { id, plan } = planned.record;
    const evidence = [["resolutions.jsonl", renderResolutions(id, plan)], ["policy.jsonl", renderPolicy(id, plan)]];
    for (const [name, wanted] of evidence) for (const text of evidenceProblems(run, name, id, wanted)) check(false, planned, text);
  }
  const happened = new Map();
  const claims = [];
  const sent = [];
  for (const [index, entry] of entries.entries()) {
    const row = entry.record;
    if (!RECORD_KINDS.includes(row.record)) {
      check(false, entry, `record ${row.record} is not one this version writes`);
      continue;
    }
    if (row.record === "claim") {
      if (row.kind === "attempt" && full.replayed.valid.has(row.id)) {
        claims.push({ entry, index });
        for (const key of row.keys) happened.set(key, new Set(["claim"]));
      }
      continue;
    }
    if (typeof row.attempt !== "string") continue;
    const earlier = happened.get(row.attempt);
    if (!check(earlier !== undefined, entry, `${row.record} names attempt ${row.attempt}, which no earlier reservation holds`)) continue;
    if (row.record === "conflict") check(false, entry, `recorded a conflict: attempt ${row.attempt} got a second, different ${row.what}`);
    let needs = PRECEDES[row.record];
    if (row.record === "observation") {
      needs = OBSERVATION_PRECEDES[row.what];
      if (!check(needs !== undefined, entry, `observation ${row.what} is not one this version writes`)) continue;
    }
    if (needs !== undefined) check(needs.some((token) => earlier.has(token)), entry, `${row.record}${row.what === undefined ? "" : ` ${row.what}`} of attempt ${row.attempt} comes before its ${needs.join(" or ")}`);
    if (row.record === "cancel") check(!earlier.has("sent"), entry, `attempt ${row.attempt} was cancelled after it was sent`);
    if (row.record === "sent" && full.turns.get(row.attempt.split("#")[0])?.mode !== null) sent.push(row.attempt);
    earlier.add(row.record);
    if (row.record === "observation") earlier.add(row.what);
  }
  const expected = new Map();
  for (const { entry, index } of claims) {
    const row = entry.record;
    const where = row.keys.join(", ");
    let before;
    try {
      before = loadRun(run, entries.slice(0, index));
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
      check(false, entry, `the history before the reservation of ${where} does not read: ${error.message}`);
      continue;
    }
    if (!check(before.started, entry, `reserved ${where} before the plan was started`)) continue;
    let decided;
    try {
      decided = decide(before, typeof row.data?.at === "number" ? row.data.at : Date.now());
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
      check(false, entry, `the history before the reservation of ${where} does not decide: ${error.message}`);
      continue;
    }
    const allowed = decided.action === "dispatch" || decided.action === "parent-step" ? decided.turns.map((turn) => `${turn.key}#${turn.n}`) : [];
    const allowedText = allowed.length === 0 ? `no reservation at that point (next action: ${decided.action})` : `${allowed.join(", ")} at that point`;
    const same = allowed.length === row.keys.length && allowed.every((key) => row.keys.includes(key));
    if (!check(same, entry, `reserved ${where}, but the plan allowed ${allowedText}`)) continue;
    check(row.data?.group === decided.group, entry, `reserved ${where} in group ${row.data?.group}, but the plan's group was ${decided.group}`);
    const inserts = decided.turns.filter((turn) => turn.insert !== undefined).map((turn) => turn.insert);
    check(canonical(row.data?.inserts ?? []) === canonical(inserts), entry, `the inserted turns differ from what the history called for at ${where}`);
    if (actual !== null) {
      try {
        for (const call of buildCalls(before, decided, false)) expected.set(call.attempt, call.args);
      } catch (error) {
        if (!(error instanceof Refusal || error instanceof UsageError)) throw error;
        check(false, entry, `the calls of ${where} cannot be derived from the plan: ${error.message}`);
      }
    }
  }
  if (actual !== null) {
    const listed = new Set();
    for (const call of actual) {
      listed.add(call.attempt);
      const want = expected.get(call.attempt);
      checks += 1;
      if (want === undefined) {
        found.push(`calls: a call is listed for attempt ${call.attempt}, which no reservation holds`);
        continue;
      }
      const diff = differences(want, call.args, "args");
      checks += 1;
      for (const text of diff.slice(0, 5)) found.push(`calls: attempt ${call.attempt}: ${text}`);
    }
    for (const attempt of sent) {
      checks += 1;
      if (!listed.has(attempt)) found.push(`calls: attempt ${attempt} was sent, but the calls hold none for it`);
    }
  }
  if (found.length > 0) {
    for (const line of found.slice(0, MAX_PRINTED)) process.stdout.write(`VIOLATION ${line}\n`);
    if (found.length > MAX_PRINTED) process.stdout.write(`VIOLATION ... ${found.length - MAX_PRINTED} more\n`);
    process.stdout.write(`FAILED ${found.length} violation(s), ${checks} checks\n`);
    return 1;
  }
  process.stdout.write(`OK audit rows=${entries.length} reservations=${claims.length} calls=${actual === null ? "not given" : actual.length} checks=${checks}\n`);
  return 0;
}

module.exports = { opAudit };
