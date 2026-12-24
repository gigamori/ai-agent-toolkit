"use strict";

const crypto = require("crypto");
const fs = require("fs");

const { Refusal, UsageError } = require("./gate_util");

const HARNESS_NAMES = { pi: "Pi", cc: "Claude Code" };
const HARNESSES = Object.keys(HARNESS_NAMES);
const CC_SESSION_ENV = "CLAUDE_CODE_SESSION_ID";
const PI_SESSION_ENV = "PI_SESSION_ID";

function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value !== null && typeof value === "object") {
    return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${canonical(value[key])}`).join(",")}}`;
  }
  const text = JSON.stringify(value);
  if (text === undefined) throw new Refusal(`cannot hash a ${typeof value} value`);
  return text;
}

function sha256(text) {
  return crypto.createHash("sha256").update(text, "utf8").digest("hex");
}

function planHash(plan) {
  return sha256(canonical(plan));
}

function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

const nonempty = (value) => typeof value === "string" && value !== "";

function appendRecord(file, record) {
  fs.appendFileSync(file, `${JSON.stringify(record)}\n`);
}

function readRecords(file) {
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (error) {
    if (error && error.code === "ENOENT") return [];
    throw new Refusal(`cannot read ${file} (${(error && error.code) || "IO"})`);
  }
  if (text === "") return [];
  if (!text.endsWith("\n")) throw new Refusal(`${file} line ${text.split("\n").length}: the last line has no newline, so it may be a partial write`);
  const entries = [];
  const lines = text.slice(0, -1).split("\n");
  lines.forEach((line, index) => {
    const where = `${file} line ${index + 1}`;
    let record;
    try {
      record = JSON.parse(line);
    } catch {
      throw new Refusal(`${where}: not valid JSON`);
    }
    if (!isObject(record)) throw new Refusal(`${where}: not a JSON object`);
    if (typeof record.record !== "string" || record.record === "") throw new Refusal(`${where}: no record name`);
    entries.push({ line: index + 1, record });
  });
  return entries;
}

function claimShapeProblem(row) {
  if (typeof row.kind !== "string" || row.kind === "") return "a claim needs a kind";
  if (typeof row.id !== "string" || row.id === "") return "a claim needs an id";
  if (!Array.isArray(row.keys) || row.keys.length === 0) return "a claim needs a non-empty list of keys";
  if (row.keys.some((key) => typeof key !== "string" || key === "")) return "a claim key is a non-empty text";
  if (new Set(row.keys).size !== row.keys.length) return "a claim lists a key twice";
  return null;
}

function driveShapeProblem(row) {
  if (!nonempty(row.id)) return "a drive needs an id";
  if (!nonempty(row.session)) return "a drive needs the session that takes the run over";
  if (row.from !== null && !nonempty(row.from)) return "a drive names the driver it read, or null";
  return null;
}

function rebindShapeProblem(row) {
  if (!nonempty(row.id)) return "a rebind needs an id";
  if (row.session !== null && !nonempty(row.session)) return "a rebind names its session, or null";
  if (!HARNESSES.includes(row.from)) return "a rebind names the host it left: pi or cc";
  if (row.driver !== null && !nonempty(row.driver)) return "a rebind names the driver it read, or null";
  if (!isObject(row.host) || !HARNESSES.includes(row.host.harness)) return "a rebind needs a host with the harness pi or cc";
  if (!isObject(row.selections)) return "a rebind needs the selections";
  if (!isObject(row.route)) return "a rebind needs the route";
  if (!Array.isArray(row.agents)) return "a rebind needs the agents";
  return null;
}

// The attempt states the ledger order is judged by. One shape for the replay
// below and for `unfinished`, so the question "is a child of this run possibly
// still running" has one answer wherever it is asked.
const exec = () => require("./exec_state");

function newFacts(row, key) {
  return { key, claim: row, sent: null, cancelled: false, abandoned: false, response: null, late: null, refused: false, timeBound: null, stop: null };
}

function track(live, row) {
  if (typeof row.attempt !== "string") return;
  const facts = live.get(row.attempt);
  if (facts === undefined) return;
  if (row.record === "sent" && facts.sent === null) facts.sent = row;
  else if (row.record === "cancel") facts.cancelled = true;
  else if (row.record === "abandon") facts.abandoned = true;
  else if (row.record === "response") {
    if (facts.response === null && facts.stop === null) facts.response = row;
    else if (facts.response === null && facts.late === null) facts.late = row;
  } else if (row.record === "observation") {
    if (row.what === "launch-refused") facts.refused = true;
    else if (row.what === "time-bound" && facts.timeBound === null) facts.timeBound = row;
    else if (row.what === "stop-observed" && facts.stop === null) facts.stop = row;
  }
}

// Whether the child that gave `reply` is known to have ended. A Claude Code
// reply is the end. A Pi reply is, unless the host's own lines say a
// descendant was not confirmed gone or the time limit stopped it, or the reply
// holds nothing.
function replyEnded(facts, reply) {
  if (facts.claim.data?.harness !== "pi") return true;
  const attempt = { claim: facts.claim, response: reply };
  const host = exec().hostEndOf(attempt);
  if (host === null) return false;
  if (!host.child) return host.confirmed;
  if (host.lines.length === 0) return true;
  return exec().hostEndOf({ claim: facts.claim, response: { reply: host.lines.join("\n") } }).confirmed;
}

// A Pi reply whose host lines say the time limit stopped the child.
function stoppedAtLimit(facts, reply) {
  if (facts.claim.data?.harness !== "pi") return false;
  const host = exec().hostEndOf({ claim: facts.claim, response: reply });
  if (host === null) return false;
  if (!host.child || host.lines.length === 0) return host.timed;
  return exec().hostEndOf({ claim: facts.claim, response: { reply: host.lines.join("\n") } }).timed;
}

function unfinishedWhy(facts, interrupted) {
  if (facts.cancelled) return null;
  const reply = facts.response ?? facts.late;
  if (reply !== null) {
    if (replyEnded(facts, reply)) return null;
    return stoppedAtLimit(facts, reply) ? "the host stopped it at its time limit, which does not confirm that the child ended" : "the host did not confirm that the child ended";
  }
  if (facts.refused) return null;
  if (facts.abandoned) return "abandoned";
  if (facts.sent === null) return interrupted ? null : "reserved, not sent";
  if (facts.timeBound !== null) return facts.stop !== null && facts.stop.verdict === "CONFIRMED" ? null : "stopped, the stop is not confirmed";
  return "sent, no reply";
}

function unfinishedOf(live, interrupted) {
  const found = [];
  for (const facts of live.values()) {
    const why = unfinishedWhy(facts, interrupted);
    if (why === null) continue;
    const entry = { attempt: facts.key, call_id: facts.sent === null ? null : facts.sent.call_id, why };
    if (facts.sent === null && !facts.abandoned && typeof facts.claim.data?.at === "number") entry.expires = facts.claim.data.at + exec().RESERVE_MS;
    found.push(entry);
  }
  return found;
}

function replay(entries) {
  const holders = new Map();
  const valid = new Set();
  const invalid = new Set();
  const reasons = new Map();
  const live = new Map();
  let interrupted = false;
  let planHarness = null;
  let started = false;
  let driver = null;
  let driverAt = null;
  let binding = null;
  const drives = [];
  const rebinds = [];
  const harnessNow = () => (binding === null ? planHarness : binding.host.harness);
  const lose = (row, reason) => {
    invalid.add(row.id);
    reasons.set(row.id, reason);
  };
  for (const { line, record: row } of entries) {
    if (row.record === "plan") {
      if (planHarness === null && isObject(row.plan) && isObject(row.plan.host) && HARNESSES.includes(row.plan.host.harness)) planHarness = row.plan.host.harness;
      continue;
    }
    if (row.record === "interrupt") {
      interrupted = true;
      continue;
    }
    if (row.record === "drive") {
      const problem = driveShapeProblem(row);
      if (problem !== null) throw new Refusal(`ledger line ${line}: ${problem}`);
      if (!started) lose(row, "not-started");
      else if ((row.from ?? null) !== driver) lose(row, "driver");
      else if (unfinishedOf(live, interrupted).length > 0) lose(row, "unfinished");
      else {
        driver = row.session;
        driverAt = typeof row.at === "number" ? row.at : null;
        drives.push(row);
      }
      continue;
    }
    if (row.record === "rebind") {
      const problem = rebindShapeProblem(row);
      if (problem !== null) throw new Refusal(`ledger line ${line}: ${problem}`);
      if (unfinishedOf(live, interrupted).length > 0) lose(row, "unfinished");
      else if ((row.driver ?? null) !== driver) lose(row, "driver");
      else if (row.from !== harnessNow()) lose(row, "from");
      else if (row.host.harness === harnessNow()) lose(row, "same-host");
      else {
        binding = row;
        rebinds.push(row);
      }
      continue;
    }
    if (row.record !== "claim") {
      track(live, row);
      continue;
    }
    const problem = claimShapeProblem(row);
    if (problem !== null) throw new Refusal(`ledger line ${line}: ${problem}`);
    const data = isObject(row.data) ? row.data : {};
    if (row.kind === "attempt") {
      if (interrupted) { lose(row, "interrupt"); continue; }
      if (nonempty(data.session) && driver !== null && data.session !== driver) { lose(row, "session"); continue; }
      if (HARNESSES.includes(data.harness) && harnessNow() !== null && data.harness !== harnessNow()) { lose(row, "harness"); continue; }
    }
    const slots = row.keys.map((key) => `${row.kind}\u0000${key}`);
    if (slots.some((slot) => holders.has(slot))) { lose(row, "conflict"); continue; }
    for (const slot of slots) holders.set(slot, row);
    valid.add(row.id);
    if (row.kind === "attempt") for (const key of row.keys) live.set(key, newFacts(row, key));
    if (row.kind === "start" && !started) {
      started = true;
      driver = nonempty(data.session) ? data.session : null;
      driverAt = typeof data.at === "number" ? data.at : null;
    }
  }
  return { holders, valid, invalid, reasons, started, driver, driverAt, binding, drives, rebinds, unfinished: unfinishedOf(live, interrupted) };
}

function claim(file, { kind, keys, data, withToken = false }) {
  const id = crypto.randomUUID();
  const row = { record: "claim", kind, keys, id };
  const problem = claimShapeProblem(row);
  if (problem !== null) throw new Refusal(problem);
  let token;
  if (withToken) {
    token = crypto.randomBytes(16).toString("hex");
    row.token_sha256 = sha256(token);
  }
  if (data !== undefined) row.data = data;
  appendRecord(file, row);
  const replayed = replay(readRecords(file));
  const won = replayed.valid.has(id);
  if (won) return { won, id, ...(token === undefined ? {} : { token }) };
  return { won, id, reason: replayed.reasons.get(id) };
}

function holds(replayed, kind, key) {
  return replayed.holders.has(`${kind}\u0000${key}`);
}

function holdsToken(replayed, kind, key, token) {
  const row = replayed.holders.get(`${kind}\u0000${key}`);
  return row !== undefined && typeof row.token_sha256 === "string" && row.token_sha256 === sha256(String(token));
}

// The harness and session this process runs in. Claude Code sets
// CLAUDE_CODE_SESSION_ID in its tools; Pi's host sets PI_SESSION_ID. Neither
// set: the session is null and every check that needs it is skipped.
function currentSession() {
  const cc = (process.env[CC_SESSION_ENV] || "").trim();
  if (cc !== "") return { harness: "cc", session: cc };
  const pi = (process.env[PI_SESSION_ENV] || "").trim();
  return { harness: "pi", session: pi === "" ? null : pi };
}

// The pieces of a plan that a rebind replaces, as they stand now.
function bindingOf(st) {
  const source = st.replayed.binding === null || st.replayed.binding === undefined ? st.plan : st.replayed.binding;
  return { host: source.host, selections: source.selections, route: source.route, agents: source.agents };
}

const effectiveHarness = (st) => bindingOf(st).host.harness;

const shownAt = (at) => (typeof at === "number" ? ` since ${new Date(at).toISOString()}` : "");

function checkDriver(st) {
  const here = currentSession();
  if (here.session === null) return;
  const bound = effectiveHarness(st);
  if (here.harness !== bound) {
    throw new Refusal(`this run is bound to ${HARNESS_NAMES[bound]} and this session runs on ${HARNESS_NAMES[here.harness]}: name the run directory in a new start, which runs resume and moves the run`);
  }
  const { driver, driverAt } = st.replayed;
  if (driver !== null && driver !== here.session) {
    throw new Refusal(`this run is driven by session ${driver}${shownAt(driverAt)}, not by this session ${here.session}: name the run directory in a new start, which runs resume and takes the run over`);
  }
}

function unfinished(st) {
  return (st.replayed.unfinished ?? replay(st.entries).unfinished).map((entry) => ({ ...entry }));
}

module.exports = {
  HARNESS_NAMES, Refusal, UsageError, canonical, planHash, appendRecord, readRecords, replay, claim, holds, holdsToken,
  bindingOf, checkDriver, currentSession, effectiveHarness, unfinished,
};
