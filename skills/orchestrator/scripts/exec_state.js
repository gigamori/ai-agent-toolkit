"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const { Refusal, foldPath } = require("./gate_util");
const { delegationTranscripts } = require("./cc_transcripts");
const { ccCommands, ccPrompt, ccReply, ccUsage, piCommands, piPrompt, piReply, piUsage, toolActivity, writeRecord } = require("./child_record");
const { FILE_LIMIT } = require("./work_tree");
const { canonical, holds, planHash, readRecords, replay, unfinished } = require("./run_state");
const { withoutMetadata } = require("./task_sources");
const { launchFlags } = require("./launch_flags");
const { deliverablePath } = require("./turn_call");

const RESERVE_MS = 120 * 1000;
const RECOVERY_CAP = 2;
const DECISION_CAP = 2;
const ADJUDICATION = /^adjudication: work-state=(complete|stopped); option=(listed|unlisted); plan=(unchanged|changed)$/;
const VERIFICATION_HEADING = "## Verification";
const DECISION_HEADING = "## Decision request";
const FAILURE_HEADING = "## Failure report";
const APPROVER_HEADING = "## For the approver";
const NON_EXECUTE_STATUSES = ["ok", "blocked", "needs-human", "needs-decision"];
const PARENT_STATUSES = ["ok", "blocked", "needs-human"];
const SCAN_VERDICTS = ["CLEAN", "DENIED", "NO-TRANSCRIPT"];
const OBSERVATIONS = ["deny-scan", "steer-accepted", "child-session", "time-bound", "stop-observed", "restart-judge", "launch-refused"];
const TIME_BOUND_CAUSES = ["deadline", "stall"];
const STOP_VERDICTS = ["CONFIRMED", "UNCONFIRMED"];
const JUDGE_VERDICTS = ["ALLOW", "REFUSED"];
const IN_MEMORY = "none";
const UNTIL_GATE = "until";
const START_STATES = ["presented", "automatic"];
const STATUS_LINE = /^status: ([a-z-]+); file: (\S.*)$/;
const ATTEMPT_KEY = /^([0-9]{2,}[a-z]*)#([0-9]+)$/;
const LETTERS = "abcdefghijklmnopqrstuvwxyz";
const SECTION_LIMIT = 4000;
const HEADING_LIMIT = 60;
const COMMAND_LIMIT = 30;
const COMMAND_CHARS = 200;
const WORK_STATE = /^[\s>*_-]*Work state\W+(complete|stopped)\b/mi;
const LABEL = (word) => new RegExp(`^[\\s>*_-]*${word}`, "mi");
const FAILURE_FIELDS = [
  ["Error", /^[\s>*_-]*Error(?!\s+output)\b/mi], ["Reproduction", LABEL("Reproduction\\b")],
  ["Error output", LABEL("Error output\\b")], ["Target file(s)", LABEL("Target file")], ["Context", LABEL("Context\\b")],
];
const DECISION_FIELDS = [["Question", LABEL("Question\\b")], ["Options", LABEL("Options\\b")], ["Impact on remaining steps", LABEL("Impact on remaining steps")], ["Work state", WORK_STATE]];

const slashed = (p) => p.split(path.sep).join("/");
const oneLine = (text) => String(text).replace(/\s+/g, " ").trim();
const describe = (run, attemptId, mode) => `${attemptId} ${mode} ${path.basename(path.resolve(run))}`;
const sameReply = (a, b) => a.replace(/\r\n/g, "\n").trimEnd() === b.replace(/\r\n/g, "\n").trimEnd();
const baseOf = (mode) => mode.replace(/^auto-/, "");

function parseReply(text) {
  if (typeof text !== "string") return null;
  const lines = text.replace(/\s+$/, "").split(/\r?\n/);
  const last = lines[lines.length - 1];
  const match = STATUS_LINE.exec(last);
  if (match === null) return null;
  return { status: match[1], file: match[2].trim(), gist: lines.slice(0, -1).join("\n").trim(), above: lines.length > 1 ? lines[lines.length - 2].trim() : null };
}

const FOLLOWUP_LINE = /^followup ([0-9]+): ?(.*?)\s*$/;

function followupsIn(reported) {
  const lines = reported.gist.split(/\r?\n/);
  const found = [];
  for (let at = lines.length - 1; at >= 0; at -= 1) {
    const match = FOLLOWUP_LINE.exec(lines[at].trim());
    if (match === null) break;
    found.push({ step: Number(match[1]), value: match[2] });
  }
  return found;
}

function declaredFollowup(reported, step) {
  if (reported === null) return "missing";
  const own = followupsIn(reported).filter((entry) => entry.step === step);
  if (own.length === 0) return "missing";
  if (own.length > 1) return "duplicate";
  return own[0].value === "none" || own[0].value === "required" ? own[0].value : "invalid";
}

function skippedOf(st, frontiers) {
  const skippedItems = new Set();
  for (const row of st.plan.items) {
    if (row.when === null || row.when === undefined) continue;
    const before = st.plan.items.find((entry) => entry.item === row.when).turns;
    const none = before.length > 0 && before.every((key) => {
      const frontier = frontiers.get(key);
      return frontier.state === "complete" && frontier.view.reported !== null && declaredFollowup(frontier.view.reported, row.item) === "none";
    });
    if (skippedItems.has(row.when) || none) skippedItems.add(row.item);
  }
  return new Set(st.plan.items.filter((row) => skippedItems.has(row.item)).flatMap((row) => row.turns));
}

function adjudicationOf(reported) {
  const match = reported === null || reported.above === null ? null : ADJUDICATION.exec(reported.above);
  if (match === null) return null;
  return { work_state: match[1], option: match[2], changes_plan: match[3] === "changed" };
}

const HOST_PREFIX = "[subagent] ";
const HOST_CONTROL = /^\[subagent\] outcome=(\S+)/;
const HOST_OUTCOMES = ["completed", "error", "stopped"];
const HOST_TIMED = /\bcause=(?:timeout|time-out|deadline)\b/i;
const HOST_DESCENDANTS = /\bunconfirmed_descendants\b(?!=0\b)/;

// The reply the code reads a turn's status from: the child's own record when it
// was read and differs from the parent's copy, otherwise the copy.
function replyTextOf(attempt) {
  if (attempt.response === undefined) return null;
  const checked = attempt.observations.find((row) => row.what === "record-reply");
  return checked !== undefined && checked.verdict === "mismatch" && typeof checked.text === "string" ? checked.text : attempt.response.reply;
}

// How a Pi child ended, when the response shows the host confirmed it: one
// control line of a finished outcome, alone among the host's lines or (only
// for `completed`) beside the child's own text. A child's text with no control
// line is no proof of an end. A stop at the time limit, a descendant not
// confirmed gone, or a control line that does not parse is never confirmed.
function hostEndOf(attempt) {
  if (attempt.claim.data.harness !== "pi" || attempt.response === undefined) return null;
  const lines = attempt.response.reply.split(/\r?\n/).filter((line) => line.trim() !== "");
  if (lines.length === 0) return null;
  const host = lines.filter((line) => line.startsWith(HOST_PREFIX));
  const rest = lines.filter((line) => !line.startsWith(HOST_PREFIX));
  const controls = host.map((line) => HOST_CONTROL.exec(line)).filter((found) => found !== null);
  const text = host.join("\n");
  const outcome = controls.length === 1 ? controls[0][1] : null;
  const finished = outcome !== null && HOST_OUTCOMES.includes(outcome) && (rest.length === 0 || outcome === "completed");
  const timed = outcome === "stopped" && HOST_TIMED.test(text) && !HOST_DESCENDANTS.test(text);
  return { lines: host, child: rest.length > 0, outcome, confirmed: finished && !HOST_DESCENDANTS.test(text) && !HOST_TIMED.test(text), timed };
}

const hardStopOf = (attempt) => attempt.observations.some((row) => row.what === "time-bound" || (row.what === "deny-scan" && row.verdict === "DENIED"));

// What a person (or the decider) is asked about a turn that answered: a
// decision, a stop the child reported (N1-N3), or an end the host confirmed
// with no report (N4). null for what stays a terminal stop or is not a stop.
function askKindOf(attempt, turn, effective, hostEnd) {
  if (attempt.response === undefined || attempt.conflict || attempt.late !== undefined || turn.mode === null || turn.kind === "decision-turn") return null;
  if (effective === "needs-decision") return "decision";
  if (hardStopOf(attempt)) return null;
  if (effective === "aborted") return hostEnd !== null && hostEnd.confirmed ? "host-end" : null;
  return effective === "needs-human" || effective === "blocked" ? "reported" : null;
}

const askKindOfView = (view) => askKindOf(view.attempt, view.turn, view.effective, view.hostEnd);

// The Work state of a stop the code reads for itself: the child's own line
// when it reported needs-human or blocked and the work stands as a file.
function workStateOf(run, attempt, turn, reported, kind) {
  if (kind !== "reported" || reported === null || attempt.observations.some((row) => row.what === "report-incomplete")) return "stopped";
  if (reported.status !== "needs-human" && reported.status !== "blocked") return "stopped";
  const found = WORK_STATE.exec(reported.gist);
  if (found === null || found[1].toLowerCase() !== "complete") return "stopped";
  return deliverableProblem(run, turn, attempt.n) === null ? "complete" : "stopped";
}

function adoptAdjudications(st) {
  for (const attempt of st.attempts.values()) {
    const turn = st.turns.get(attempt.turn);
    if (turn === undefined || turn.kind !== "decision-turn" || attempt.response === undefined || attempt.conflict) continue;
    const scanned = attempt.observations.some((row) => row.what === "deny-scan");
    if (attempt.claim.data.harness === "cc" && !scanned) continue;
    const reported = parseReply(replyTextOf(attempt));
    if (effectiveOf(attempt, turn, reported) !== "ok") continue;
    const adjudged = adjudicationOf(reported);
    const asker = st.attempts.get(turn.parent);
    if (adjudged === null || asker === undefined || asker.decision !== undefined) continue;
    const file = deliverablePath(st.run, turn, attempt.n);
    const askerTurn = st.turns.get(asker.turn);
    const askerReported = parseReply(replyTextOf(asker));
    const kind = askerTurn === undefined ? null : askKindOf(asker, askerTurn, effectiveOf(asker, askerTurn, askerReported), hostEndOf(asker));
    const work = kind === "reported" || kind === "host-end" ? workStateOf(st.run, asker, askerTurn, askerReported, kind) : adjudged.work_state;
    asker.decision = { record: "decision", attempt: asker.id, answer: `adjudicated by turn ${turn.key}: ${file}`, ...adjudged, work_state: work, by: "llm", file, via: attempt.id };
  }
}

function effectivePlan(plan, binding) {
  if (binding === null || binding === undefined) return plan;
  return { ...plan, host: binding.host, selections: binding.selections, route: binding.route, agents: binding.agents };
}

function checkLedgerForm(ledgerFile, planRow, replayed, entries) {
  const unread = (what) => new Refusal(`${ledgerFile}: ${what}: the ledger was written by an earlier form of the skill and is not read; finish or discard that run and plan again`);
  const plan = planRow.plan;
  if (!START_STATES.includes(plan.start)) throw unread("the plan records no start state (presented or automatic)");
  if (!Number.isInteger(plan.auto) || plan.auto < 0) throw unread("the plan's automatic re-plan limit is not a number");
  if (!Array.isArray(plan.flags)) throw unread("the plan records no flags");
  if (!Array.isArray(plan.items) || plan.items.some((item) => item === null || typeof item !== "object" || !Object.hasOwn(item, "carries"))) throw unread("the plan's steps record no carries");
  if ((plan.continues ?? null) !== null && !Array.isArray(plan.continues.carried)) throw unread("the continuation records no carried steps");
  const begun = replayed.holders.get(`start\u0000${planRow.id}`);
  if (begun !== undefined) {
    const data = begun.data ?? {};
    if (!Object.hasOwn(data, "session") || !Object.hasOwn(data, "until") || !Array.isArray(data.released)) throw unread("the start records no session, range and released gates");
    if (!Array.isArray(data.flags)) throw unread("the start records no settings flags");
  }
  for (const { record: row } of entries) {
    if (row.record !== "claim" || row.kind !== "attempt" || !replayed.valid.has(row.id)) continue;
    if (row.data === undefined || !Object.hasOwn(row.data, "session")) throw unread(`the reservation of ${row.keys.join(", ")} records no session`);
  }
}

// The settings the run uses: the tokens its start took over the plan's, or
// the plan's own before it starts.
function settingsOf(ledgerFile, plan, startData) {
  const from = plan.source.from;
  const isTask = plan.source.kind === "taskflow-next-steps" || (from !== null && typeof from === "object" && from.taskflow === true);
  const own = startData !== null && startData !== undefined && Array.isArray(startData.flags) ? startData.flags : [];
  try {
    return launchFlags(own, plan.flags, isTask);
  } catch (error) {
    throw new Refusal(`${ledgerFile}: the settings tokens of the plan or its start do not read (${error.message})`);
  }
}

function loadRun(run, given) {
  const absolute = path.resolve(run);
  const ledgerFile = path.join(absolute, "ledger.jsonl");
  const entries = given ?? readRecords(ledgerFile);
  const planRow = entries.map((entry) => entry.record).find((row) => row.record === "plan");
  if (planRow === undefined) throw new Refusal(`${ledgerFile} holds no plan`);
  if (planHash(planRow.plan) !== planRow.hash) throw new Refusal(`the stored plan ${planRow.id} no longer matches its own hash: it was altered after init`);
  const replayed = replay(entries);
  checkLedgerForm(ledgerFile, planRow, replayed, entries);
  const turns = new Map(planRow.plan.turns.map((turn) => [turn.key, { ...turn, kind: "planned", role: "closing", origin: turn.key }]));
  const attempts = new Map();
  const answers = new Map();
  let replanned = null;
  let interrupted = null;
  let halted = null;
  for (const { record: row } of entries) {
    if (row.record === "interrupt") {
      if (interrupted === null) interrupted = row;
      continue;
    }
    if (row.record === "halt") {
      if (halted === null) halted = row;
      continue;
    }
    if (row.record === "claim" && row.kind === "replan") {
      if (replayed.valid.has(row.id) && replanned === null) replanned = row;
      continue;
    }
    if (row.record === "claim" && row.kind === "attempt") {
      if (!replayed.valid.has(row.id)) continue;
      for (const key of row.keys) {
        const match = ATTEMPT_KEY.exec(key);
        if (match === null) throw new Refusal(`ledger: attempt key ${key} is not <turn>#<number>`);
        const inserted = Array.isArray(row.data.inserts) ? row.data.inserts.find((entry) => entry.key === match[1]) : undefined;
        if (inserted !== undefined && !turns.has(inserted.key)) turns.set(inserted.key, { ...inserted });
        attempts.set(key, { id: key, turn: match[1], n: Number(match[2]), claim: row, observations: [], conflict: false });
      }
      continue;
    }
    if (row.record === "answer") {
      if (!answers.has(row.gate)) answers.set(row.gate, row);
      continue;
    }
    const target = typeof row.attempt === "string" ? attempts.get(row.attempt) : undefined;
    if (target === undefined) continue;
    if (row.record === "sent" && target.sent === undefined) target.sent = row;
    else if (row.record === "cancel" && target.cancelled === undefined) target.cancelled = row;
    else if (row.record === "abandon" && target.abandoned === undefined) target.abandoned = row;
    else if (row.record === "response") {
      if (target.response === undefined && !target.observations.some((entry) => entry.what === "stop-observed")) target.response = row;
      else if (target.response === undefined) {
        if (target.late === undefined) target.late = row;
        else if (canonical(target.late.reply) !== canonical(row.reply)) target.conflict = true;
      } else if (canonical(target.response.reply) !== canonical(row.reply)) target.conflict = true;
    } else if (row.record === "observation") target.observations.push(row);
    else if (row.record === "judgement" && target.judgement === undefined) target.judgement = row;
    else if (row.record === "decision" && target.decision === undefined) target.decision = row;
    else if (row.record === "conflict") target.conflict = true;
  }
  const begun = replayed.holders.get(`start\u0000${planRow.id}`);
  const st = {
    run: absolute, ledgerFile, entries, replayed, plan: planRow.plan, planId: planRow.id, planRow,
    effective: effectivePlan(planRow.plan, replayed.binding ?? null),
    started: holds(replayed, "start", planRow.id), startData: begun === undefined ? null : begun.data, attempts, answers, turns, replanned, interrupted, halted,
    settings: settingsOf(ledgerFile, planRow.plan, begun === undefined ? null : begun.data),
  };
  adoptAdjudications(st);
  return st;
}

function recordSource(run, attempt, turn) {
  if (attempt.claim.data.harness === "cc") {
    const session = typeof attempt.claim.data.session === "string" && attempt.claim.data.session !== "" ? attempt.claim.data.session : undefined;
    const found = delegationTranscripts(describe(run, attempt.id, turn.mode), undefined, session);
    return found.transcripts.length === 0 ? { none: found.reason } : { file: found.transcripts[0], read: ccReply };
  }
  const named = attempt.observations.find((row) => row.what === "child-session");
  if (named === undefined) return null;
  if (named.path === IN_MEMORY) return { none: "the child session was in memory only" };
  return { file: named.path, read: piReply };
}

function readRecordReply(source) {
  try {
    if (!fs.statSync(source.file).isFile()) return { none: `${slashed(source.file)} is not a file` };
    const reply = source.read(source.file);
    return reply === null || reply.empty ? { none: `${slashed(source.file)} holds no reply` } : { reply };
  } catch (error) {
    return { none: `${slashed(source.file)} does not read (${(error && error.code) || "malformed"})` };
  }
}

function checkRecordReply(run, attempt, turn) {
  if (attempt.response === undefined) return null;
  const lines = attempt.response.reply.split(/\r?\n/).filter((line) => line.trim() !== "");
  if (attempt.claim.data.harness === "pi" && lines.length > 0 && lines.every((line) => line.startsWith("[subagent] "))) {
    return { verdict: "none", detail: "the response holds only the host's [subagent] lines: there is no child reply to compare" };
  }
  const source = recordSource(run, attempt, turn);
  if (source === null) return null;
  if (source.none !== undefined) return { verdict: "none", detail: source.none };
  const read = readRecordReply(source);
  if (read.none !== undefined) return { verdict: "none", detail: read.none };
  const same = sameReply(read.reply.text, attempt.response.reply);
  const found = { verdict: same ? "match" : "mismatch", source: slashed(source.file), ...(same ? {} : { text: read.reply.text }) };
  found.prompt = promptCheck(attempt, source.file);
  return found;
}

function promptCheck(attempt, file) {
  const issued = attempt.observations.find((row) => row.what === "issued");
  if (issued === undefined) return "unknown";
  let prompt;
  try {
    prompt = (attempt.claim.data.harness === "cc" ? ccPrompt : piPrompt)(file);
  } catch {
    return "unknown";
  }
  if (typeof prompt !== "string") return "unknown";
  return crypto.createHash("sha256").update(prompt).digest("hex") === issued.prompt_sha256 ? "match" : "mismatch";
}

const taskFileOf = (attempt) => {
  const issued = attempt.observations.find((row) => row.what === "issued");
  return issued !== undefined && typeof issued.task_file === "string" && typeof issued.task_sha256 === "string" ? issued.task_file : null;
};

// What the child's own record shows of its tool calls: whether it read the
// task file, and the files its file tools wrote. null when the record was not
// read, or the reader gave nothing usable.
function toolsOf(run, attempt, turn) {
  const source = recordSource(run, attempt, turn);
  if (source === null || source.file === undefined) return null;
  const taskFile = taskFileOf(attempt);
  let found;
  try {
    found = toolActivity(source.file, attempt.claim.data.harness, taskFile === null ? undefined : taskFile);
  } catch {
    return null;
  }
  if (found === null || typeof found !== "object" || !Array.isArray(found.files) || !found.files.every((entry) => typeof entry === "string")) return null;
  return { read: ["read", "missing"].includes(found.read) ? found.read : "unknown", files: found.files };
}

// Whether the child read the task file its prompt points at. `missing` only
// where the record is the child's own, was read, and nothing else explains the
// silence: a stop the host or the scan decided, a first message that is not
// the one issued. A reply with no status line (the host's lines alone) is
// never asked about it: validateReply reads no status from it.
function taskReadOf(run, attempt, turn) {
  if (taskFileOf(attempt) === null || attempt.response === undefined || hardStopOf(attempt)) return "unknown";
  const checked = attempt.observations.find((row) => row.what === "record-reply");
  if (checked === undefined || checked.verdict === "none" || checked.prompt === "mismatch") return "unknown";
  const found = toolsOf(run, attempt, turn);
  return found === null ? "unknown" : found.read;
}

function lastReplyPath(run, turn, n) {
  return slashed(deliverablePath(run, turn).replace(/\.md$/, `${n > 1 ? `-attempt${n}` : ""}-last-reply.md`));
}

// The file holding an attempt's last reply: from the child's record when it
// reads, else the parent's copy, else (always) a note that none was kept.
function lastReplyOf(st, askerId, write = true, always = false) {
  const attempt = st.attempts.get(askerId);
  const turn = st.turns.get(attempt.turn);
  const out = lastReplyPath(st.run, turn, attempt.n);
  if (fs.existsSync(out)) return out;
  if (!write) return null;
  const host = hostEndOf(attempt);
  const hostOnly = host !== null && !host.child;
  const source = hostOnly ? null : recordSource(st.run, attempt, turn);
  const read = source === null || source.none !== undefined ? { none: "no record" } : readRecordReply(source);
  let from = read.none === undefined ? { source: source.file, reply: read.reply } : null;
  if (from === null && attempt.response !== undefined && attempt.response.reply.trim() !== "") {
    const label = hostOnly ? "the host's end line of the child" : "the parent's copy of the reply (the child's record did not read)";
    from = { source: label, reply: { text: attempt.response.reply, empty: false, entry: "-", stopReason: "-", clean: host === null || host.child } };
  }
  if (from === null && !always) return null;
  writeRecord({ out: path.resolve(out), source: from === null ? "no reply was kept" : from.source, reply: from === null ? null : from.reply, deliverable: path.resolve(deliverablePath(st.run, turn, attempt.n)) });
  return out;
}

function effectiveOf(attempt, turn, reported) {
  const scan = attempt.observations.find((row) => row.what === "deny-scan");
  if (scan !== undefined && scan.verdict === "DENIED") return attempt.observations.some((row) => row.what === "time-bound") ? "needs-human" : "blocked";
  let status;
  if (reported === null) status = "aborted";
  else if (turn.mode === null) status = PARENT_STATUSES.includes(reported.status) ? reported.status : "needs-human";
  else if (baseOf(turn.mode) !== "execute" && !NON_EXECUTE_STATUSES.includes(reported.status)) status = "needs-human";
  else status = reported.status;
  if (attempt.observations.some((row) => row.what === "report-incomplete") && ["ok", "failed", "needs-decision"].includes(status)) return "needs-human";
  const answer = attempt.decision;
  if (["needs-decision", "needs-human", "blocked"].includes(status) && answer !== undefined && answer.option === "listed" && answer.changes_plan === false && answer.work_state === "complete") status = "ok";
  return status;
}

function viewOf(st, attempt, now) {
  const turn = st.turns.get(attempt.turn);
  if (turn === undefined) throw new Refusal(`ledger: attempt ${attempt.id} names turn ${attempt.turn}, which neither the plan nor an insertion defines`);
  let phase = "reserved";
  if (attempt.cancelled !== undefined) phase = "cancelled";
  else if (attempt.abandoned !== undefined) phase = "abandoned";
  else if (attempt.response !== undefined) phase = "responded";
  else if (attempt.observations.some((row) => row.what === "launch-refused")) phase = "refused";
  else if (attempt.sent !== undefined) phase = "sent";
  if (phase === "reserved" && st.interrupted !== null) phase = "cancelled";
  const view = {
    id: attempt.id, turn, n: attempt.n, phase, attempt, conflict: attempt.conflict,
    harness: attempt.claim.data.harness, group: attempt.claim.data.group,
    expired: phase === "reserved" && now - attempt.claim.data.at > RESERVE_MS,
    reported: null, effective: null, needsScan: attempt.claim.data.harness === "cc", judgement: attempt.judgement ?? null, decision: attempt.decision ?? null,
    scan: attempt.observations.find((row) => row.what === "deny-scan") ?? null,
    timeBound: attempt.observations.find((row) => row.what === "time-bound") ?? null,
    stop: attempt.observations.find((row) => row.what === "stop-observed") ?? null,
    restartJudge: attempt.observations.find((row) => row.what === "restart-judge") ?? null,
    refusal: attempt.observations.find((row) => row.what === "launch-refused") ?? null,
    incomplete: attempt.observations.find((row) => row.what === "report-incomplete") ?? null,
    late: attempt.late !== undefined,
    steered: attempt.observations.some((row) => row.what === "steer-accepted"),
    hostEnd: null,
    record: (attempt.observations.find((row) => row.what === "record-reply") ?? { verdict: null }).verdict,
    prompt: (attempt.observations.find((row) => row.what === "record-reply") ?? { prompt: null }).prompt ?? null,
  };
  if (phase === "responded") {
    view.reported = parseReply(replyTextOf(attempt));
    view.effective = effectiveOf(attempt, turn, view.reported);
    if (view.reported === null) view.hostEnd = hostEndOf(attempt);
  }
  return view;
}

const stemOf = (run, view) => slashed(path.join(run, `${view.turn.key}-${view.n}`));
const stopCause = (view) => (view.timeBound !== null && view.timeBound.cause === "deadline" ? "deadline" : "ended");

const closing = (view) => view.turn.role === "closing";
const awaitingScan = (view) => !view.conflict && !view.late && view.needsScan && view.scan === null
  && (view.phase === "responded" || (view.phase === "sent" && view.timeBound !== null && view.stop !== null));
const judgeable = (view) => view.effective === "ok"
  || (view.effective === "needs-decision" && view.decision !== null && view.decision.changes_plan === true && view.decision.work_state === "complete");
const awaitingJudgement = (view) => view.phase === "responded" && !view.conflict && view.turn.mode !== null && closing(view) && judgeable(view) && (!view.needsScan || view.scan !== null) && view.judgement === null;

const decisionFile = (run, view) => path.join(run, `${view.turn.key}-decision-${view.n}.md`);

function seriesOf(st, origin) {
  return [...st.turns.values()].filter((turn) => turn.origin === origin).sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
}

function nextKey(st, origin) {
  const inserted = seriesOf(st, origin).length - 1;
  if (inserted >= LETTERS.length) throw new Refusal(`turn ${origin} has used every insertion letter`);
  return `${origin}${LETTERS[inserted]}`;
}

function refusalGate(lv, cause) {
  if (lv.conflict) return cause("conflicting-results", "needs-human", lv);
  const { reason, detail } = lv.refusal;
  if (reason === "stale") return { state: "stale-plan", view: lv };
  if (reason === "rejected") return lv.n === 1 ? { state: "need", need: { type: "relaunch", refused: lv } } : cause("relaunch-cap", "needs-human", lv);
  const stopped = cause("launch-refused", "blocked", lv);
  stopped.cause.reason = reason;
  stopped.cause.detail = detail;
  return stopped;
}

function restartGate(lv, cause) {
  if (lv.harness !== "cc") return cause(lv.hostEnd != null && lv.hostEnd.timed ? "deadline" : "stop-unconfirmable", "needs-human", lv);
  if (lv.stop === null) return { state: "need-stop", view: lv };
  if (lv.stop.verdict !== "CONFIRMED") return cause("stop-unconfirmed", "needs-human", lv);
  if (stopCause(lv) === "deadline") return cause("deadline", "needs-human", lv);
  if (lv.n !== 1) return cause("restart-cap", "needs-human", lv);
  if (lv.restartJudge === null) return { state: "need-judge", view: lv };
  if (lv.restartJudge.verdict !== "ALLOW") return cause("restart-refused", "needs-human", lv);
  return { state: "need", need: { type: "restart", aborted: lv, seconds: lv.restartJudge.seconds } };
}

function frontierOf(st, views, origin) {
  const series = seriesOf(st, origin);
  const last = series[series.length - 1];
  const mine = views.filter((view) => view.turn.key === last.key).filter((view) => view.phase !== "cancelled").sort((a, b) => a.n - b.n);
  let lv = mine.length === 0 ? null : mine[mine.length - 1];
  const originTurn = st.turns.get(origin);
  const cause = (why, effective, view) => ({
    state: "cause",
    cause: { attempt: view === null ? null : view.id, turn: view === null ? last.key : view.turn.key, effective, reported: view === null || view.reported === null ? null : view.reported.status, why, ...(view === null || view.incomplete === null ? {} : { detail: view.incomplete.detail }) },
  });
  const whole = views.filter((view) => view.turn.origin === origin && view.phase !== "cancelled");
  if (lv !== null && lv.phase === "sent" && lv.timeBound !== null && lv.stop === null) return { state: "need-stop", view: lv };
  const late = whole.find((view) => view.late);
  if (late !== undefined) return cause("late-reply", "needs-human", late);
  const conflicting = whole.find((view) => view.conflict);
  if (conflicting !== undefined) return cause("conflicting-results", "needs-human", conflicting);
  if (lv === null) return last.kind === "planned" ? { state: "unstarted" } : { state: "need", need: { type: "reissue", def: last } };
  if (lv.phase === "abandoned") return cause("abandoned", "needs-human", lv);
  if (lv.expired) return cause("reservation-expired", "needs-human", lv);
  if (lv.phase === "refused") return refusalGate(lv, cause);
  if (lv.phase === "reserved" || (lv.phase === "sent" && lv.timeBound === null)) return { state: "live" };
  if (awaitingScan(lv)) return { state: "pending" };
  if (lv.timeBound !== null && lv.scan !== null && lv.scan.verdict === "DENIED") return cause("stop-not-denial", "needs-human", lv);
  if ((lv.phase === "sent" || lv.effective === "aborted") && askKindOfView(lv) !== "host-end") return restartGate(lv, cause);
  if (lv.turn.kind === "decision-turn") {
    const asker = views.find((view) => view.id === lv.turn.parent);
    if (lv.effective === "needs-human" && !hardStopOf(lv.attempt) && asker !== undefined && asker.phase === "responded") {
      if (asker.decision === null) return { state: "question", view: asker, ask: askKindOfView(asker) ?? "decision", via: lv };
      lv = asker;
    } else {
      if (lv.effective !== "ok") return cause("reported", lv.effective, lv);
      if (asker === undefined || asker.decision === null) return cause("no-adjudication", "needs-human", lv);
      lv = asker;
    }
  }
  if (awaitingJudgement(lv)) return { state: "pending" };
  const effective = lv.effective;
  const recover = (reason) => {
    if (baseOf(originTurn.mode) !== "execute") return cause(reason === "failed" ? "reported" : "rejected", reason === "failed" ? effective : "rejected", lv);
    if (series.filter((turn) => turn.kind === "recovery-debug").length >= RECOVERY_CAP) return cause("recovery-cap", "blocked", lv);
    return { state: "need", need: { type: "debug", closing: lv, reason } };
  };
  const asked = askKindOfView(lv);
  if (asked !== null) {
    if (lv.decision === null) {
      if (asked === "host-end" && whole.some((view) => view.id !== lv.id && view.hostEnd !== null && view.hostEnd.confirmed)) return cause("restart-cap", "needs-human", lv);
      if (st.settings.decider !== "llm") return { state: "question", view: lv, ask: asked, via: null };
      if (series.filter((turn) => turn.kind === "decision-turn").length >= DECISION_CAP) return cause("decision-cap", "needs-human", lv);
      return { state: "need", need: { type: "decision-turn", asker: lv, ask: asked } };
    }
    if (lv.decision.changes_plan === true) return { state: "replan", view: lv, accepted: lv.judgement !== null && lv.judgement.accept === true };
    return { state: "need", need: { type: "rerun", asker: lv } };
  }
  if (effective === "ok") {
    if (lv.turn.mode === null) return { state: "complete", view: lv };
    if (!closing(lv)) return { state: "need", need: { type: "reexecute", debug: lv } };
    if (lv.judgement !== null && lv.judgement.accept === true) return { state: "complete", view: lv };
    return recover("rejected");
  }
  if (effective === "failed") return recover("failed");
  return cause("reported", effective, lv);
}

const gateId = (gate) => (gate.until !== undefined ? UNTIL_GATE : gate.target ?? `carried:${gate.carries}`);

function carriedGate(st, gate) {
  if (gate.carries === undefined || (st.plan.continues ?? null) === null) return null;
  return st.plan.continues.gates.find((entry) => entry.id === gate.carries) ?? null;
}

// The step number a run's approval stops at, while the person has not released
// it; null when the start named no range or the range was released.
function untilOf(st) {
  const data = st.startData;
  if (data === null || data === undefined || !Number.isInteger(data.until)) return null;
  const answer = st.answers.get(UNTIL_GATE);
  return answer !== undefined && answer.answer === "approve" ? null : data.until;
}

const itemOfTurn = (st, key) => st.plan.items.find((row) => row.turns.includes(key));

function scopeOf(st, completeKeys) {
  const until = untilOf(st);
  if (until === null) return { until: null, inScope: () => true, gate: null };
  const inScope = (key) => Number(itemOfTurn(st, key).item) <= until;
  const outside = st.plan.turns.map((turn) => turn.key).filter((key) => !inScope(key) && !completeKeys.has(key));
  const finished = st.plan.turns.every((turn) => !inScope(turn.key) || completeKeys.has(turn.key));
  return { until, inScope, gate: finished && outside.length > 0 ? { until, target: null, holds: outside } : null };
}

function gateStates(st, completeKeys) {
  const early = new Set(st.startData !== null && Array.isArray(st.startData.released) ? st.startData.released : []);
  return st.plan.gates.map((gate) => {
    const id = gateId(gate);
    const carried = carriedGate(st, gate);
    const given = carried !== null && carried.answer === "approve" ? { answer: "approve", evidence: carried.evidence, carried: true } : null;
    const answer = st.answers.get(id) ?? given;
    const opened = answer === null && early.has(id);
    const targetDone = gate.target === null || completeKeys.has(gate.target);
    let state = "waiting";
    if (targetDone && answer === null && !opened) state = "question";
    else if (answer !== null && answer.answer === "reject") state = "rejected";
    else if ((answer !== null || opened) && targetDone) state = "released";
    return { gate, answer, state, early: opened };
  });
}

function decisionFilesOf(st, views, origin) {
  return views.filter((view) => view.turn.origin === origin && view.decision !== null).sort((a, b) => (a.id < b.id ? -1 : 1)).map((view) => slashed(view.decision.file));
}

function outputsOf(st, summary, origin) {
  if (summary.skipped.has(origin)) return st.turns.get(origin).inputs.flatMap((input) => outputsOf(st, summary, input));
  const final = summary.frontiers.get(origin);
  return [slashed(deliverablePath(st.run, final.view.turn, final.view.n)), ...decisionFilesOf(st, summary.views, origin)];
}

function insertionFor(st, summary, origin, need) {
  const views = summary.views;
  const series = seriesOf(st, origin);
  const originTurn = st.turns.get(origin);
  const key = nextKey(st, origin);
  const decisions = decisionFilesOf(st, views, origin);
  if (need.type === "reissue") return { def: need.def, write: null };
  if (need.type === "debug") {
    const failed = need.closing;
    const reasonFile = slashed(path.join(st.run, `${key}-reason.md`));
    const inputs = [slashed(deliverablePath(st.run, failed.turn, failed.n))];
    let write = null;
    if (need.reason === "rejected") {
      const why = failed.judgement === null ? "no reason recorded" : failed.judgement.reason;
      write = { path: reasonFile, text: `The parent did not accept the work of turn ${failed.turn.key} (${failed.judgement && failed.judgement.by === "code" ? "found by the code" : "judged by the parent"}).\nReason: ${why}\n${observedOf(st, failed)}` };
      inputs.push(reasonFile);
    }
    inputs.push(...decisions);
    return { def: { key, kind: "recovery-debug", role: "debug", origin, mode: "debug", parent: failed.id, inherits: null, inputs, cause: need.reason }, write };
  }
  if (need.type === "reexecute") {
    const closingTurn = [...series].reverse().find((turn) => turn.role === "closing" && turn.key < need.debug.turn.key);
    const debugOut = slashed(deliverablePath(st.run, need.debug.turn, need.debug.n));
    return { def: { key, kind: "recovery-reexecute", role: "closing", origin, mode: originTurn.mode, parent: need.debug.id, inherits: closingTurn.key, inputs: [debugOut, ...decisions] }, write: null };
  }
  const asker = need.asker;
  if (need.type === "decision-turn") {
    const remainingFile = slashed(path.join(st.run, `${key}-remaining.md`));
    const remaining = remainingOf(st, summary, { decision: asker.id });
    const own = slashed(deliverablePath(st.run, asker.turn, asker.n));
    const stop = need.ask === "reported" || need.ask === "host-end";
    const replyFile = lastReplyPath(st.run, asker.turn, asker.n);
    return {
      def: {
        key, kind: "decision-turn", role: "decider", origin, mode: "review-dev", parent: asker.id, inherits: null,
        inputs: stop ? [replyFile, ...(deliverableProblem(st.run, asker.turn, asker.n) === null ? [own] : []), ...decisions] : [own, ...decisions],
        remaining: remainingFile,
        ...(stop ? { from_reply: replyFile, work_state: workStateOf(st.run, asker.attempt, asker.turn, asker.reported, need.ask) } : {}),
      },
      write: { path: remainingFile, text: renderRemaining(st.run, remaining, null, null) },
    };
  }
  const askerOwn = deliverableProblem(st.run, asker.turn, asker.n) === null ? [slashed(deliverablePath(st.run, asker.turn, asker.n))] : [];
  const askerInputs = asker.turn.kind === "planned" ? asker.turn.inputs.flatMap((input) => outputsOf(st, summary, input)) : asker.turn.inputs;
  const recovery = asker.turn.kind === "recovery-debug" || asker.turn.kind === "recovery-reexecute" ? asker.turn.kind : asker.turn.recovery;
  return {
    def: {
      key, kind: "decision-rerun", role: asker.turn.role, origin, mode: asker.turn.mode, parent: asker.decision.via ?? asker.id, inherits: asker.turn.key, asker: asker.id,
      inputs: [...new Set([...askerInputs, ...askerOwn, ...decisions])],
      ...(recovery === undefined ? {} : { recovery }),
    },
    write: null,
  };
}

// The decision turn of an attempt that returned needs-human (N5), the one a
// person answers in the decider's place; null when there is none.
function deciderStopOf(views, asker) {
  const found = views.filter((view) => view.turn.kind === "decision-turn" && view.turn.parent === asker.id && view.phase === "responded" && !view.conflict && !view.late);
  const last = found[found.length - 1];
  return last !== undefined && last.effective === "needs-human" && !hardStopOf(last.attempt) ? last : null;
}

function decide(st, now = Date.now()) {
  const views = [...st.attempts.values()].sort((a, b) => (a.turn === b.turn ? a.n - b.n : a.turn < b.turn ? -1 : 1)).map((attempt) => viewOf(st, attempt, now));
  const origins = st.plan.turns.map((turn) => turn.key);
  const frontiers = new Map(origins.map((origin) => [origin, frontierOf(st, views, origin)]));
  const completeKeys = new Set(origins.filter((origin) => frontiers.get(origin).state === "complete" || frontiers.get(origin).accepted === true));
  const skipped = skippedOf(st, frontiers);
  for (const key of skipped) completeKeys.add(key);
  const scope = scopeOf(st, completeKeys);
  const summary = { views, frontiers, completeKeys, skipped, gates: gateStates(st, completeKeys), until: scope.until, untilGate: scope.gate };
  const scanning = views.filter(awaitingScan);
  if (scanning.length > 0) return { ...summary, action: "deny-scan", attempts: scanning };
  const judging = views.filter(awaitingJudgement);
  if (judging.length > 0) return { ...summary, action: "judge", attempts: judging };
  const stopping = origins.map((origin) => frontiers.get(origin)).filter((entry) => entry.state === "need-stop").map((entry) => entry.view);
  if (stopping.length > 0) return { ...summary, action: "stop-observe", attempts: stopping };
  const asking = origins.map((origin) => frontiers.get(origin)).filter((entry) => entry.state === "need-judge").map((entry) => entry.view);
  if (asking.length > 0) return { ...summary, action: "restart-judge", attempts: asking };
  const outstanding = views.filter((view) => (view.phase === "reserved" && !view.expired) || (view.phase === "sent" && view.timeBound === null));
  if (outstanding.length > 0) return { ...summary, action: "wait", attempts: outstanding };
  const states = origins.map((origin) => ({ origin, ...frontiers.get(origin) }));
  const causes = states.filter((entry) => entry.state === "cause").map((entry) => entry.cause);
  if (st.halted !== null) return { ...summary, action: "stop", causes: [{ attempt: null, turn: null, effective: "needs-human", reported: null, why: "person-stopped", evidence: st.halted.evidence }, ...causes] };
  if (causes.length > 0) return { ...summary, action: "stop", causes };
  if (st.replanned !== null) return { ...summary, action: "replan", cause: st.replanned.data.cause, recorded: st.replanned };
  if (st.interrupted !== null) return { ...summary, action: "replan", cause: { interrupt: st.interrupted.evidence } };
  const refusedRange = st.answers.get(UNTIL_GATE);
  if (refusedRange !== undefined && refusedRange.answer === "reject") return { ...summary, action: "replan", cause: { gate: UNTIL_GATE, evidence: refusedRange.evidence } };
  const rejected = summary.gates.find((entry) => entry.state === "rejected");
  if (rejected !== undefined) return { ...summary, action: "replan", cause: { gate: rejected.gate.target, evidence: rejected.answer.evidence } };
  const changed = states.find((entry) => entry.state === "replan");
  if (changed !== undefined) return { ...summary, action: "replan", cause: { attempt: changed.view.id, answer: changed.view.decision.answer } };
  const stale = states.find((entry) => entry.state === "stale-plan");
  if (stale !== undefined) return { ...summary, action: "replan", cause: { stale_plan: stale.view.id, detail: stale.view.refusal.detail } };
  const asked = states.find((entry) => entry.state === "question");
  if (asked !== undefined) return { ...summary, action: "decision-question", view: asked.view, ask: asked.ask, via: asked.via };
  const question = summary.gates.find((entry) => entry.state === "question");
  if (question !== undefined) return { ...summary, action: "gate-question", gate: question.gate };
  const needs = states.filter((entry) => entry.state === "need");
  if (needs.length > 0) {
    const turns = needs.map((entry) => {
      if (entry.need.type === "restart" || entry.need.type === "relaunch") {
        const again = entry.need.type === "restart" ? entry.need.aborted : entry.need.refused;
        const latest = Math.max(0, ...views.filter((view) => view.turn.key === again.turn.key).map((view) => view.n));
        const base = { key: again.turn.key, n: latest + 1, mode: again.turn.mode };
        return entry.need.type === "restart" ? { ...base, restart: { of: again.id, seconds: entry.need.seconds } } : { ...base, relaunch: { of: again.id } };
      }
      const { def, write } = insertionFor(st, summary, entry.origin, entry.need);
      const highest = Math.max(0, ...views.filter((view) => view.turn.key === def.key).map((view) => view.n));
      return { key: def.key, n: highest + 1, mode: def.mode, insert: def, write };
    });
    return { ...summary, action: "dispatch", group: null, turns };
  }
  const started = new Set(views.filter((view) => view.phase !== "cancelled").map((view) => view.turn.origin));
  for (const [position, group] of st.plan.groups.entries()) {
    const eligible = group.filter((key) => !completeKeys.has(key) && scope.inScope(key));
    if (eligible.length === 0) continue;
    const candidates = eligible.filter((key) => !started.has(key));
    if (candidates.length === 0) return { ...summary, action: "stop", causes: [{ attempt: null, turn: null, effective: "needs-human", reported: null, why: "no-eligible-turn" }] };
    const parent = candidates.find((key) => st.turns.get(key).mode === null);
    if (parent !== undefined) {
      const highest = Math.max(0, ...views.filter((view) => view.turn.key === parent).map((view) => view.n));
      return { ...summary, action: "parent-step", group: position + 1, turns: [{ key: parent, n: highest + 1, mode: null }] };
    }
    const turns = candidates.map((key) => {
      const highest = Math.max(0, ...views.filter((view) => view.turn.key === key).map((view) => view.n));
      return { key, n: highest + 1, mode: st.turns.get(key).mode };
    });
    return { ...summary, action: "dispatch", group: position + 1, turns };
  }
  if (scope.gate !== null) return { ...summary, action: "gate-question", gate: scope.gate };
  return { ...summary, action: "done" };
}

function answersOf(st) {
  const found = [];
  for (const [gate, row] of st.answers) {
    found.push({ token: `gate:${gate}`, kind: "gate", by: "human", answer: row.answer, evidence: row.evidence, changes_plan: row.answer === "reject" });
  }
  for (const attempt of st.attempts.values()) {
    const row = attempt.decision;
    if (row !== undefined) found.push({ token: `decision:${attempt.id}`, kind: "decision", by: row.by, answer: row.answer, evidence: slashed(row.file), changes_plan: row.changes_plan === true });
  }
  if (st.interrupted !== null) found.push({ token: "interrupt", kind: "interrupt", by: "human", answer: null, evidence: st.interrupted.evidence, changes_plan: true });
  return found;
}

function remainingOf(st, summary, cause) {
  const done = [];
  const open = [];
  for (const turn of st.plan.turns) {
    const origin = turn.key;
    const item = st.plan.items.find((row) => row.turns.includes(origin)).item;
    const base = { turn: origin, item, mode: turn.mode, part: turn.part };
    if (summary.skipped.has(origin)) {
      done.push({ ...base, outputs: [], skipped: true });
      continue;
    }
    if (summary.completeKeys.has(origin)) {
      done.push({ ...base, outputs: outputsOf(st, summary, origin) });
      continue;
    }
    const tried = summary.views.filter((view) => view.turn.origin === origin && view.phase !== "cancelled" && view.phase !== "refused");
    const evidence = [...new Set(tried.filter((view) => view.phase === "responded").map((view) => deliverablePath(st.run, view.turn, view.n)).filter((file) => fs.existsSync(file)).map(slashed))];
    evidence.push(...decisionFilesOf(st, summary.views, origin));
    const frontier = summary.frontiers.get(origin);
    if (frontier.state === "replan") {
      const asker = frontier.view;
      open.push({ ...base, state: asker.turn.role === "debug" ? "in-recovery" : "asked", answer: asker.decision.answer, work_state: asker.decision.work_state, evidence });
      continue;
    }
    open.push({ ...base, state: tried.length === 0 ? "not-started" : "incomplete", evidence });
  }
  const gates = summary.gates.filter((entry) => entry.state !== "released").map((entry) => ({
    id: gateId(entry.gate), target: entry.gate.target, ...(entry.gate.carries === undefined ? {} : { carries: entry.gate.carries }),
    holds: entry.gate.holds, state: entry.state,
    ...(entry.answer === null ? {} : { answer: entry.answer.answer, evidence: entry.answer.evidence }),
    outputs: targetOutputs(st, summary, entry.gate),
  }));
  return { cause, done, open, gates, answers: answersOf(st), until: untilOf(st), out_of_scope: outOfScopeOf(st, summary), unfinished: unfinished(st) };
}

// The steps after an unreleased range that still have work to do, by number and
// first line.
function outOfScopeOf(st, summary) {
  const until = untilOf(st);
  if (until === null) return [];
  return st.plan.items
    .filter((row) => Number(row.item) > until && row.turns.some((key) => !summary.completeKeys.has(key)))
    .map((row) => ({ item: row.item, title: withoutMetadata(row.text).split("\n", 1)[0].trim() }));
}

// The answers a person gave, as decisions, to the turn that is the target of a
// gate: the one text that gate's answer may repeat before the work is accepted.
function humanDecisionsOf(st, origin) {
  const found = [];
  for (const attempt of st.attempts.values()) {
    const turn = st.turns.get(attempt.turn);
    if (turn !== undefined && turn.origin === origin && attempt.decision !== undefined && attempt.decision.by === "human") found.push(attempt.decision.answer);
  }
  return found;
}

function stoppedRemaining(st, decided) {
  if (decided.action !== "stop") return null;
  return remainingOf(st, decided, { stopped: decided.causes });
}

function targetOutputs(st, summary, gate) {
  if (gate.target !== null) return summary.completeKeys.has(gate.target) ? outputsOf(st, summary, gate.target) : [];
  const carried = carriedGate(st, gate);
  return carried === null ? [] : carried.outputs;
}

// The run's remaining work. With the plan, each step's first line, and on an
// open step the mark a continuing step copies; without it, neither.
function renderRemaining(run, remaining, auto, plan) {
  const firstLine = (item) => {
    const row = plan === null ? undefined : plan.items.find((entry) => entry.item === item);
    return row === undefined ? "" : `; first line: ${row.text.split("\n", 1)[0].trim()}`;
  };
  const mark = (item) => (plan === null ? "" : `; mark: (carries: ${item})`);
  const lines = [`# Remaining work of ${slashed(run)}`, "", `Cause: ${JSON.stringify(remaining.cause)}`];
  if (auto !== null) lines.push(`Automatic: limit ${auto.limit}, used ${auto.used}, ${auto.granted ? "the next plan may start unapproved" : "the next plan waits for the user's approval"}`);
  lines.push("", "## Done");
  for (const entry of remaining.done) lines.push(`- turn ${entry.turn} (item ${entry.item}, ${entry.mode ?? "parent"}${entry.part === null ? "" : `, part ${entry.part}`}): ${entry.skipped === true ? "skipped" : entry.outputs.join(", ")}${firstLine(entry.item)}`);
  lines.push("", "## Open");
  for (const entry of remaining.open) {
    const answer = entry.answer === undefined ? "" : `; answer: ${entry.answer}; work: ${entry.work_state}`;
    const evidence = entry.evidence.length === 0 ? "" : `; evidence: ${entry.evidence.join(", ")}`;
    lines.push(`- turn ${entry.turn} (item ${entry.item}, ${entry.mode ?? "parent"}${entry.part === null ? "" : `, part ${entry.part}`}): ${entry.state}${answer}${evidence}${mark(entry.item)}${firstLine(entry.item)}`);
  }
  lines.push("", "## Unresolved human gates");
  for (const gate of remaining.gates) lines.push(`- gate ${gate.id}, holding ${gate.holds.join(", ")}: ${gate.state}${gate.answer === undefined ? "" : `; answer: ${gate.answer}; evidence: ${gate.evidence}`}`);
  lines.push("", "## Answers");
  for (const entry of remaining.answers) {
    lines.push(`- ${entry.token}: by ${entry.by}; ${entry.answer === null ? "" : `answer: ${oneLine(entry.answer)}; `}changes the remaining steps: ${entry.changes_plan ? "yes" : "no"}; evidence: ${oneLine(entry.evidence)}`);
  }
  if (Number.isInteger(remaining.until)) {
    lines.push("", "## Scope", `Warning: the person approved this run only through step ${remaining.until}, and did not release the rest. Steps after it were never approved; the approval is not carried to a plan that continues this run.`);
    for (const entry of remaining.out_of_scope) lines.push(`- step ${entry.item}, outside the approved range: ${entry.title}`);
  }
  if (Array.isArray(remaining.unfinished) && remaining.unfinished.length > 0) {
    lines.push("", "## Attempts not known to have ended");
    for (const entry of remaining.unfinished) lines.push(`- ${entry.attempt}, call ${entry.call_id ?? "not sent"}: ${entry.why}${entry.expires === undefined ? "" : `; its reservation expires ${new Date(entry.expires).toISOString()}`}`);
  }
  return `${lines.join("\n")}\n`;
}

function readDeliverable(run, turn, n = 1) {
  try {
    return fs.readFileSync(deliverablePath(run, turn, n), "utf8");
  } catch {
    return null;
  }
}

function deliverableProblem(run, turn, n = 1) {
  let stat;
  try {
    stat = fs.statSync(deliverablePath(run, turn, n));
  } catch {
    return "the deliverable file does not exist";
  }
  if (!stat.isFile() || stat.size === 0) return "the deliverable file is empty";
  return null;
}

function headingsOf(text) {
  const found = [];
  let fenced = false;
  for (const line of text.split(/\r?\n/)) {
    if (/^\s*```/.test(line)) fenced = !fenced;
    else if (!fenced && /^#{1,6}\s/.test(line)) found.push(line.trimEnd());
    if (found.length >= HEADING_LIMIT) break;
  }
  return found;
}

function sectionOf(text, heading) {
  const level = /^#+/.exec(heading)[0].length;
  const lines = text.split(/\r?\n/);
  let fenced = false;
  let collected = null;
  for (const line of lines) {
    if (/^\s*```/.test(line)) fenced = !fenced;
    if (collected === null) {
      if (!fenced && line.trimEnd() === heading) collected = [];
      continue;
    }
    const match = !fenced && /^(#{1,6})\s/.exec(line);
    if (match && match[1].length <= level) break;
    collected.push(line);
  }
  if (collected === null) return null;
  return collected.join("\n").trim().slice(0, SECTION_LIMIT);
}

function reportProblem(run, turn, status, n) {
  const failed = status === "failed" && turn.mode !== null && baseOf(turn.mode) === "execute";
  if (!failed && status !== "needs-decision") return null;
  const text = readDeliverable(run, turn, n);
  const section = text === null ? null : sectionOf(text, failed ? FAILURE_HEADING : DECISION_HEADING);
  const missing = (failed ? FAILURE_FIELDS : DECISION_FIELDS).filter(([, pattern]) => section === null || !pattern.test(section)).map(([name]) => name);
  return missing.length === 0 ? null : `the ${failed ? "Failure report" : "Decision request"} lacks: ${missing.join(", ")}`;
}

// What the child of a gate's target wrote for the person who approves its
// work, verbatim. null when the section is absent, empty or says none.
function approverSectionOf(run, view) {
  const text = readDeliverable(run, view.turn, view.n);
  const section = text === null ? null : sectionOf(text, APPROVER_HEADING);
  if (section === null || section === "" || /^none\.?$/i.test(section)) return null;
  return section;
}

function decisionRequestOf(run, view) {
  const text = readDeliverable(run, view.turn, view.n);
  const section = text === null ? null : sectionOf(text, DECISION_HEADING);
  const state = section === null ? null : WORK_STATE.exec(section);
  return { request: section, workState: state === null ? null : state[1].toLowerCase() };
}

const editsTree = (mode) => mode === null || baseOf(mode) === "execute";

function treeFile(run, turn, n) {
  return slashed(deliverablePath(run, turn).replace(/\.md$/, `${n > 1 ? `-attempt${n}` : ""}-tree-before.json`));
}

const TOOL_CALLS_NOTE = "only the files the child's file tools (edit, write) wrote, read from its own record; changes made by shell commands are not included, so a short or empty list does not mean nothing else changed";

// Where no work tree snapshot could be taken, the files the child's file
// tools wrote stand in, and say what they leave out.
function toolCallFiles(st, view, note) {
  const found = view.record === "match" && view.turn.mode !== null ? toolsOf(st.run, view.attempt, view.turn) : null;
  if (found === null) return { applies: true, note };
  const unique = [...new Set(found.files)].sort();
  const shown = unique.slice(0, FILE_LIMIT);
  return {
    applies: true,
    snapshot_note: note,
    changed: { scope: "tool-calls", repo: null, files: shown.map((file) => ({ path: file, change: "written" })), omitted: unique.length - shown.length, head_moved: false, note: TOOL_CALLS_NOTE },
  };
}

function changedFilesOf(st, view) {
  if (!editsTree(view.turn.mode)) return { applies: false };
  const before = view.attempt.observations.find((row) => row.what === "tree-before");
  if (before === undefined) return { applies: true, note: "no work tree snapshot was taken when this attempt was reserved" };
  if (before.unavailable !== undefined) return toolCallFiles(st, view, before.unavailable);
  const afterOf = (id) => {
    const attempt = st.attempts.get(id);
    return attempt === undefined ? undefined : attempt.observations.find((row) => row.what === "tree-after");
  };
  const own = afterOf(view.id);
  if (own === undefined) return { applies: true, note: "the work tree was not compared after this attempt's response" };
  if (own.unavailable !== undefined) return toolCallFiles(st, view, own.unavailable);
  const usable = before.members.map(afterOf).filter((row) => row !== undefined && row.unavailable === undefined);
  if (before.members.length === 1) {
    return { applies: true, changed: { scope: "attempt", repo: own.repo, files: own.files, omitted: own.omitted, head_moved: own.head_moved } };
  }
  const merged = new Map();
  for (const row of usable.sort((a, b) => a.at - b.at)) for (const entry of row.files) merged.set(entry.path, entry);
  const all = [...merged.values()].sort((a, b) => (a.path < b.path ? -1 : a.path > b.path ? 1 : 0));
  const shown = all.slice(0, FILE_LIMIT);
  return {
    applies: true,
    changed: {
      scope: "group", repo: own.repo, files: shown, head_moved: usable.some((row) => row.head_moved),
      omitted: Math.max(...usable.map((row) => row.omitted)) + (all.length - shown.length),
    },
  };
}

function commandsOf(st, view) {
  if (view.record !== "match") return null;
  const source = recordSource(st.run, view.attempt, view.turn);
  if (source === null || source.file === undefined) return null;
  let rows;
  try {
    rows = (view.harness === "cc" ? ccCommands : piCommands)(source.file);
  } catch {
    return null;
  }
  const clip = (command) => (command.length > COMMAND_CHARS ? command.slice(0, COMMAND_CHARS) : command);
  const shown = rows.slice(-COMMAND_LIMIT).map((row) => ({ ...row, command: clip(row.command) }));
  return { calls: shown, omitted: rows.length - shown.length };
}

function observedOf(st, view) {
  const lines = ["What the code observed of that attempt:"];
  const tree = changedFilesOf(st, view);
  if (tree.applies && tree.changed === undefined) lines.push(`- Changed files: not observed (${tree.note})`);
  else if (tree.applies) {
    const { scope, repo, files, omitted, head_moved: moved, note } = tree.changed;
    const named = files.length === 0 ? "none" : files.map((entry) => `${entry.path} (${entry.change})`).join(", ");
    if (scope === "tool-calls") lines.push(`- Changed files (not observed on the work tree: ${tree.snapshot_note}; ${note}): ${named}${omitted > 0 ? `; ${omitted} more` : ""}`);
    else lines.push(`- Changed files (${scope}, in ${repo}): ${named}${omitted > 0 ? `; ${omitted} more` : ""}${moved ? "; HEAD moved" : ""}`);
  }
  const commands = commandsOf(st, view);
  if (commands === null) lines.push("- Commands the child ran: not read (the child's record was not found or does not match its reply)");
  else {
    const result = (row) => (row.outcome === "ok" ? "ok" : row.outcome === "failed" ? `failed${row.exit === null ? "" : ` (exit ${row.exit})`}` : "result unknown");
    const ran = commands.calls.length === 0 ? "none" : commands.calls.map((row) => `\`${oneLine(row.command)}\` ${result(row)}`).join("; ");
    lines.push(`- Commands the child ran: ${ran}${commands.omitted > 0 ? ` (${commands.omitted} earlier not shown)` : ""}`);
  }
  return `${lines.join("\n")}\n`;
}

function usageOf(st, view) {
  if (view.record !== "match") return null;
  const source = recordSource(st.run, view.attempt, view.turn);
  if (source === null || source.file === undefined) return null;
  try {
    return (view.harness === "cc" ? ccUsage : piUsage)(source.file);
  } catch {
    return null;
  }
}

function materialOf(st, view) {
  const item = st.plan.items.find((row) => row.turns.includes(view.turn.origin));
  const file = deliverablePath(st.run, view.turn, view.n);
  let text = "";
  let bytes = 0;
  let exists = false;
  try {
    bytes = fs.statSync(file).size;
    text = fs.readFileSync(file, "utf8");
    exists = true;
  } catch {
    exists = false;
  }
  const section = exists ? sectionOf(text, VERIFICATION_HEADING) : null;
  const commands = commandsOf(st, view);
  const tree = changedFilesOf(st, view);
  const taskRead = taskFileOf(view.attempt) === null ? null : taskReadOf(st.run, view.attempt, view.turn);
  const dependents = st.plan.items.filter((row) => row.when === item.item);
  const material = {
    attempt: view.id,
    turn: view.turn.key,
    kind: view.turn.kind,
    item: { item: item.item, text: item.text },
    reply: {
      status: view.reported.status,
      file: view.reported.file,
      gist: view.reported.gist,
      file_matches_plan: foldPath(view.reported.file) === foldPath(file),
      record: view.record,
    },
    deliverable: { path: slashed(file), exists, bytes, headings: exists ? headingsOf(text) : [] },
    verification: section === null || section === "" ? null : section,
    deny_scan: view.scan === null ? null : view.scan.verdict,
    steered: view.steered,
    prompt_sent: view.prompt ?? "unknown",
    ...(taskRead === null ? {} : { task_file_read: taskRead }),
    self_reported: ["reply", "verification", ...(dependents.length === 0 ? [] : ["followups"])],
    ...(dependents.length === 0 ? {} : { followups: dependents.map((row) => ({ step: row.item, declared: declaredFollowup(view.reported, row.item) })) }),
    commands,
    changed_files: tree.changed ?? null,
    ...(tree.note === undefined && tree.snapshot_note === undefined ? {} : { changed_files_note: tree.note ?? tree.snapshot_note }),
    observed: ["deliverable", ...(view.scan === null ? [] : ["deny-scan"]), ...(view.record === "match" ? ["child-record"] : []), ...(commands === null ? [] : ["commands"]), ...(tree.changed === undefined ? [] : [tree.changed.scope === "tool-calls" ? "file-tool-writes" : "changed-files"]), ...(taskRead === "read" ? ["task-file-read"] : [])],
    unknown: [...(tree.applies && (tree.changed === undefined || tree.changed.scope === "tool-calls") ? ["changed-files"] : []), ...(commands === null ? ["commands"] : []), ...(taskRead === "unknown" ? ["task-file-read"] : [])],
  };
  if (view.decision !== null) material.decision = { answer: view.decision.answer, option: view.decision.option, by: view.decision.by, path: slashed(view.decision.file) };
  return material;
}

module.exports = {
  RESERVE_MS, SCAN_VERDICTS, OBSERVATIONS, VERIFICATION_HEADING,
  UNTIL_GATE, untilOf, scopeOf, outOfScopeOf, gateStates, effectivePlan, stoppedRemaining, humanDecisionsOf,
  checkLedgerForm, parseReply, loadRun, viewOf, decide, awaitingJudgement, awaitingScan, deliverableProblem, reportProblem, decisionRequestOf, approverSectionOf, answersOf, remainingOf, renderRemaining,
  decisionFile, outputsOf, materialOf, usageOf, effectiveOf, seriesOf, nextKey, stemOf, stopCause, TIME_BOUND_CAUSES, STOP_VERDICTS, JUDGE_VERDICTS, gateId, carriedGate, editsTree, treeFile, changedFilesOf, PARENT_STATUSES,
  describe, checkRecordReply, lastReplyOf, lastReplyPath, IN_MEMORY, replyTextOf, hostEndOf, askKindOf, askKindOfView, workStateOf, deciderStopOf, hardStopOf,
  recordSource, readRecordReply, taskFileOf, taskReadOf,
};
