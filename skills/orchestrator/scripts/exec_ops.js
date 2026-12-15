"use strict";

const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { appendRecord, canonical, claim, holdsToken } = require("./run_state");
const { IN_MEMORY, JUDGE_VERDICTS, OBSERVATIONS, PARENT_STATUSES, REFUSAL_REASONS, SCAN_VERDICTS, STOP_VERDICTS, TIME_BOUND_CAUSES, awaitingJudgement, changedFilesOf, checkRecordReply, describe, editsTree, lastReplyOf, treeFile, awaitingScan, carriedGate, decide, gateId, decisionFile, decisionRequestOf, deliverableProblem, loadRun, materialOf, outputsOf, parseReply, remainingOf, renderRemaining, reportProblem, stemOf, stopCause, viewOf } = require("./exec_state");
const { deliverablePath, deriveCall, deriveInsertedCall } = require("./turn_call");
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
  "parent-step": ["kind", "attempt", "phase", "status", "gist"],
};

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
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
    return { action: "deny-scan", attempts: action.attempts.map((view) => ({ ...describeView(view), call_id: view.attempt.sent.call_id })) };
  }
  if (action.action === "judge") {
    return { action: "judge", attempts: action.attempts.map((view) => ({ ...describeView(view), material: materialOf(st, view) })) };
  }
  if (action.action === "stop-observe") {
    return {
      action: "stop-observe",
      attempts: action.attempts.map((view) => ({
        ...describeView(view), stem: stemOf(st.run, view), cause: stopCause(view), task_stop: view.phase === "responded" ? "completed" : "call",
        desc: describe(st.run, view.id, view.turn.mode), deadline: sentDeadline(st, view),
      })),
    };
  }
  if (action.action === "restart-judge") {
    return { action: "restart-judge", attempts: action.attempts.map((view) => ({ ...describeView(view), stem: stemOf(st.run, view), deliverable: deliverablePath(st.run, view.turn, view.n) })) };
  }
  if (action.action === "decision-question") {
    const asked = decisionRequestOf(st.run, action.view);
    return {
      action: "decision-question", attempt: action.view.id, turn: action.view.turn.key, deliverable: deliverablePath(st.run, action.view.turn, action.view.n),
      request: asked.request, work_state: asked.workState,
    };
  }
  if (action.action === "gate-question") {
    const carried = carriedGate(st, action.gate);
    return {
      action: "gate-question", gate: { ...action.gate, id: gateId(action.gate), ...(carried === null ? {} : { carried }) },
      deliverable: action.gate.target === null ? null : outputsOf(st, action, action.gate.target)[0],
    };
  }
  if (action.action === "stop") return { action: "stop", causes: action.causes };
  if (action.action === "replan") return replanAction(st, action.recorded);
  return { action: action.action };
}

const REMAINING_FILE = "remaining.md";

function replanAction(st, row) {
  const file = path.join(st.run, REMAINING_FILE);
  if (!fs.existsSync(file)) fs.writeFileSync(file, renderRemaining(st.run, row.data.remaining, row.data.auto));
  return { action: "replan", continues: st.run.split(path.sep).join("/"), cause: row.data.cause, auto: row.data.auto, remaining: row.data.remaining, remaining_file: file.split(path.sep).join("/") };
}

function recordReplan(st, decided) {
  const limit = st.plan.auto ?? 0;
  const used = (st.plan.continues ?? null) === null ? 0 : st.plan.continues.used;
  const auto = { limit, used, granted: used < limit && decided.cause.stale_plan === undefined };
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

function buildCalls(st, decided, write) {
  return decided.turns.filter((entry) => entry.mode !== null).map((entry) => {
    const again = entry.restart ?? entry.relaunch;
    const def = entry.insert ?? (again === undefined ? undefined : st.turns.get(entry.key));
    const planned = def === undefined || def.kind === "planned";
    const attempt = `${entry.key}#${entry.n}`;
    const description = describe(st.run, attempt, entry.mode);
    const origin = st.plan.turns.find((turn) => turn.key === (planned ? entry.key : def.origin));
    if (write && entry.write !== undefined && entry.write !== null) fs.writeFileSync(entry.write.path, entry.write.text);
    const lastReply = def !== undefined && def.kind === "decision-rerun" ? lastReplyOf(st, def.asker, write) : null;
    const approvals = st.plan.gates.filter((gate) => gate.holds.includes(origin.key)).map((gate) => (gate.target === null ? null : outputsOf(st, decided, gate.target)[0]));
    const args = planned
      ? deriveCall({ run: st.run, plan: st.planId, turn: entry.key, description, inputs: st.turns.get(entry.key).inputs.flatMap((key) => outputsOf(st, decided, key)), attempt: entry.n, approvals })
      : deriveInsertedCall({ run: st.run, plan: st.planId, insert: def, description, lastReply, attempt: entry.n, approvals });
    return {
      attempt, turn: entry.key, mode: entry.mode, kind: planned ? "planned" : def.kind, deliverable: deliverablePath(st.run, { key: entry.key, mode: entry.mode }, entry.n), last_reply: lastReply, args,
      deadline: entry.restart === undefined ? origin.deadline : entry.restart.seconds,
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
  const result = claim(st.ledgerFile, { kind: "attempt", keys: [attempt], data: { at: Date.now(), harness: "parent", group: decided.group }, withToken: true });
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
    data: { at: Date.now(), harness: st.plan.host.harness, group: decided.group, ...(inserts.length === 0 ? {} : { inserts }) },
    withToken: true,
  });
  if (!result.won) return lostClaim(run);
  observeTreeBefore(st, decided.turns, calls);
  return { action: "dispatch", group: decided.group, token: result.token, calls };
}

function opNext(args) {
  const { flags, positional } = parseArguments(args, ["run"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const action = nextAction(requireFlag(flags, "run"));
  process.stdout.write(`OK next action=${action.action}\n${JSON.stringify(action)}\n`);
  return 0;
}

function checkShape(input) {
  if (!isObject(input)) throw new UsageError("the record input must be a JSON object");
  const allowed = RECORD_FIELDS[input.kind];
  if (allowed === undefined) throw new UsageError(`kind must be one of ${Object.keys(RECORD_FIELDS).join(", ")}`);
  for (const name of Object.keys(input)) {
    if (!allowed.includes(name)) throw new UsageError(`${input.kind} has an unknown field "${name}"`);
  }
  const text = (name) => { if (!nonempty(input[name])) throw new UsageError(`${input.kind} needs a non-empty ${name}`); };
  if (input.kind !== "answer" && input.kind !== "interrupt") text("attempt");
  if (input.kind === "interrupt") text("evidence");
  if (input.kind === "sent") text("call_id");
  if (input.kind === "cancel") text("token");
  if (input.kind === "response" && typeof input.reply !== "string") throw new UsageError("response needs the reply text");
  if (input.kind === "observation") {
    text("what");
    if (!OBSERVATIONS.includes(input.what)) throw new UsageError(`observation what must be one of ${OBSERVATIONS.join(", ")}`);
    const takes = { "deny-scan": ["verdict"], "child-session": ["path"], "time-bound": ["cause"], "stop-observed": ["verdict"], "restart-judge": ["verdict", "seconds"], "launch-refused": ["reason", "detail"], "steer-accepted": [] }[input.what];
    for (const name of ["verdict", "path", "cause", "seconds", "reason", "detail"]) {
      if (input[name] !== undefined && !takes.includes(name)) throw new UsageError(`${input.what} takes no ${name}`);
    }
    if (input.what === "deny-scan" && !SCAN_VERDICTS.includes(input.verdict)) throw new UsageError(`a deny-scan observation needs a verdict of ${SCAN_VERDICTS.join(", ")}`);
    if (input.what === "child-session" && !(input.path === IN_MEMORY || (nonempty(input.path) && path.isAbsolute(input.path)))) {
      throw new UsageError(`a child-session observation needs path: the absolute path of the child's session file, or ${IN_MEMORY} for a session held in memory`);
    }
    if (input.what === "launch-refused") {
      if (!REFUSAL_REASONS.includes(input.reason)) throw new UsageError(`a launch-refused observation needs a reason of ${REFUSAL_REASONS.join(", ")}`);
      if (!nonempty(input.detail)) throw new UsageError("a launch-refused observation needs a non-empty detail: the host's reason in its own words");
    }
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
    if (input.option !== "listed" && input.option !== "unlisted") throw new UsageError("option must be listed or unlisted");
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
    if (view.phase === "responded") throw new Refusal(`attempt ${id} already replied: its reply classifies the turn, a time bound no longer applies`);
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

function reply(kind, attempt, extra, st) {
  const after = loadRun(st.run);
  const next = decide(after).action;
  process.stdout.write(`OK record kind=${kind} ${attempt === null ? "" : `attempt=${attempt} `}${extra}next=${next}\n`);
  return 0;
}

function opRecord(args) {
  const { flags, positional } = parseArguments(args, ["run", "input"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const input = readJsonFile(requireFlag(flags, "input"), "record input");
  checkShape(input);
  const st = loadRun(requireFlag(flags, "run"));
  const now = Date.now();
  const append = (row) => appendRecord(st.ledgerFile, { ...row, at: now });
  if (input.kind === "interrupt") {
    if (!st.started) throw new Refusal(`plan ${st.planId} has not been started: there is nothing to interrupt`);
    if (st.interrupted !== null) return reply("interrupt", null, "duplicate ", st);
    if (st.replanned !== null) throw new Refusal(`the run was re-planned already: its remaining work belongs to the next plan`);
    if (decide(st).action === "done") throw new Refusal("the run has ended: no remaining step is left to change");
    append({ record: "interrupt", evidence: input.evidence });
    return reply("interrupt", null, "", st);
  }
  if (st.replanned !== null && ["answer", "decision", "judgement"].includes(input.kind)) {
    throw new Refusal(`the run was re-planned: its remaining work, ${REMAINING_FILE} included, belongs to the next plan`);
  }
  if (input.kind === "answer") {
    const gate = st.plan.gates.find((entry) => gateId(entry) === input.gate);
    if (gate === undefined) throw new Refusal(`the plan has no gate ${input.gate}`);
    const existing = st.answers.get(input.gate);
    if (existing !== undefined) {
      if (existing.answer === input.answer) return reply("answer", null, "duplicate ", st);
      throw new Refusal(`the gate on turn ${input.gate} was already answered ${existing.answer}`);
    }
    const decided = decide(st);
    if (gate.target !== null && !decided.completeKeys.has(gate.target)) throw new Refusal(`turn ${gate.target} is not accepted yet, so its gate cannot be answered`);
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
    if (attempt.response !== undefined) {
      if (canonical(attempt.response.reply) === canonical(input.reply)) return reply("response", input.attempt, "duplicate ", st);
      append({ record: "conflict", attempt: input.attempt, what: "response", reply: input.reply });
      return reply("response", input.attempt, "conflict ", st);
    }
    if (view.stop !== null) {
      if (attempt.late === undefined) {
        append({ record: "response", attempt: input.attempt, reply: input.reply });
        return reply("response", input.attempt, "late ", st);
      }
      if (canonical(attempt.late.reply) === canonical(input.reply)) return reply("response", input.attempt, "duplicate ", st);
      append({ record: "conflict", attempt: input.attempt, what: "response", reply: input.reply });
      return reply("response", input.attempt, "conflict ", st);
    }
    append({ record: "response", attempt: input.attempt, reply: input.reply });
    checkRecord(st, input.attempt);
    observeTreeAfter(st, input.attempt);
    const reported = parseReply(input.reply);
    if (reported !== null) {
      const incomplete = reportProblem(st.run, view.turn, reported.status, view.n);
      if (incomplete !== null) append({ record: "observation", attempt: input.attempt, what: "report-incomplete", detail: incomplete, by: "code" });
      else if (reported.status === "ok") {
        const problem = deliverableProblem(st.run, view.turn, view.n);
        if (problem !== null && view.turn.role === "closing") append({ record: "judgement", attempt: input.attempt, accept: false, by: "code", reason: problem });
        else if (problem !== null) append({ record: "observation", attempt: input.attempt, what: "report-incomplete", detail: problem, by: "code" });
      }
    }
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
    } else if (attempt.sent === undefined) {
      throw new Refusal(`attempt ${input.attempt} was never recorded as sent: ${input.what} needs a sent attempt`);
    }
    if (input.what === "child-session") {
      if (view.harness !== "pi") throw new Refusal(`attempt ${input.attempt} ran on Claude Code, where the code finds its transcript by the attempt description: record no child-session for it`);
      const earlier = attempt.observations.find((row) => row.what === "child-session");
      if (earlier !== undefined) {
        if (earlier.path === input.path) return reply("observation", input.attempt, "duplicate ", st);
        append({ record: "conflict", attempt: input.attempt, what: "child-session", path: input.path });
        return reply("observation", input.attempt, "conflict ", st);
      }
    }
    const row = { record: "observation", attempt: input.attempt, what: input.what };
    if (input.what === "deny-scan") row.verdict = input.verdict;
    if (input.what === "child-session") row.path = input.path;
    append(row);
    if (input.what === "child-session") checkRecord(st, input.attempt);
    return reply("observation", input.attempt, "", st);
  }
  if (input.kind === "decision") {
    if (st.plan.decider === "llm") throw new Refusal(`the run was launched with --decider=llm: a decision turn answers the Decision request of attempt ${input.attempt}, not the parent`);
    if (view.phase !== "responded" || view.reported === null || view.reported.status !== "needs-decision" || view.effective === "needs-human") {
      throw new Refusal(`attempt ${input.attempt} did not ask a decision`);
    }
    if (view.decision !== null) {
      const given = view.decision;
      if (given.by === "human" && given.answer === input.answer && given.option === input.option && given.changes_plan === input.changes_plan) return reply("decision", input.attempt, "duplicate ", st);
      throw new Refusal(`the decision of attempt ${input.attempt} was already answered`);
    }
    const asked = decisionRequestOf(st.run, view);
    if (asked.workState === null) throw new Refusal(`attempt ${input.attempt} has no readable Work state in its Decision request`);
    const file = decisionFile(st.run, view);
    fs.writeFileSync(file, [
      `# Decision for attempt ${input.attempt}`, "", "## Request", asked.request, "", "## Answer", input.answer, "",
      `Option: ${input.option}`, `Changes the remaining steps: ${input.changes_plan ? "yes" : "no"}`, `Work state: ${asked.workState}`, "",
    ].join("\n"));
    append({ record: "decision", attempt: input.attempt, answer: input.answer, option: input.option, changes_plan: input.changes_plan, work_state: asked.workState, by: "human", file: file.split(path.sep).join("/") });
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

function opReport(args) {
  const { flags, positional } = parseArguments(args, ["run"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const st = loadRun(requireFlag(flags, "run"));
  const turns = st.plan.turns.length;
  if (!st.started) {
    process.stdout.write(`OK report state=not-started turns=${turns} complete=0 next=none\n`);
    return 0;
  }
  const decided = decide(st);
  const state = decided.action === "done" ? "ended" : decided.action === "stop" ? "stopped" : decided.action === "replan" ? "replan" : "waiting";
  const lines = [`OK report state=${state} turns=${turns} complete=${decided.completeKeys.size} next=${decided.action}`];
  if (st.replanned !== null) lines.push(`Re-planned: remaining turns ${st.replanned.data.remaining.open.map((entry) => entry.turn).join(", ") || "none"}; continue from ${st.run.split(path.sep).join("/")}`);
  lines.push("| Turn | Mode | State | Attempt | Child said | Code decided | Parent judged |", "| --- | --- | --- | --- | --- | --- | --- |");
  const every = [...st.turns.values()].sort((a, b) => (a.key < b.key ? -1 : a.key > b.key ? 1 : 0));
  for (const turn of every) {
    const views = decided.views.filter((view) => view.turn.key === turn.key);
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
  lines.push("", "Cost (counted from the ledger and the child records; nothing is estimated):", ...costLines(costOf(st, decided)));
  process.stdout.write(`${lines.join("\n")}\n`);
  return 0;
}

module.exports = { buildCalls, readJsonFile, nextAction, opNext, opRecord, opReport };
