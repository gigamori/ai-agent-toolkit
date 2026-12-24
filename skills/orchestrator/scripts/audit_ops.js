"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { canonical, readRecords } = require("./run_state");
const { decide, loadRun, viewOf } = require("./exec_state");
const { buildCalls, readJsonFile } = require("./exec_ops");
const { taskPath } = require("./turn_call");

const MAX_PRINTED = 20;
const TEXT_SHOWN = 80;

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const shown = (value) => JSON.stringify(value);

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

function opAudit(args) {
  const { flags, positional } = parseArguments(args, ["run", "calls"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = path.resolve(requireFlag(flags, "run"));
  const actual = flags.calls === undefined ? null : readJsonFile(flags.calls, "calls file");
  const entries = readRecords(path.join(run, "ledger.jsonl"));
  const full = loadRun(run, entries);
  const found = [];
  let checks = 0;
  const check = (ok, entry, text) => {
    checks += 1;
    if (!ok) found.push(`line ${entry.line}: ${text}`);
    return ok;
  };
  const happened = new Set();
  const claims = [];
  const sent = [];
  const issued = [];
  for (const [index, entry] of entries.entries()) {
    const row = entry.record;
    if (row.record === "claim") {
      if (row.kind === "attempt" && full.replayed.valid.has(row.id)) {
        claims.push({ entry, index });
        for (const key of row.keys) happened.add(key);
      }
      continue;
    }
    if (typeof row.attempt !== "string") continue;
    if (!happened.has(row.attempt)) continue;
    if (row.record === "observation" && row.what === "issued" && typeof row.task_sha256 === "string") issued.push({ entry, row });
    if (row.record === "sent" && full.turns.get(row.attempt.split("#")[0])?.mode !== null) sent.push(row.attempt);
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
    if (actual !== null) {
      try {
        for (const call of buildCalls(before, decided, false)) expected.set(call.attempt, call.args);
      } catch (error) {
        if (!(error instanceof Refusal || error instanceof UsageError)) throw error;
        check(false, entry, `the calls of ${where} cannot be derived from the plan: ${error.message}`);
      }
    }
  }
  for (const { entry, row } of issued) {
    const [key, count] = row.attempt.split("#");
    const name = path.posix.basename(taskPath(run, { key, mode: null }, Number(count)));
    const recorded = typeof row.task_file === "string" ? path.posix.basename(row.task_file.replace(/\\/g, "/")) : name;
    if (!check(recorded === name, entry, `attempt ${row.attempt} records the task file ${recorded}, the plan names ${name}`)) continue;
    let data;
    try {
      data = fs.readFileSync(path.join(run, name));
    } catch {
      check(false, entry, `task file ${name} is missing; it was issued with sha256 ${row.task_sha256}`);
      continue;
    }
    const digest = crypto.createHash("sha256").update(data).digest("hex");
    check(digest === row.task_sha256, entry, `task file ${name} was changed after it was issued: its sha256 is ${digest}, the issued one is ${row.task_sha256}`);
  }
  if (actual !== null) {
    const listed = new Set();
    for (const call of actual) {
      checks += 2;
      if (listed.has(call.attempt)) {
        found.push(`calls: attempt ${call.attempt} has more than one call`);
        continue;
      }
      listed.add(call.attempt);
      const recorded = full.attempts.get(call.attempt);
      if (recorded !== undefined && viewOf(full, recorded, Date.now()).phase === "cancelled") {
        found.push(`calls: attempt ${call.attempt} was recorded as never sent, but a call is listed for it`);
        continue;
      }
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
