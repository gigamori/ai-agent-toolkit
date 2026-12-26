"use strict";

const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, absolutePath, foldPath, samePath } = require("./gate_util");
const { FlagProblem, launchFlags, partition } = require("./launch_flags");
const runState = require("./run_state");
const { decide, effectivePlan, loadRun, untilOf } = require("./exec_state");
const { currentSha256 } = require("./task_sources");
const { agentWarnings, inexactSelections } = require("./binding");
const { droppedMarks, taskFileOf, todolistKey } = require("./plan_ops");
const { linkedTask, resolveProject } = require("./taskflow_pj");
const { writebackOf } = require("./writeback_ops");

const LEDGER = "ledger.jsonl";
const RECORD_FILES = new Set(["steps.md", "request.md", "approval.md", "init-input.json", LEDGER, "remaining.md"]);
const TABLE_FILE = /^[A-Za-z0-9_][A-Za-z0-9._-]*-table\.md$/;
const FLAG_NAMES = ["--auto", "--replans", "--decider", "--until", "--release-gates"];
const SID = /^[0-9a-f]{12}$/;
const CANDIDATE_KINDS = new Set(["a", "b", "b'", "c", "d", "e1"]);
const SESSION_UNKNOWN = "the driving session cannot be identified: its session was not checked";

const OPTIONS = ["ws", "path", "run", "sid", "project", "pick", "flag"];
const SINGLE_SOURCES = ["path", "run", "project"];

const slashed = (p) => p.split(path.sep).join("/");
const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);

function isFile(file) {
  try {
    return fs.statSync(file).isFile();
  } catch {
    return false;
  }
}

function lstatOf(file) {
  try {
    return fs.lstatSync(file);
  } catch {
    return null;
  }
}

function realOf(file) {
  try {
    return fs.realpathSync(file);
  } catch {
    return null;
  }
}

function parseResumeArgs(args) {
  const found = { flag: [] };
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (!arg.startsWith("--")) throw new UsageError(`unexpected argument: ${arg}`);
    const name = arg.slice(2);
    if (!OPTIONS.includes(name)) throw new UsageError(`unknown argument: ${arg}`);
    if (index + 1 >= args.length) throw new UsageError(`${arg} needs a value`);
    index += 1;
    if (name === "flag") found.flag.push(args[index]);
    else if (found[name] !== undefined) throw new UsageError(`${arg} appears twice`);
    else found[name] = args[index];
  }
  if (found.ws === undefined || found.ws === "") throw new UsageError("--ws is required");
  const sources = SINGLE_SOURCES.filter((name) => found[name] !== undefined);
  if (sources.length !== 1) throw new UsageError("name exactly one of --path, --run and --project");
  if (found.project !== undefined) {
    if (found.sid === undefined) throw new UsageError("--project needs --sid");
    if (!SID.test(found.sid)) throw new UsageError("--sid must be 12 lowercase hex digits");
  } else if (found.sid !== undefined || found.pick !== undefined) {
    throw new UsageError("--sid and --pick go with --project");
  }
  return found;
}

// The tokens of one launch, by what each is for: the ones that decide a plan,
// the ones that bound the start of a run, and the rest. A token that names one
// of the five flags and is not well formed is a refusal, never an ignored one.
function sortFlags(tokens) {
  const sorted = partition(tokens);
  for (const token of sorted.other) {
    if (!FLAG_NAMES.includes(token.split("=")[0])) continue;
    try {
      launchFlags([token], [], false);
    } catch (error) {
      if (error instanceof FlagProblem) throw new Refusal(error.message);
      throw error;
    }
  }
  return sorted;
}

function runsRootOf(ws) {
  return path.join(ws, "tmp", "runs");
}

// What keeps a run directory from being one of this workspace's: it is a
// direct entry of <ws>/tmp/runs, neither it nor tmp nor runs is a link, and
// it holds where it is written.
function placeProblem(ws, dir) {
  const root = runsRootOf(ws);
  if (!samePath(path.dirname(dir), root)) return `${slashed(dir)} is not a direct entry of ${slashed(root)}`;
  const stat = lstatOf(dir);
  if (stat === null) return `${slashed(dir)} does not exist`;
  if (stat.isSymbolicLink()) return `${slashed(dir)} is a link`;
  if (!stat.isDirectory()) return `${slashed(dir)} is not a directory`;
  const realWs = realOf(ws);
  const realRoot = realOf(root);
  if (realWs === null || realRoot === null || foldPath(realRoot) !== foldPath(path.join(realWs, "tmp", "runs"))) {
    return `${slashed(root)} is not inside ${slashed(ws)} (tmp or runs is a link)`;
  }
  const real = realOf(dir);
  if (real === null || foldPath(real) !== foldPath(path.join(realRoot, path.basename(dir)))) return `${slashed(dir)} resolves outside ${slashed(root)}`;
  return null;
}

function checkedRunDir(ws, dir) {
  const problem = placeProblem(ws, dir);
  if (problem !== null) throw new Refusal(`${problem}: a run is a direct entry of <ws>/tmp/runs`);
  if (!isFile(path.join(dir, LEDGER))) throw new Refusal(`${slashed(dir)} holds no ${LEDGER}: no-plan`);
  return dir;
}

// A path as the run or document it names: { run } or { document }.
function fromWs(ws, given) {
  return path.isAbsolute(given) ? absolutePath(given) : path.resolve(ws, given);
}

function pathTarget(ws, given) {
  const target = fromWs(ws, given);
  const stat = lstatOf(target);
  if (stat === null) throw new Refusal(`${slashed(target)} does not exist`);
  const parent = path.dirname(target);
  const inRuns = samePath(parent, runsRootOf(ws));
  if (stat.isDirectory() || (stat.isSymbolicLink() && fs.existsSync(target) && fs.statSync(target).isDirectory())) {
    if (inRuns || isFile(path.join(target, LEDGER))) return { run: checkedRunDir(ws, target) };
    return { document: slashed(target) };
  }
  const name = path.basename(target);
  const record = RECORD_FILES.has(name) || TABLE_FILE.test(name);
  if (record && (isFile(path.join(parent, LEDGER)) || samePath(path.dirname(parent), runsRootOf(ws)))) {
    if (stat.isSymbolicLink()) throw new Refusal(`${slashed(target)} is a link: a record of a run is never one`);
    return { run: checkedRunDir(ws, parent) };
  }
  return { document: slashed(target) };
}

function planRowOf(entries) {
  return entries.map((entry) => entry.record).find((row) => row.record === "plan");
}

// Every run of the workspace's run directory, as far as it reads.
function scanRoot(ws) {
  const root = runsRootOf(ws);
  let names = [];
  try {
    names = fs.readdirSync(root).sort();
  } catch {
    names = [];
  }
  const runs = [];
  let unreadable = 0;
  for (const name of names) {
    const dir = path.join(root, name);
    const stat = lstatOf(dir);
    if (stat === null || !stat.isDirectory() && !stat.isSymbolicLink()) continue;
    if (stat.isSymbolicLink()) { unreadable += 1; continue; }
    if (!isFile(path.join(dir, LEDGER))) continue;
    try {
      const entries = runState.readRecords(path.join(dir, LEDGER));
      const row = planRowOf(entries);
      if (row === undefined) continue;
      if (!isObject(row.plan) || !isObject(row.plan.source) || typeof row.plan.at !== "number") { unreadable += 1; continue; }
      const replayed = runState.replay(entries);
      const continued = runState.holds(replayed, "continue", row.id)
        ? entries.map((entry) => entry.record).find((record) => record.record === "claim" && record.kind === "continue" && replayed.valid.has(record.id))
        : null;
      runs.push({ dir, planId: row.id, at: row.plan.at, key: todolistKey(row.plan.source), plan: row.plan, continuedTo: continued === null ? null : continued.data.run });
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
      unreadable += 1;
    }
  }
  return { runs, unreadable };
}

// The run that continues `dir`, and so on to the one nothing continues.
function latestOf(scan, dir) {
  const seen = new Set();
  let current = dir;
  for (;;) {
    const folded = foldPath(current);
    if (seen.has(folded)) throw new Refusal(`the runs ${slashed(dir)} continues form a loop`);
    seen.add(folded);
    const found = scan.runs.find((entry) => samePath(entry.dir, current));
    if (found === undefined) throw new Refusal(`${slashed(current)} holds no plan that reads`);
    if (found.continuedTo === null) return found;
    if (typeof found.continuedTo !== "string") throw new Refusal(`${slashed(current)} records a continuation without its run`);
    const next = path.resolve(found.continuedTo);
    if (!samePath(path.dirname(next), path.dirname(found.dir))) throw new Refusal(`${slashed(current)} is continued by ${slashed(next)}, which is not a run of the same directory`);
    current = next;
  }
}

function newerPlan(scan, entry) {
  const newer = scan.runs.filter((other) => other.key === entry.key && !samePath(other.dir, entry.dir) && other.at > entry.at);
  return newer.length === 0 ? null : newer.reduce((best, other) => (other.at > best.at ? other : best));
}

// The state of the latest run of a chain, by the rows of the resume table.
function stateOf(scan, entry) {
  const st = loadRun(entry.dir);
  const base = { st, entry, task: taskFileOf(st.plan.source) };
  if (!st.started) {
    const newer = newerPlan(scan, entry);
    return newer === null ? { ...base, kind: "a" } : { ...base, kind: "a'", newer };
  }
  const decided = decide(st);
  const ended = decided.action === "done" || decided.action === "stop" || (decided.action === "replan" && st.replanned !== null);
  if (!ended) {
    const open = runState.unfinished(st);
    return open.length > 0 ? { ...base, kind: "b'", open, decided } : { ...base, kind: "b", decided };
  }
  if (decided.action === "replan") return { ...base, kind: "c", decided };
  const written = base.task === null ? null : writebackOf(entry.dir);
  if (written !== null && (written.writeback === "applies" || written.writeback === "settle")) return { ...base, kind: "d", decided, written };
  const incomplete = st.plan.turns.some((turn) => !decided.completeKeys.has(turn.key));
  const settled = runState.holds(st.replayed, "settle", st.planId);
  if (decided.action === "stop" && incomplete && !settled && (written === null || written.unchanged)) return { ...base, kind: "e1", decided };
  return { ...base, kind: "e2", decided };
}

function sourceChanged(plan) {
  const from = isObject(plan.source.from) ? plan.source.from : null;
  if (currentSha256(plan.source) !== plan.source.sha256) return true;
  if (from === null) return false;
  const source = from.taskflow === true ? { kind: "taskflow-next-steps", file: from.file } : { kind: "document", file: from.file, heading_line: from.heading_line };
  return currentSha256(source) !== from.sha256;
}

// Why a not-started plan may not start from a bare invocation: what
// auto-invocation refuses, held against the plan.
function guardsOf(st) {
  const { plan } = st;
  const effective = effectivePlan(plan, st.replayed.binding ?? null);
  const reasons = inexactSelections(effective).map((name) => `selection ${name} matched its request as ${effective.selections[name].match}`);
  reasons.push(...agentWarnings(effective).filter((warning) => warning.autoStops).map((warning) => warning.text));
  const dropped = droppedMarks(plan);
  if (dropped.length > 0) reasons.push(`no step carries these marks of the document: ${dropped.join("; ")}`);
  const continues = plan.continues ?? null;
  if (continues !== null) {
    if (continues.ambiguous.length > 0) reasons.push(`the plan cannot be matched to ${continues.run}: ${continues.ambiguous.join("; ")}`);
    if (continues.until !== null) reasons.push(`the run ${continues.run} has an unreleased scope (--until=${continues.until})`);
  }
  return reasons;
}

function remainingRefs(scan, key) {
  const refs = [];
  for (const entry of scan.runs) {
    if (entry.continuedTo !== null || entry.key !== key) continue;
    try {
      const st = loadRun(entry.dir);
      if (!st.started || runState.holds(st.replayed, "settle", st.planId)) continue;
      if (decide(st).action !== "stop") continue;
      const file = path.join(entry.dir, "remaining.md");
      if (isFile(file)) refs.push(slashed(file));
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
    }
  }
  return refs;
}

function format(fields, lines = []) {
  const head = Object.entries(fields)
    .filter(([, value]) => value !== undefined && value !== null)
    .map(([name, value]) => `${name}=${typeof value === "string" ? value : JSON.stringify(value)}`);
  return `OK resume ${head.join(" ")}\n${lines.map((line) => `${line}\n`).join("")}`;
}

// The action a state leads to, with what the parent needs to carry it out.
// Nothing here writes: `deliver` below does what an action needs written.
function linkedAtOf(linked, task) {
  if (linked === undefined || linked === null || linked.found === undefined || task === null) return undefined;
  return samePath(linked.found.task, task) ? linked.found.linked_at : undefined;
}

function planAction(state, ctx) {
  const { entry, st } = state;
  const run = slashed(entry.dir);
  const named = ctx.named === undefined || samePath(ctx.named, entry.dir) ? undefined : slashed(ctx.named);
  const common = { run, named };
  switch (state.kind) {
    case "a": {
      if (sourceChanged(st.plan)) {
        if (ctx.project) return { action: "new", fields: { ...common, reason: "source-changed", supersedes: run, task: slashed(state.task), context: remainingRefs(ctx.scan, entry.key), linked_at: linkedAtOf(ctx.linked, state.task) } };
        return { action: "needs-human", fields: { ...common, reason: "source-changed", plan: st.planId }, lines: [`the source of plan ${st.planId} changed since init: run init again and present the new plan`] };
      }
      const reasons = ctx.project ? guardsOf(st) : [];
      if (reasons.length > 0) return { action: "present", fields: { ...common, plan: st.planId, hash: st.planRow.hash, table: slashed(path.join(entry.dir, `${st.planId}-table.md`)) }, lines: reasons.map((reason) => `guard: ${reason}`), startable: false };
      return { action: "start", fields: { ...common, plan: st.planId, hash: st.planRow.hash, table: slashed(path.join(entry.dir, `${st.planId}-table.md`)), kind: "user-plan" }, startable: true };
    }
    case "a'":
      return { action: "needs-human", fields: { ...common, reason: "superseded", newer: slashed(state.newer.dir) }, lines: [`plan ${st.planId} was superseded by a newer plan of the same todolist: ${slashed(state.newer.dir)}`] };
    case "b":
      return { action: "next", fields: common };
    case "b'":
      return {
        action: "needs-human",
        fields: { ...common, reason: "unfinished-attempts" },
        lines: state.open.map((open) => `attempt ${open.attempt} call_id=${open.call_id ?? "none"}${open.expires === undefined || open.expires === null ? "" : ` reservation-expires=${new Date(open.expires).toISOString()}`}`),
      };
    case "c":
    case "e1": {
      const file = path.join(entry.dir, "remaining.md");
      const until = untilOf(st);
      return { action: "continue", fields: { ...common, state: state.kind === "c" ? "replanned" : "stopped", remaining: slashed(file), "needs-next": isFile(file) ? undefined : "yes", until: until === null ? undefined : until } };
    }
    case "d":
      return {
        action: "writeback",
        fields: { ...common, step: state.written.step, task: state.written.task, kept: state.written.kept, removed: state.written.removed, settles: state.written.settles ? "yes" : "no" },
      };
    default:
      return { action: "over", fields: { ...common, state: state.decided.action === "done" ? "done" : "stopped" } };
  }
}

const STARTED_KINDS = new Set(["b", "b'", "c", "d", "e2"]);

// The flags of a launch by what became of them: the start-time ones are taken
// where a run starts; the plan ones where a plan is made, and, named in no
// field, where a run starts or a stopped run is continued (approve and init
// read them from the words of the message); the rest is named as ignored. A
// plan token for a run that already started is refused: it cannot be applied.
// A rebind is followed by the same resume again, which settles the flags.
function refuseStartedSettings(state, flags) {
  if (state === null || flags.plan.length === 0 || !STARTED_KINDS.has(state.kind)) return;
  throw new Refusal(`${flags.plan.join(" ")}: the run ${slashed(state.entry.dir)} already started, and plan settings apply only where a run starts or a stopped run is continued: nothing was done. The user names the run again without them`);
}

function flagFields(state, action, flags) {
  const kind = state === null ? null : state.kind;
  if (action === "rebind" || action === "choose") return {};
  const used = { start: [], plan: [] };
  if (action === "start" || action === "new") used.start = flags.start;
  if (action === "new" || action === "start" || (action === "continue" && kind === "e1")) used.plan = flags.plan;
  const taken = new Set([...used.start, ...used.plan, ...(action === "new" ? flags.other : [])]);
  const all = [...flags.plan, ...flags.start, ...flags.other];
  const ignored = all.filter((token) => !taken.has(token));
  const fields = {};
  if (used.start.length > 0) fields["start-flags"] = used.start;
  if (action === "new") fields.flags = used.plan;
  if (ignored.length > 0) fields["ignored-flags"] = ignored;
  return fields;
}

// What an action needs done before the parent acts: a handover of the run to
// this session, and a rebind of it to this host. Returns the replacement
// action when one of them stops the plain one.
function deliver(state, planned, ctx) {
  if (planned.action !== "start" && planned.action !== "next") return planned;
  const { st, entry } = state;
  const { drive, rebindAction } = require("./rebind_ops");
  const rebound = rebindAction(st, state.decided ?? decide(st));
  if (rebound !== null) {
    const { action, run, input, ...asked } = rebound;
    return { action: "rebind", fields: { run: slashed(entry.dir), named: planned.fields.named, from: asked.from, to: asked.to, input }, lines: [JSON.stringify(rebound)] };
  }
  if (planned.action !== "next") return planned;
  const taken = drive(entry.dir);
  if (taken.unidentified) return { ...planned, fields: { ...planned.fields, session: "unknown" }, lines: [SESSION_UNKNOWN] };
  if (taken.lost === "unfinished") return planAction({ ...state, kind: "b'", open: taken.open }, ctx);
  if (taken.lost === "driver") {
    return { action: "needs-human", fields: { ...planned.fields, reason: "taken-over", driver: taken.driver }, lines: [`another session took the run over first: ${taken.driver}`] };
  }
  if (!taken.taken) return planned;
  return { ...planned, fields: { ...planned.fields, drove: "yes", from: taken.from ?? "none" } };
}

function result(state, ctx) {
  refuseStartedSettings(state, ctx.flags);
  const planned = deliver(state, planAction(state, ctx), ctx);
  const fields = { action: planned.action, ...planned.fields, ...flagFields(state, planned.action, ctx.flags) };
  return format(fields, planned.lines ?? []);
}

function resumeRun(ws, dir, flags) {
  const scan = scanRoot(ws);
  const latest = latestOf(scan, dir);
  const state = stateOf(scan, latest);
  return result(state, { named: dir, flags, project: false });
}

function candidateOf(scan, entry, flags, linked) {
  const state = stateOf(scan, entry);
  if (!CANDIDATE_KINDS.has(state.kind)) return null;
  const ctx = { flags, project: true, scan, linked };
  return { state, planned: planAction(state, ctx), ctx };
}

function inProgressOf(project) {
  return realOf(path.join(project.dir, "tasks", "1_in_progress"));
}

function candidatesOf(ws, project, flags, linked) {
  const scan = scanRoot(ws);
  const folder = inProgressOf(project);
  const found = [];
  let unreadable = scan.unreadable;
  for (const entry of scan.runs) {
    if (entry.continuedTo !== null) continue;
    const task = taskFileOf(entry.plan.source);
    if (task === null || folder === null || !isFile(task)) continue;
    const dir = realOf(path.dirname(task));
    if (dir === null || foldPath(dir) !== foldPath(folder)) continue;
    try {
      const candidate = candidateOf(scan, entry, flags, linked);
      if (candidate !== null) found.push({ ...candidate, task: slashed(task) });
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
      unreadable += 1;
    }
  }
  return { found, unreadable, scan };
}

function newCandidate(linked, found, scan, flags) {
  if (linked.refusal) return { refusal: linked.refusal };
  const { task } = linked.found;
  if (found.some((candidate) => samePath(candidate.task, task))) return null;
  return {
    candidate: {
      state: null,
      task,
      planned: { action: "new", fields: { task, items: linked.found.items.length, sha256: linked.found.sha256, linked_at: linked.found.linked_at, context: remainingRefs(scan, `task:${foldPath(task)}`) } },
      ctx: { flags, project: true, scan, linked },
    },
  };
}

function resumeProject(ws, args, flags) {
  const project = resolveProject(ws, args.project);
  if (project.failure) throw new Refusal(project.failure);
  const linked = linkedTask(ws, args.sid, project.name);
  const { found, unreadable, scan } = candidatesOf(ws, project, flags, linked);
  const made = newCandidate(linked, found, scan, flags);
  const candidates = made !== null && made.candidate !== undefined ? [...found, made.candidate] : found;
  if (candidates.length === 0) {
    const why = made !== null && made.refusal ? made.refusal.join("; ") : "no-linked-task";
    throw new Refusal(`no run or task to resume for project ${project.name}: ${why}`);
  }
  const labelOf = (candidate) => (candidate.state === null ? "new" : slashed(candidate.state.entry.dir));
  if (args.pick !== undefined) {
    const chosen = candidates.find((candidate) => (args.pick === "new" ? candidate.state === null : candidate.state !== null && samePath(args.pick, candidate.state.entry.dir)));
    if (chosen === undefined) throw new Refusal(`${args.pick} is not a candidate of project ${project.name}: ${candidates.map(labelOf).join(", ")}`);
    return resultOf(chosen, unreadable);
  }
  if (candidates.length === 1) return resultOf(candidates[0], unreadable);
  const lines = candidates.map((candidate, index) => {
    const pick = candidate.state === null ? "new" : slashed(candidate.state.entry.dir);
    const fields = { candidate: index + 1, action: candidate.planned.action, run: candidate.state === null ? undefined : pick, task: candidate.task, select: `--ws ${slashed(ws)} --sid ${args.sid} --project ${project.name} --pick ${pick}` };
    return Object.entries(fields).filter(([, value]) => value !== undefined).map(([name, value]) => `${name}=${value}`).join(" ");
  });
  return format({ action: "choose", candidates: candidates.length, unreadable }, lines);
}

function resultOf(candidate, unreadable) {
  const { state, planned, ctx } = candidate;
  refuseStartedSettings(state, ctx.flags);
  const delivered = state === null ? planned : deliver(state, planned, ctx);
  return format({ action: delivered.action, ...delivered.fields, ...flagFields(state, delivered.action, ctx.flags), unreadable: unreadable === 0 ? undefined : unreadable }, delivered.lines ?? []);
}

function opResume(args) {
  const parsed = parseResumeArgs(args);
  const ws = absolutePath(parsed.ws);
  const flags = sortFlags(parsed.flag);
  let out;
  if (parsed.project !== undefined) out = resumeProject(ws, parsed, flags);
  else if (parsed.run !== undefined) out = resumeRun(ws, checkedRunDir(ws, fromWs(ws, parsed.run)), flags);
  else {
    const target = pathTarget(ws, parsed.path);
    out = target.document === undefined ? resumeRun(ws, target.run, flags) : format({ action: "document", path: target.document });
  }
  process.stdout.write(out);
  return 0;
}

module.exports = { opResume };
