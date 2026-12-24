"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { appendRecord, canonical, checkDriver, claim, currentSession, holdsToken, unfinished } = require("./run_state");
const { JUDGE_VERDICTS, OBSERVATIONS, PARENT_STATUSES, SCAN_VERDICTS, STOP_VERDICTS, TIME_BOUND_CAUSES, UNTIL_GATE, readRecordReply, recordSource, taskFileOf, taskReadOf, outOfScopeOf, askKindOfView, awaitingJudgement, changedFilesOf, checkRecordReply, describe, deciderStopOf, editsTree, humanDecisionsOf, lastReplyOf, replyTextOf, treeFile, untilOf, awaitingScan, carriedGate, decide, gateId, decisionFile, decisionRequestOf, deliverableProblem, loadRun, materialOf, reportProblem, outputsOf, parseReply, remainingOf, renderRemaining, stemOf, stopCause, stoppedRemaining, viewOf } = require("./exec_state");
const { gateQuestionOf, questionOf, readRequestOf, waitingOf } = require("./question");
const { deliverablePath, deriveCall, deriveInsertedCall, taskPath } = require("./turn_call");
const { changedSince, snapshotTree } = require("./work_tree");
const { costLines, costOf } = require("./run_cost");

const RECORD_FIELDS = {
  sent: ["kind", "attempt", "call_id"],
  cancel: ["kind", "attempt", "token"],
  abandon: ["kind", "attempt"],
  response: ["kind", "attempt", "reply"],
  observation: ["kind", "attempt", "what", "verdict", "path", "cause", "seconds", "reason", "detail"],
  judgement: ["kind", "attempt", "accept", "reason"],
  answer: ["kind", "gate", "answer", "evidence"],
  decision: ["kind", "attempt", "answer", "option", "changes_plan"],
  interrupt: ["kind", "evidence"],
  halt: ["kind", "evidence"],
  "parent-step": ["kind", "attempt", "phase", "status", "gist"],
};

const slashed = (p) => p.split(path.sep).join("/");
const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const sessionOf = (view) => (typeof view.attempt.claim.data.session === "string" ? view.attempt.claim.data.session : null);
const nonempty = (value) => typeof value === "string" && value.trim() !== "";

function readJsonFile(file, label) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
  } catch (error) {
    throw new UsageError(`cannot read the ${label}: ${(error && error.code) || "not valid JSON"}`);
  }
}

function describeView(view) {
  return { attempt: view.id, turn: view.turn.key, phase: view.phase, ...(view.turn.mode === null ? { parent: true } : {}) };
}

function sentDeadline(st, view) {
  const allowed = [...st.attempts.values()].map((attempt) => (attempt.turn === view.turn.key && attempt.n < view.n
    ? attempt.observations.find((row) => row.what === "restart-judge" && row.verdict === "ALLOW") : undefined)).find((row) => row !== undefined);
  return allowed !== undefined ? allowed.seconds : st.plan.turns.find((turn) => turn.key === view.turn.origin).deadline;
}

function publicAction(action, st) {
  if (action.action === "wait") return { action: "wait", attempts: action.attempts.map(describeView) };
  if (action.action === "deny-scan") {
    return { action: "deny-scan", attempts: action.attempts.map((view) => ({ ...describeView(view), call_id: view.attempt.sent.call_id, session: sessionOf(view) })) };
  }
  if (action.action === "judge") {
    return { action: "judge", attempts: action.attempts.map((view) => ({ ...describeView(view), material: materialOf(st, view) })) };
  }
  if (action.action === "stop-observe") {
    return {
      action: "stop-observe",
      attempts: action.attempts.map((view) => ({
        ...describeView(view), stem: stemOf(st.run, view), cause: stopCause(view), task_stop: view.phase === "responded" ? "completed" : "call",
        desc: describe(st.run, view.id, view.turn.mode), deadline: sentDeadline(st, view), session: sessionOf(view),
      })),
    };
  }
  if (action.action === "restart-judge") {
    return { action: "restart-judge", attempts: action.attempts.map((view) => ({ ...describeView(view), stem: stemOf(st.run, view), deliverable: deliverablePath(st.run, view.turn, view.n), session: sessionOf(view) })) };
  }
  if (action.action === "decision-question" || action.action === "gate-question") {
    const read = readRequestOf(st, action);
    if (read !== null) return { action: "read", ...read };
  }
  if (action.action === "decision-question") {
    const asked = questionOf(st, action.view, { kind: action.ask, via: action.via });
    return {
      action: "decision-question", attempt: action.view.id, turn: action.view.turn.key, deliverable: deliverablePath(st.run, action.view.turn, action.view.n),
      kind: asked.kind, request: asked.request, work_state: asked.workState, ask: asked.ask,
    };
  }
  if (action.action === "gate-question") {
    const carried = carriedGate(st, action.gate);
    return {
      action: "gate-question", gate: { ...action.gate, id: gateId(action.gate), ...(carried === null ? {} : { carried }) },
      deliverable: action.gate.target === null ? null : outputsOf(st, action, action.gate.target)[0],
      ask: gateQuestionOf(st, action, action.gate),
    };
  }
  if (action.action === "stop") return stopAction(st, action);
  if (action.action === "replan") return replanAction(st, action.recorded);
  return { action: action.action };
}

const REMAINING_FILE = "remaining.md";

function stopAction(st, decided) {
  const file = path.join(st.run, REMAINING_FILE);
  const text = renderRemaining(st.run, stoppedRemaining(st, decided), null);
  if (!fs.existsSync(file) || fs.readFileSync(file, "utf8") !== text) fs.writeFileSync(file, text);
  return { action: "stop", causes: decided.causes, remaining_file: slashed(file) };
}

function replanAction(st, row) {
  const file = path.join(st.run, REMAINING_FILE);
  if (!fs.existsSync(file)) fs.writeFileSync(file, renderRemaining(st.run, row.data.remaining, row.data.auto));
  return { action: "replan", continues: st.run.split(path.sep).join("/"), cause: row.data.cause, auto: row.data.auto, remaining: row.data.remaining, remaining_file: file.split(path.sep).join("/") };
}

function recordReplan(st, decided) {
  const limit = st.plan.auto;
  const used = (st.plan.continues ?? null) === null ? 0 : st.plan.continues.used;
  const auto = { limit, used, granted: used < limit && decided.cause.stale_plan === undefined && untilOf(st) === null };
  const result = claim(st.ledgerFile, { kind: "replan", keys: [st.planId], data: { at: Date.now(), cause: decided.cause, auto, remaining: remainingOf(st, decided, decided.cause) } });
  const after = loadRun(st.run);
  if (after.replanned === null) throw new Refusal(`the replan claim ${result.id} did not replay`);
  return replanAction(after, after.replanned);
}

function observeTreeBefore(st, turns, calls) {
  const editing = calls.filter((entry) => editsTree(entry.mode));
  if (editing.length === 0) return;
  const first = turns[calls.indexOf(editing[0])];
  let where;
  try {
    const snapshot = (st.plan.ws ?? null) === null ? { unavailable: "the plan names no work place (ws)" } : snapshotTree(st.plan.ws);
    if (snapshot.unavailable !== undefined) where = { unavailable: snapshot.unavailable };
    else {
      const file = treeFile(st.run, { key: first.key, mode: first.mode }, first.n);
      fs.writeFileSync(file, JSON.stringify({ repo: snapshot.repo, head: snapshot.head, files: snapshot.files }));
      where = { file, repo: snapshot.repo, head: snapshot.head, count: Object.keys(snapshot.files).length };
    }
  } catch (error) {
    where = { unavailable: `the work tree snapshot failed (${(error && error.code) || "internal"})` };
  }
  const members = calls.map((entry) => entry.attempt);
  const at = Date.now();
  for (const entry of editing) appendRecord(st.ledgerFile, { record: "observation", attempt: entry.attempt, what: "tree-before", members, ...where, by: "code", at });
}

function observeTreeAfter(st, attemptId) {
  const attempt = loadRun(st.run).attempts.get(attemptId);
  const before = attempt.observations.find((row) => row.what === "tree-before");
  if (before === undefined || before.file === undefined || attempt.observations.some((row) => row.what === "tree-after")) return;
  let found;
  try {
    found = changedSince(before.file, st.run);
  } catch (error) {
    found = { unavailable: `the work tree comparison failed (${(error && error.code) || "internal"})` };
  }
  appendRecord(st.ledgerFile, { record: "observation", attempt: attemptId, what: "tree-after", ...found, by: "code", at: Date.now() });
}

const sha256Of = (text) => crypto.createHash("sha256").update(text).digest("hex");

function taskDigest(file) {
  try {
    return sha256Of(fs.readFileSync(file));
  } catch {
    return null;
  }
}

function observeIssued(st, calls) {
  const field = st.effective.host.harness === "cc" ? "prompt" : "task";
  const at = Date.now();
  for (const entry of calls) {
    if (typeof entry.args[field] !== "string") continue;
    const digest = taskDigest(entry.task_file);
    appendRecord(st.ledgerFile, {
      record: "observation", attempt: entry.attempt, what: "issued", prompt_sha256: sha256Of(entry.args[field]),
      ...(digest === null ? {} : { task_file: entry.task_file, task_sha256: digest }), by: "code", at,
    });
  }
}

function steerMessage(kind, seconds) {
  const name = kind === "decision-turn" ? "steerDecision" : "steerWrapUp";
  const fragments = require("./prompt_fragments.json");
  if (typeof fragments[name] !== "string") throw new Error(`prompt_fragments.json has no ${name}`);
  return fragments[name].replaceAll("<seconds>", () => String(seconds));
}

function derivationOf(st) {
  return {
    absolute: st.run, found: { id: st.planId, plan: st.effective }, start: st.replayed.holders.get(`start\u0000${st.planId}`),
    sources: slashed(path.join(st.run, `${st.planId}-task-sources.json`)),
  };
}

function buildCalls(st, decided, write) {
  const state = derivationOf(st);
  return decided.turns.filter((entry) => entry.mode !== null).map((entry) => {
    const again = entry.restart ?? entry.relaunch;
    const def = entry.insert ?? (again === undefined ? undefined : st.turns.get(entry.key));
    const planned = def === undefined || def.kind === "planned";
    const attempt = `${entry.key}#${entry.n}`;
    const description = describe(st.run, attempt, entry.mode);
    const origin = st.plan.turns.find((turn) => turn.key === (planned ? entry.key : def.origin));
    if (write && entry.write !== undefined && entry.write !== null) fs.writeFileSync(entry.write.path, entry.write.text);
    const lastReply = def !== undefined && def.kind === "decision-rerun" ? lastReplyOf(st, def.asker, write) : null;
    if (write && def !== undefined && def.kind === "decision-turn" && def.from_reply !== undefined) lastReplyOf(st, def.parent, true, true);
    const approvals = decided.gates.filter((held) => held.gate.holds.includes(origin.key)).map((held) => {
      if (held.early) return { early: true };
      return held.gate.target === null ? null : outputsOf(st, decided, held.gate.target)[0];
    });
    const deadline = entry.restart === undefined ? origin.deadline : entry.restart.seconds;
    const args = planned
      ? deriveCall({ run: st.run, plan: st.planId, turn: entry.key, description, inputs: st.turns.get(entry.key).inputs.flatMap((key) => outputsOf(st, decided, key)), attempt: entry.n, approvals, state, deadline, write })
      : deriveInsertedCall({ run: st.run, plan: st.planId, insert: def, description, lastReply, attempt: entry.n, approvals, state, deadline, write });
    const kind = planned ? "planned" : def.kind;
    return {
      attempt, turn: entry.key, mode: entry.mode, kind, deliverable: deliverablePath(st.run, { key: entry.key, mode: entry.mode }, entry.n), last_reply: lastReply, args,
      task_file: taskPath(st.run, { key: entry.key, mode: entry.mode }, entry.n),
      deadline,
      ...(st.effective.host.harness === "pi" ? { steer_message: steerMessage(kind, deadline) } : {}),
      ...(entry.restart === undefined ? {} : { restart_of: entry.restart.of }),
      ...(entry.relaunch === undefined ? {} : { relaunch_of: entry.relaunch.of }),
    };
  });
}

function lostClaim(run) {
  const after = loadRun(run);
  const again = decide(after);
  if (again.action === "dispatch" || again.action === "parent-step") return { action: "wait", attempts: [], note: "a competing reservation was recorded first: call next again" };
  if (again.action === "replan" && again.recorded === undefined) return recordReplan(after, again);
  return publicAction(again, after);
}

function reserveParentStep(st, decided) {
  const [entry] = decided.turns;
  const attempt = `${entry.key}#${entry.n}`;
  const result = claim(st.ledgerFile, { kind: "attempt", keys: [attempt], data: { at: Date.now(), harness: "parent", session: currentSession().session, group: decided.group }, withToken: true });
  if (!result.won) return lostClaim(st.run);
  const row = st.plan.items.find((item) => item.turns.includes(entry.key));
  return {
    action: "parent-step", group: decided.group, token: result.token, attempt, turn: entry.key,
    item: { item: row.item, text: row.text },
    inputs: st.turns.get(entry.key).inputs.flatMap((key) => outputsOf(st, decided, key)),
    report: deliverablePath(st.run, { key: entry.key, mode: null }),
    work_place: st.plan.ws ?? null,
  };
}

function nextAction(run, hooks = {}) {
  const st = loadRun(run);
  if (!st.started) throw new Refusal(`plan ${st.planId} has not been started: approve it first`);
  checkDriver(st);
  const decided = decide(st);
  if (decided.action === "replan" && decided.recorded === undefined) return recordReplan(st, decided);
  if (decided.action === "parent-step") return reserveParentStep(st, decided);
  if (decided.action !== "dispatch") return publicAction(decided, st);
  const calls = buildCalls(st, decided, true);
  const inserts = decided.turns.filter((entry) => entry.insert !== undefined).map((entry) => entry.insert);
  if (hooks.beforeClaim !== undefined) hooks.beforeClaim();
  const result = claim(st.ledgerFile, {
    kind: "attempt",
    keys: calls.map((entry) => entry.attempt),
    data: { at: Date.now(), harness: st.effective.host.harness, session: currentSession().session, group: decided.group, ...(inserts.length === 0 ? {} : { inserts }) },
    withToken: true,
  });
  if (!result.won && (result.reason === "session" || result.reason === "harness")) {
    throw new Refusal(`the reservation was refused: another ${result.reason === "session" ? "session drives" : "host binds"} this run now; name the run directory in a new start, which runs resume`);
  }
  if (!result.won) return lostClaim(run);
  observeIssued(st, calls);
  observeTreeBefore(st, decided.turns, calls);
  return { action: "dispatch", group: decided.group, token: result.token, calls };
}

function printNext(action) {
  process.stdout.write(`OK next action=${action.action}\n${JSON.stringify(action)}\n`);
}

function opNext(args) {
  const { flags, positional } = parseArguments(args, ["run"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  printNext(nextAction(requireFlag(flags, "run")));
  return 0;
}

function checkShape(input) {
  if (!isObject(input)) throw new UsageError("the record input must be a JSON object");
  const allowed = RECORD_FIELDS[input.kind];
  if (allowed === undefined) throw new UsageError(`kind must be one of ${Object.keys(RECORD_FIELDS).join(", ")}`);
  const text = (name) => { if (!nonempty(input[name])) throw new UsageError(`${input.kind} needs a non-empty ${name}`); };
  if (input.kind !== "answer" && input.kind !== "interrupt" && input.kind !== "halt") text("attempt");
  if (input.kind === "halt") text("evidence");
  if (input.kind === "sent") text("call_id");
  if (input.kind === "cancel") text("token");
  if (input.kind === "response" && input.reply !== undefined && typeof input.reply !== "string") throw new UsageError("response reply must be the reply text, or left out to be read from the child's record");
  if (input.kind === "observation") {
    text("what");
    if (!OBSERVATIONS.includes(input.what)) throw new UsageError(`observation what must be one of ${OBSERVATIONS.join(", ")}`);
    if (input.what === "deny-scan" && !SCAN_VERDICTS.includes(input.verdict)) throw new UsageError(`a deny-scan observation needs a verdict of ${SCAN_VERDICTS.join(", ")}`);
    if (input.what === "time-bound" && !TIME_BOUND_CAUSES.includes(input.cause)) throw new UsageError(`a time-bound observation needs a cause of ${TIME_BOUND_CAUSES.join(" or ")}`);
    if (input.what === "stop-observed" && !STOP_VERDICTS.includes(input.verdict)) throw new UsageError(`a stop-observed observation needs a verdict of ${STOP_VERDICTS.join(" or ")}`);
    if (input.what === "restart-judge") {
      if (!JUDGE_VERDICTS.includes(input.verdict)) throw new UsageError(`a restart-judge observation needs a verdict of ${JUDGE_VERDICTS.join(" or ")}`);
      if (input.verdict === "ALLOW" && !(Number.isInteger(input.seconds) && input.seconds > 0)) throw new UsageError("an ALLOW restart-judge needs seconds: the whole number of seconds on the ALLOW line");
      if (input.verdict === "REFUSED" && input.seconds !== undefined) throw new UsageError("a REFUSED restart-judge takes no seconds");
    }
  }
  if (input.kind === "parent-step") {
    if (input.phase !== "begin" && input.phase !== "end") throw new UsageError("phase must be begin or end");
    if (input.phase === "begin" && (input.status !== undefined || input.gist !== undefined)) throw new UsageError("begin takes no status or gist");
    if (input.phase === "end" && !PARENT_STATUSES.includes(input.status)) throw new UsageError(`status must be ${PARENT_STATUSES.slice(0, -1).join(", ")} or ${PARENT_STATUSES[PARENT_STATUSES.length - 1]}`);
    if (input.gist !== undefined && !nonempty(input.gist)) throw new UsageError("gist must be text");
  }
  if (input.kind === "decision") {
    text("answer");
    if (typeof input.changes_plan !== "boolean") throw new UsageError("changes_plan must be true or false");
  }
  if (input.kind === "judgement") {
    if (typeof input.accept !== "boolean") throw new UsageError("judgement needs accept as true or false");
    text("reason");
  }
  if (input.kind === "answer") {
    text("gate");
    if (input.answer !== "approve" && input.answer !== "reject") throw new UsageError("answer must be approve or reject");
    text("evidence");
  }
}

const sameText = (text) => String(text).replace(/\r\n/g, "\n").trim();

const RESTART_FACTS = ["time-bound", "stop-observed", "restart-judge"];

function recordLaunchRefusal(view, attempt, input, append) {
  const id = input.attempt;
  const earlier = attempt.observations.find((row) => row.what === "launch-refused");
  if (earlier !== undefined) {
    if (earlier.reason === input.reason) return "duplicate ";
    append({ record: "conflict", attempt: id, what: "launch-refused", reason: input.reason });
    return "conflict ";
  }
  if (view.phase === "responded") throw new Refusal(`attempt ${id} already replied: a launch that produced a reply had started`);
  if (view.phase !== "reserved" && view.phase !== "sent") throw new Refusal(`attempt ${id} is ${view.phase}: a refused launch is recorded for an attempt the host never started`);
  if (view.timeBound !== null) throw new Refusal(`attempt ${id} has a time bound on record: it started`);
  append({ record: "observation", attempt: id, what: "launch-refused", reason: input.reason, detail: input.detail });
  return "";
}

function readStopRecord(file) {
  try {
    const found = JSON.parse(fs.readFileSync(file, "utf8"));
    return isObject(found) ? found : null;
  } catch {
    return null;
  }
}

function recordRestartFact(st, view, attempt, input, append) {
  const id = input.attempt;
  if (view.harness !== "cc") throw new Refusal(`attempt ${id} did not run on Claude Code: ${input.what} exists there only, where a stop can be observed`);
  const earlier = attempt.observations.find((row) => row.what === input.what);
  if (earlier !== undefined) {
    const same = input.what === "time-bound" ? earlier.cause === input.cause : earlier.verdict === input.verdict && earlier.seconds === input.seconds;
    if (same) return "duplicate ";
    append({ record: "conflict", attempt: id, what: input.what, ...(input.cause === undefined ? {} : { cause: input.cause }), ...(input.verdict === undefined ? {} : { verdict: input.verdict }) });
    return "conflict ";
  }
  const stem = stemOf(st.run, view);
  const stopped = (view.phase === "sent" && view.timeBound !== null) || (view.phase === "responded" && view.effective === "aborted");
  if (input.what === "time-bound") {
    if (view.phase !== "sent") throw new Refusal(`attempt ${id} is ${view.phase}: a time bound is recorded for a sent attempt`);
    append({ record: "observation", attempt: id, what: "time-bound", cause: input.cause });
    return "";
  }
  if (view.late) throw new Refusal(`attempt ${id} has a late reply on record: the run stops, nothing is observed or judged for it`);
  if (!stopped) {
    if (view.phase === "responded") throw new Refusal(`attempt ${id} has a well-formed reply that classifies the turn: ${input.what} applies to an aborted attempt`);
    throw new Refusal(`attempt ${id} has no time bound or aborted reply on record: ${input.what} applies to a stopped attempt`);
  }
  if (input.what === "stop-observed") {
    const file = `${stem}-stop.json`;
    const found = readStopRecord(file);
    if (input.verdict === "CONFIRMED" && found === null) throw new Refusal(`no stop record at ${file}: run stop_observe.js first, its record is the evidence of a confirmed stop`);
    if (found !== null && found.verdict !== input.verdict) throw new Refusal(`the stop record ${file} says ${found.verdict}, not ${input.verdict}`);
    if (found !== null && input.verdict === "CONFIRMED" && found.cause !== stopCause(view)) throw new Refusal(`the stop record's cause is ${found.cause}; the ledger's is ${stopCause(view)}`);
    append({ record: "observation", attempt: id, what: "stop-observed", verdict: input.verdict });
    return "";
  }
  if (view.stop === null) throw new Refusal(`the stop of attempt ${id} is not observed yet: observe it before the judge`);
  if (view.stop.verdict !== "CONFIRMED") throw new Refusal(`the stop of attempt ${id} was not confirmed: an attempt whose stop is unconfirmed is never run again`);
  if (stopCause(view) === "deadline") throw new Refusal(`attempt ${id} was stopped at its deadline: it never runs again, its step is split instead`);
  if (view.n !== 1) throw new Refusal(`attempt ${id} is a second attempt: a turn runs again once`);
  if (view.needsScan && view.scan === null) throw new Refusal(`attempt ${id} has no deny scan yet: record it before the judge`);
  if (view.scan !== null && view.scan.verdict === "DENIED") throw new Refusal(`the deny scan of attempt ${id} says DENIED: it is not run again`);
  if (input.verdict === "ALLOW" && !fs.existsSync(`${stem}-judge.md`)) throw new Refusal(`no judge record at ${stem}-judge.md: run judge_gate.js and the judge first, its record is the evidence of an ALLOW`);
  append({ record: "observation", attempt: id, what: "restart-judge", verdict: input.verdict, ...(input.seconds === undefined ? {} : { seconds: input.seconds }) });
  return "";
}

function checkRecord(st, attemptId) {
  const after = loadRun(st.run);
  const attempt = after.attempts.get(attemptId);
  if (attempt.observations.some((row) => row.what === "record-reply")) return;
  const found = checkRecordReply(st.run, attempt, after.turns.get(attempt.turn));
  if (found !== null) appendRecord(st.ledgerFile, { record: "observation", attempt: attemptId, what: "record-reply", ...found, by: "code", at: Date.now() });
}

// The status, file and report problems of a response, read from the reply the
// code takes as the child's: its own record when that was read, else the copy.
function validateReply(st, attemptId, view, append) {
  const attempt = loadRun(st.run).attempts.get(attemptId);
  if (attempt.judgement !== undefined || attempt.observations.some((row) => row.what === "report-incomplete")) return;
  const reported = parseReply(replyTextOf(attempt));
  if (reported === null) return;
  const incomplete = reportProblem(st.run, view.turn, reported.status, view.n);
  if (incomplete !== null) {
    append({ record: "observation", attempt: attemptId, what: "report-incomplete", detail: incomplete, by: "code" });
    return;
  }
  if (reported.status === "ok") {
    const problem = deliverableProblem(st.run, view.turn, view.n);
    if (problem !== null && view.turn.role === "closing") {
      append({ record: "judgement", attempt: attemptId, accept: false, by: "code", reason: problem });
      return;
    }
    if (problem !== null) {
      append({ record: "observation", attempt: attemptId, what: "report-incomplete", detail: problem, by: "code" });
      return;
    }
  }
  if (taskReadOf(st.run, attempt, view.turn) === "missing") {
    append({ record: "observation", attempt: attemptId, what: "report-incomplete", detail: `the child's record shows no read of its task file ${taskFileOf(attempt)}, which holds its step and rules`, by: "code" });
  }
}

function publicName(st, decided) {
  return readRequestOf(st, decided) === null ? decided.action : "read";
}

function reply(kind, attempt, extra, st) {
  const after = loadRun(st.run);
  const next = publicName(after, decide(after));
  return `OK record kind=${kind} ${attempt === null ? "" : `attempt=${attempt} `}${extra}next=${next}\n`;
}

// The child's reply for a response the parent gave no text for: the child's
// own record, when it was found and ends in a finished reply. What the host
// itself said of an end (Pi's [subagent] lines) is never in the record, so a
// last message with no status line is no proof of an end on Pi.
function replyFromRecord(st, attempt) {
  if (attempt.response !== undefined) return attempt.response.reply;
  if (attempt.late !== undefined) return attempt.late.reply;
  const id = attempt.id;
  const turn = st.turns.get(attempt.turn);
  const source = recordSource(st.run, attempt, turn);
  const copy = (why) => new Refusal(`attempt ${id}: the child's record gives no reply (${why}): record the response with the reply text as given, the host's [subagent] lines included`);
  if (source === null) throw copy("no child-session observation is recorded for it yet");
  if (source.none !== undefined) throw copy(source.none);
  const read = readRecordReply(source);
  if (read.none !== undefined) throw copy(read.none);
  if (!read.reply.clean) throw copy("its last message is not a finished reply");
  if (attempt.claim.data.harness === "pi" && parseReply(read.reply.text) === null) throw copy("its last message has no status line, so it does not show the host ended the child");
  return read.reply.text;
}

function opRecord(args) {
  const { flags, positional } = parseArguments(args, ["run", "input"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const given = readJsonFile(requireFlag(flags, "input"), "record input");
  const batch = Array.isArray(given);
  const facts = batch ? given : [given];
  if (batch && facts.length === 0) throw new UsageError("the record input is an empty array");
  facts.forEach((fact, index) => {
    try {
      checkShape(fact);
    } catch (error) {
      if (batch && error instanceof UsageError) throw new UsageError(`input[${index}]: ${error.message}`);
      throw error;
    }
  });
  const run = requireFlag(flags, "run");
  const lines = [];
  for (const [index, fact] of facts.entries()) {
    const st = loadRun(run);
    if (st.started) checkDriver(st);
    try {
      lines.push(applyFact(st, fact));
    } catch (error) {
      if (!batch || !(error instanceof Refusal || error instanceof UsageError)) throw error;
      process.stdout.write(lines.join(""));
      const left = `input[${index}] (${fact.kind}${typeof fact.attempt === "string" ? ` ${fact.attempt}` : ""}) was refused`;
      const kept = index === 0 ? "nothing was appended" : `input[0..${index - 1}] were appended`;
      throw new (error instanceof UsageError ? UsageError : Refusal)(`${left}, ${kept}: ${error.message}`);
    }
  }
  process.stdout.write(lines.join(""));
  if (facts.some((fact) => fact.kind === "decision")) return 0;
  const after = loadRun(run);
  if (!after.started) return 0;
  printNext(nextAction(run));
  return 0;
}

function applyFact(st, input) {
  const now = Date.now();
  const append = (row) => appendRecord(st.ledgerFile, { ...row, at: now });
  if (input.kind === "interrupt") {
    if (!st.started) throw new Refusal(`plan ${st.planId} has not been started: there is nothing to interrupt`);
    if (st.interrupted !== null) return reply("interrupt", null, "duplicate ", st);
    const now = decide(st).action;
    if (st.replanned !== null || now === "replan") throw new Refusal("the run re-plans for another cause: its remaining work belongs to the next plan");
    if (now === "done") throw new Refusal("the run has ended: no remaining step is left to change");
    if (now === "stop") throw new Refusal("the run has stopped: nothing of it runs again");
    append({ record: "interrupt", evidence: input.evidence });
    return reply("interrupt", null, "", st);
  }
  if (input.kind === "halt") {
    if (!st.started) throw new Refusal(`plan ${st.planId} has not been started: there is nothing to stop`);
    if (st.halted !== null) return reply("halt", null, "duplicate ", st);
    const now = decide(st).action;
    if (st.replanned !== null || now === "replan") throw new Refusal("the run re-plans for another cause: its remaining work belongs to the next plan");
    if (now === "done") throw new Refusal("the run has ended: there is nothing left to stop");
    if (now === "stop") throw new Refusal("the run has stopped: nothing of it runs again");
    append({ record: "halt", evidence: input.evidence });
    return reply("halt", null, "", st);
  }
  if (st.replanned !== null && ["answer", "decision", "judgement"].includes(input.kind)) {
    throw new Refusal(`the run was re-planned: its remaining work, ${REMAINING_FILE} included, belongs to the next plan`);
  }
  if (input.kind === "answer") {
    const ranged = input.gate === UNTIL_GATE;
    const gate = ranged ? { until: untilOf(st), target: null } : st.plan.gates.find((entry) => gateId(entry) === input.gate);
    if (gate === undefined) throw new Refusal(`the plan has no gate ${input.gate}`);
    const existing = st.answers.get(input.gate);
    if (existing !== undefined) {
      if (existing.answer === input.answer) return reply("answer", null, "duplicate ", st);
      throw new Refusal(`the gate on turn ${input.gate} was already answered ${existing.answer}`);
    }
    const decided = decide(st);
    if (ranged) {
      if (decided.untilGate === null) throw new Refusal("the range this run was approved for is not finished, or was released: there is nothing to answer");
    } else if (gate.target !== null && !decided.completeKeys.has(gate.target)) {
      const said = humanDecisionsOf(st, gate.target).map(sameText);
      if (input.answer !== "approve" || !said.includes(sameText(input.evidence))) {
        throw new Refusal(`turn ${gate.target} is not accepted yet, so its gate cannot be answered; only an approval whose evidence is the person's own answer to that turn's question, word for word, is taken before`);
      }
    }
    append({ record: "answer", gate: input.gate, answer: input.answer, evidence: input.evidence });
    return reply("answer", null, "", st);
  }
  const attempt = st.attempts.get(input.attempt);
  if (attempt === undefined) throw new Refusal(`the history holds no attempt ${input.attempt}`);
  const view = viewOf(st, attempt, now);
  const parentAttempt = view.turn.mode === null;
  if (input.kind === "parent-step" && !parentAttempt) throw new Refusal(`attempt ${input.attempt} is not a parent step: parent-step records belong to a step the parent does itself`);
  if (parentAttempt && !["parent-step", "cancel", "abandon"].includes(input.kind)) {
    throw new Refusal(`attempt ${input.attempt} is a parent step: record its begin and end with parent-step`);
  }
  if (input.kind === "parent-step") {
    if (input.phase === "begin") {
      if (view.phase === "cancelled" || view.phase === "abandoned") throw new Refusal(`attempt ${input.attempt} was ${view.phase}: it cannot begin`);
      if (attempt.sent !== undefined) return reply("parent-step", input.attempt, "duplicate ", st);
      append({ record: "sent", attempt: input.attempt, call_id: "parent" });
      observeTreeBefore(st, [{ key: view.turn.key, n: view.n, mode: null }], [{ attempt: input.attempt, mode: null }]);
      return reply("parent-step", input.attempt, "", st);
    }
    if (attempt.sent === undefined) throw new Refusal(`attempt ${input.attempt} was never begun: record its begin before its end`);
    const planned = deliverablePath(st.run, view.turn);
    const written = fs.existsSync(planned) && fs.statSync(planned).size > 0;
    if (input.status === "ok" && !written) throw new Refusal(`the report of parent step ${input.attempt} does not exist or is empty: write ${planned} first`);
    const answered = `${input.gist ?? "parent step"}\nstatus: ${input.status}; file: ${written ? planned : "-"}`;
    if (attempt.response !== undefined) {
      if (canonical(attempt.response.reply) === canonical(answered)) return reply("parent-step", input.attempt, "duplicate ", st);
      append({ record: "conflict", attempt: input.attempt, what: "response", reply: answered });
      return reply("parent-step", input.attempt, "conflict ", st);
    }
    append({ record: "response", attempt: input.attempt, reply: answered });
    observeTreeAfter(st, input.attempt);
    return reply("parent-step", input.attempt, "", st);
  }
  if (input.kind === "sent") {
    if (view.phase === "cancelled" || view.phase === "abandoned" || view.phase === "refused") throw new Refusal(`attempt ${input.attempt} was ${view.phase}: it cannot be sent`);
    if (attempt.sent !== undefined) {
      if (attempt.sent.call_id === input.call_id) return reply("sent", input.attempt, "duplicate ", st);
      throw new Refusal(`attempt ${input.attempt} was already sent as ${attempt.sent.call_id}`);
    }
    append({ record: "sent", attempt: input.attempt, call_id: input.call_id });
    return reply("sent", input.attempt, "", st);
  }
  if (input.kind === "cancel") {
    if (attempt.cancelled !== undefined) return reply("cancel", input.attempt, "duplicate ", st);
    if (attempt.abandoned !== undefined) throw new Refusal(`attempt ${input.attempt} was abandoned: whether it was sent is unknown, so it is never cancelled and reserved again`);
    if (view.phase === "refused") throw new Refusal(`attempt ${input.attempt} was refused at launch: it is recorded as refused, never cancelled`);
    if (attempt.sent !== undefined) throw new Refusal(`attempt ${input.attempt} was already sent: a sent attempt cannot be cancelled`);
    if (!holdsToken(st.replayed, "attempt", input.attempt, input.token)) throw new Refusal(`the token does not match the reservation of attempt ${input.attempt}`);
    append({ record: "cancel", attempt: input.attempt });
    return reply("cancel", input.attempt, "", st);
  }
  if (input.kind === "abandon") {
    if (attempt.abandoned !== undefined) return reply("abandon", input.attempt, "duplicate ", st);
    if (view.phase === "cancelled" || view.phase === "responded" || view.phase === "refused") throw new Refusal(`attempt ${input.attempt} is ${view.phase}: it cannot be abandoned`);
    append({ record: "abandon", attempt: input.attempt });
    return reply("abandon", input.attempt, "", st);
  }
  if (input.kind === "response") {
    if (attempt.sent === undefined) throw new Refusal(`attempt ${input.attempt} was never recorded as sent: record the send before its response`);
    if (view.phase === "cancelled" || view.phase === "abandoned" || view.phase === "refused") throw new Refusal(`attempt ${input.attempt} was ${view.phase}: a response cannot be recorded for it`);
    const text = input.reply === undefined ? replyFromRecord(st, attempt) : input.reply;
    if (attempt.response !== undefined) {
      if (canonical(attempt.response.reply) === canonical(text)) return reply("response", input.attempt, "duplicate ", st);
      append({ record: "conflict", attempt: input.attempt, what: "response", reply: text });
      return reply("response", input.attempt, "conflict ", st);
    }
    if (view.stop !== null) {
      if (attempt.late === undefined) {
        append({ record: "response", attempt: input.attempt, reply: text });
        return reply("response", input.attempt, "late ", st);
      }
      if (canonical(attempt.late.reply) === canonical(text)) return reply("response", input.attempt, "duplicate ", st);
      append({ record: "conflict", attempt: input.attempt, what: "response", reply: text });
      return reply("response", input.attempt, "conflict ", st);
    }
    append({ record: "response", attempt: input.attempt, reply: text });
    checkRecord(st, input.attempt);
    observeTreeAfter(st, input.attempt);
    validateReply(st, input.attempt, view, append);
    return reply("response", input.attempt, "", st);
  }
  if (input.kind === "observation") {
    const stoppedAttempt = view.phase === "sent" && view.timeBound !== null;
    if (input.what === "launch-refused") return reply("observation", input.attempt, recordLaunchRefusal(view, attempt, input, append), st);
    if (RESTART_FACTS.includes(input.what)) {
      if (attempt.sent === undefined) throw new Refusal(`attempt ${input.attempt} was never recorded as sent: ${input.what} needs a sent attempt`);
      return reply("observation", input.attempt, recordRestartFact(st, view, attempt, input, append), st);
    }
    if (input.what === "deny-scan") {
      if (view.phase !== "responded" && !stoppedAttempt) throw new Refusal(`attempt ${input.attempt} has no response yet: a deny scan reads a finished attempt`);
      if (stoppedAttempt && view.stop === null) throw new Refusal(`attempt ${input.attempt} was stopped and its stop is not observed yet: record the stop observation before its deny scan`);
      const earlier = attempt.observations.find((row) => row.what === "deny-scan");
      if (earlier !== undefined) {
        if (earlier.verdict === input.verdict) return reply("observation", input.attempt, "duplicate ", st);
        append({ record: "conflict", attempt: input.attempt, what: "deny-scan", verdict: input.verdict });
        return reply("observation", input.attempt, "conflict ", st);
      }
    }
    if (input.what === "child-session") {
      const earlier = attempt.observations.find((row) => row.what === "child-session");
      if (earlier !== undefined && earlier.path === input.path) return reply("observation", input.attempt, "duplicate ", st);
    }
    const row = { record: "observation", attempt: input.attempt, what: input.what };
    if (input.what === "deny-scan") row.verdict = input.verdict;
    if (input.what === "child-session") row.path = input.path;
    append(row);
    if (input.what === "child-session") {
      checkRecord(st, input.attempt);
      const fresh = loadRun(st.run).attempts.get(input.attempt);
      if (fresh.response !== undefined) validateReply(st, input.attempt, view, append);
    }
    return reply("observation", input.attempt, "", st);
  }
  if (input.kind === "decision") {
    const via = st.plan.decider === "llm" ? deciderStopOf(decide(st).views, view) : null;
    if (st.plan.decider === "llm" && via === null) {
      const asked = view.turn.kind === "decision-turn" ? ` The person's answer belongs to the attempt that was asked, ${view.turn.parent}, not to the decision turn.` : "";
      throw new Refusal(`the run was launched with --decider=llm: a decision turn answers the Decision request of attempt ${input.attempt}, not the parent, unless that turn returned needs-human.${asked}`);
    }
    if (view.decision !== null) {
      const given = view.decision;
      if (given.by === "human" && given.answer === input.answer && given.option === input.option && given.changes_plan === input.changes_plan) return reply("decision", input.attempt, "duplicate ", st);
      throw new Refusal(`the decision of attempt ${input.attempt} was already answered`);
    }
    const kind = askKindOfView(view);
    const stop = kind === "reported" || kind === "host-end";
    const asked = stop ? questionOf(st, view, { kind, via }) : decisionRequestOf(st.run, view);
    const workState = asked.workState;
    const decider = via === null ? null : stop ? asked.decider : questionOf(st, view, { kind: "decision", via }).decider;
    if (workState === null) throw new Refusal(`attempt ${input.attempt} has no readable Work state in its Decision request`);
    const file = decisionFile(st.run, view);
    fs.writeFileSync(file, [
      `# Decision for attempt ${input.attempt}`, "", "## Request", asked.request, ...(decider === null ? [] : ["", decider]), "", "## Answer", input.answer, "",
      `Option: ${input.option}`, `Changes the remaining steps: ${input.changes_plan ? "yes" : "no"}`, `Work state: ${workState}`, "",
    ].join("\n"));
    append({ record: "decision", attempt: input.attempt, answer: input.answer, option: input.option, changes_plan: input.changes_plan, work_state: workState, by: "human", file: file.split(path.sep).join("/") });
    return reply("decision", input.attempt, "", st);
  }
  if (view.judgement !== null) {
    if (view.judgement.by === "parent" && view.judgement.accept === input.accept) return reply("judgement", input.attempt, "duplicate ", st);
    throw new Refusal(`attempt ${input.attempt} was already judged ${view.judgement.accept ? "accepted" : "rejected"}: a different judgement is not recorded`);
  }
  if (!awaitingJudgement(view)) {
    if (awaitingScan(view)) throw new Refusal(`attempt ${input.attempt} has no deny scan yet: record the scan observation before the judgement`);
    throw new Refusal(`attempt ${input.attempt} is not awaiting a judgement`);
  }
  append({ record: "judgement", attempt: input.attempt, accept: input.accept, by: "parent", reason: input.reason });
  return reply("judgement", input.attempt, "", st);
}

// The write-back state of a run's task, from writeback_ops.js (loaded here, not at require time).
function writebackToken(run) {
  const found = require("./writeback_ops");
  return typeof found.writebackOf === "function" ? ` writeback=${found.writebackOf(run).writeback}` : "";
}

const timeOf = (ms) => (typeof ms === "number" ? new Date(ms).toISOString() : "an unknown time");

function rebindLines(st) {
  const lines = [];
  let before = { harness: st.plan.host.harness, selections: st.plan.selections };
  for (const body of st.replayed.rebinds ?? []) {
    const moves = Object.keys(body.selections).filter((name) => before.selections[name] !== undefined).map((name) => `selection ${name}: ${before.selections[name].model} -> ${body.selections[name].model}`);
    lines.push(`- ${timeOf(body.at)}, session ${body.session ?? "unknown"}: ${before.harness} -> ${body.host.harness}${moves.length === 0 ? "" : `; ${moves.join("; ")}`}`);
    before = { harness: body.host.harness, selections: body.selections };
  }
  return lines.length === 0 ? [] : ["", "Rebinds (the host the run moved to, and the model each selection moved to):", ...lines];
}

function scopeLines(st, decided) {
  const asked = st.startData === null ? null : st.startData.until;
  if (!Number.isInteger(asked)) return [];
  const until = untilOf(st);
  if (until === null) return ["", `Scope: approved through step ${asked}; the person released the rest.`];
  const outside = outOfScopeOf(st, decided).map((entry) => `${entry.item}: ${entry.title}`);
  const state = decided.untilGate === null ? "the steps after it have not started" : "the person is asked whether to go on";
  return ["", `Scope: approved through step ${until} only, and not released; ${state}.${outside.length === 0 ? "" : ` Outside the range: ${outside.join("; ")}`}`];
}

function unfinishedLines(st) {
  const open = unfinished(st);
  if (open.length === 0) return [];
  return ["", "Attempts not known to have ended (a continuation of this run needs the person's approval):", ...open.map((entry) => `- ${entry.attempt}, call ${entry.call_id ?? "not sent"}: ${entry.why}${entry.expires === undefined ? "" : `; its reservation expires ${timeOf(entry.expires)}`}`)];
}

function opReport(args) {
  const { flags, positional } = parseArguments(args, ["run"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const st = loadRun(requireFlag(flags, "run"));
  const turns = st.plan.turns.length;
  if (!st.started) {
    process.stdout.write(`OK report state=not-started turns=${turns} complete=0 next=none${writebackToken(st.run)}\n`);
    return 0;
  }
  const decided = decide(st);
  const state = decided.action === "done" ? "ended" : decided.action === "stop" ? "stopped" : decided.action === "replan" ? "replan" : "waiting";
  const lines = [`OK report state=${state} turns=${turns} complete=${decided.completeKeys.size - decided.skipped.size}${decided.skipped.size > 0 ? ` skipped=${decided.skipped.size}` : ""} next=${publicName(st, decided)}${writebackToken(st.run)}`];
  if (st.replanned !== null) lines.push(`Re-planned: remaining turns ${st.replanned.data.remaining.open.map((entry) => entry.turn).join(", ") || "none"}; continue from ${st.run.split(path.sep).join("/")}`);
  lines.push("| Turn | Mode | State | Attempt | Child said | Code decided | Parent judged |", "| --- | --- | --- | --- | --- | --- | --- |");
  const every = [...st.turns.values()].sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  for (const turn of every) {
    const views = decided.views.filter((view) => view.turn.key === turn.key);
    if (views.length === 0 && decided.skipped.has(turn.key)) {
      lines.push(`| ${turn.key} | ${turn.mode ?? "parent"} | skipped | - | - | - | - |`);
      continue;
    }
    if (views.length === 0) {
      lines.push(`| ${turn.key} | ${turn.mode ?? "parent"} | not started | - | - | - | - |`);
      continue;
    }
    for (const view of views) {
      const reported = view.reported === null ? (view.phase === "responded" ? "none" : "-") : view.reported.status;
      const judged = view.judgement === null ? "-" : view.judgement.accept ? "accepted" : "rejected";
      const closed = (view.judgement !== null && view.judgement.accept) || (turn.mode === null && view.effective === "ok");
      const rank = closed ? "complete" : view.phase;
      lines.push(`| ${turn.key} | ${turn.mode ?? "parent"} | ${rank} | ${view.id} | reported=${reported} | effective=${view.effective ?? "-"} | judged=${judged} |`);
    }
  }
  const parentViews = decided.views.filter((view) => view.turn.mode === null && view.phase === "responded");
  if (parentViews.length > 0) {
    lines.push("", "Parent steps:");
    for (const view of parentViews) {
      const tree = changedFilesOf(st, view);
      const changed = tree.changed === undefined
        ? `changed files not observed (${tree.note})`
        : tree.changed.files.length === 0 ? "changed no file"
          : `changed ${tree.changed.files.map((entry) => `${entry.path} (${entry.change})`).join(", ")}${tree.changed.omitted > 0 ? ` and ${tree.changed.omitted} more` : ""}`;
      lines.push(`- ${view.id} ${view.effective}: ${changed}; report ${view.reported === null ? "-" : view.reported.file}`);
    }
  }
  const drifted = decided.views.filter((view) => view.prompt === "mismatch").map((view) => view.id);
  if (drifted.length > 0) lines.push("", `Prompt sent differs from the one next returned: ${drifted.join(", ")} (the child\x27s record shows another first message)`);
  const steered = decided.views.filter((view) => view.steered).map((view) => view.id);
  if (steered.length > 0) lines.push("", `Steered (the host accepted a steer, so the reply may stop short of the work): ${steered.join(", ")}`);
  const differing = decided.views.filter((view) => view.record === "mismatch").map((view) => view.id);
  if (differing.length > 0) lines.push("", `The child's own record differs from the parent's copy of the reply (the record was read for the status): ${differing.join(", ")}`);
  const { driver, driverAt } = st.replayed;
  lines.push("", driver === null ? "Driven by a session that was not identified" : `Driven by session ${driver}${driverAt === null ? "" : ` since ${timeOf(driverAt)}`}`);
  lines.push(...scopeLines(st, decided), ...rebindLines(st), ...unfinishedLines(st));
  const waiting = waitingOf(st, decided);
  if (waiting.length > 0) lines.push("", "Waiting for a person's answer:", ...waiting.flatMap((block) => ["", block]));
  lines.push("", "Cost (counted from the ledger and the child records; nothing is estimated):", ...costLines(costOf(st, decided)));
  process.stdout.write(`${lines.join("\n")}\n`);
  return 0;
}

module.exports = { buildCalls, readJsonFile, nextAction, opNext, opRecord, opReport };
