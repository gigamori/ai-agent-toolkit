// delegation_plan.js -- the v2 delegation-plan validator: schema, source
// priority, references, approval bindings, launch agreement, audit.
//
//   node delegation_plan.js validate --file <index.md|ledger.jsonl>
//        [--approvals approvals.jsonl] [--resolutions resolutions.jsonl]
//        [--policy policy.jsonl]
//   node delegation_plan.js dispatch-check --file <...> --turn <key>
//        --call <saved assemble_turn.js output> [same evidence flags]
//   node delegation_plan.js audit --file <...> [same evidence flags]
//   node delegation_plan.js plan-table --file <index.md> [--auto]
//   node delegation_plan.js append-close --file <index.md> --input <request.json>
//   node delegation_plan.js close-check --file <index.md> --line <the close's close: line>
//   node delegation_plan.js dispose --file <index.md> --open <id> --by parent|user --ref <ref>
//   node delegation_plan.js end-check --file <index.md>
//
// Structures and rules: references/delegation-contract.md. This script never
// launches a model, a CLI or an agent; it proves the integrity of the data
// handed to it and nothing more.
//
// Exit 0 prints one OK line. Exit 1 prints VIOLATION lines (stdout) or one
// REFUSED line (stderr): refused means the input could not be validated at
// all (not a mo-delegation-v2 block, an unparseable line), a violation means
// the ledger was parsed and found broken. Exit 64 usage: the command line or
// the request/call file written for this call is wrong and nothing was
// evaluated. Exit 70 internal.
//
// Needs node.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");

const { Refusal, UsageError, parseArguments, requireFlag, runCli } = util;

const SCRIPT = "delegation_plan";

const V2 = "mo-delegation-v2";

const CONTRACT_FIRST = "contract";

const DYNAMIC_KINDS = [
  "recovery-debug",
  "recovery-reexecute",
  "decision-turn",
  "decision-rerun",
];
const KINDS = ["planned", "close"].concat(DYNAMIC_KINDS);

const PARENT_ROUTE = "parent";
const PARENT_NULL_FIELDS = ["mode", "effort", "effort_source", "selection", "deadline"];
const PARENT_ATTEMPT_STATUS = ["ok", "failed", "blocked", "needs-human"];
const CLOSE_MODE = "review-process";
const CLOSE_EFFORT = "pro";
const CLOSE_EFFORT_SOURCE = "policy-effort";
const CLOSE_REQUEST_FIELDS = ["selection", "dispatch_plan", "deadline"];
const CLOSE_STEP_CELL = "close: final report, each item done or open";
const CLOSE_LINE = /^close: open=([0-9]+); tail=(written|none)$/;
const CLOSE_ITEM_LINE = /^- ((?:r[0-9]+\.)?[1-9][0-9]*): (done|open|not-run)[ \t]*$/;
const CLOSE_OPEN_LINE = /^- (O[1-9][0-9]*) \[(?:item ((?:r[0-9]+\.)?[1-9][0-9]*)|handed ([0-9]{2,}[a-z]*)|(undecided))\] (\S.*)$/;
const CLOSE_NONE_LINE = /^- none[ \t]*$/;
const DISPOSITIONS = "close-dispositions.jsonl";
const DIRECT_ACTIONS = "direct-actions.jsonl";
const DISPOSITION_FIELDS = ["record", "close", "open", "by", "ref"];
const DISPOSERS = ["parent", "user"];
const DECISION_KEY = /^[0-9]{2,}[a-z]+$/;

const EFFORTS = ["basic", "pro", "ultra"];
const EFFORT_SOURCES = [
  "step-model",
  "step-effort",
  "workflow-effort",
  "inferred-effort",
  "policy-effort",
  "inherited",
];
const SOURCES = ["runtime", "environment", "skill"];
const GRANULARITIES = ["provider-model", "harness-ref"];
const THINKING_STATES = ["fixed", "host-inherited", "undisclosed"];
const THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];
const MATCH_KINDS = ["exact", "alias", "prefix", "series", "nl-interpret"];
const APPROVAL_KINDS = ["user-plan", "auto-invocation", "derived"];
const AMENDMENT_CAUSES = ["todolist", "model-resolution", "policy", "user-revision"];
const OWNER_KINDS = ["turn", "restart-judge"];

const REPORTED_STATUS = ["ok", "failed", "blocked", "needs-human", "needs-decision", "aborted"];
const EFFECTIVE_STATUS = REPORTED_STATUS.concat(["stale-plan"]);
const EFFECTIVE_ONLY = ["stale-plan"];

const ENV_FALL_THROUGH = ["absent", "unset"];
const ENV_CONFIGURED = "configured";
const ROUTE_STATES_CURRENT = ["available", "unavailable"];
const ROUTE_STATES_LEGACY = ["permitted", "unsupported", "denied", "unknown", "allow", "deny"];
const NATIVE_ROUTE_CURRENT = "native-subagent";
const NATIVE_ROUTES = [NATIVE_ROUTE_CURRENT, "native", "subagent"];
const POLICY_REF_RECORDS = ["route-policy", "permission"];

const CALL_SHAPES = {
  pi: { required: ["agent", "task", "expectedResolution", "nested", "timeout"], optional: ["agentScope", "contextMode", "handoff"] },
  cc: { required: ["description", "prompt", "subagent_type", "model", "run_in_background"], optional: [] },
};
const PI_AGENT_SCOPES = ["user", "project", "both"];
const PI_MAX_TIMEOUT_SECONDS = 2147483;
const DEFAULT_AGENT = "general-purpose";
const AGENT_STATES = ["found", "not-found", "tools-unknown"];
const AGENT_SOURCES = ["user", "project", "built-in", "plugin"];
const WRITE_TOOLS = ["write", "edit", "multiedit", "notebookedit", "bash", "powershell"];
const NOT_FOUND_ONLY_NULL = ["source", "file", "tools", "disallowedTools", "model", "description", "effective_scope", "project_trusted"];
const PLAN_TABLE_HEADER = ["#", "Step", "Mode / Role", "Agent", "Effort", "Model", "Thinking", "Route / Deadline", "Project", "Group"];
const NO_VALUE = "\u2014";

const FIELD_SETS = {
  contract: { required: ["record", "version"], optional: ["default_agent"] },
  plan: {
    required: ["record", "id", "replaces", "after_turn", "approval_ref", "contingency_policy_ref"],
    optional: ["digest"],
  },
  turn: {
    required: ["record", "key", "plan", "kind", "step", "parent", "inherits", "inputs", "mode",
      "effort", "effort_source", "budget_refs", "rebinds", "amendment_ref", "selection", "dispatch_plan", "deadline"],
    optional: ["role", "amendment_item"],
  },
  delegation: {
    required: ["record", "id", "owner", "owner_kind", "plan", "approval_ref", "resolution_ref",
      "policy_ref", "route", "actual_selection_args", "call_ref", "reported_model", "reported_thinking", "deadline"],
    optional: ["agent"],
  },
  attempt: {
    required: ["record", "turn", "attempt", "delegation_id", "reported_status", "effective_status", "file"],
    optional: [],
  },
  decision: { required: ["record", "key", "parent", "decider", "file"], optional: [] },
  amendment: {
    required: ["record", "key", "plan", "replaces", "after_turn", "parent", "cause", "source_file",
      "source_sha256", "supersedes", "replacements"],
    optional: [],
  },
};

const EVIDENCE_SETS = {
  approvals: {
    approval: { required: ["record", "key", "kind", "event_ref", "parent_approval_ref", "scope"], optional: ["contingency_ref", "target_digest", "snapshot_keys"] },
    contingency: {
      required: ["record", "key", "allowed_kinds", "origin_turn", "mode_policy", "effort_policy",
        "model_binding", "scope", "tool_constraints", "caps"],
      optional: [],
    },
  },
  resolutions: {
    resolution: {
      required: ["record", "key", "turn", "request", "source", "observed_state", "candidates",
        "match", "resolved_model", "granularity", "thinking", "grounds"],
      optional: [],
    },
  },
  policy: {
    permission: { required: ["record", "key", "state", "scope", "revision", "grounds"], optional: [] },
    "route-policy": { required: ["record", "key", "route", "state", "constraints", "grounds"], optional: [] },
    "env-model-setting": { required: ["record", "key", "state", "per_effort", "grounds"], optional: [] },
    agent: {
      required: ["record", "key", "name", "scope", "effective_scope", "project_trusted", "source", "file",
        "tools", "disallowedTools", "model", "description", "state", "grounds"],
      optional: [],
    },
  },
};

const TURN_KEY = /^[0-9]{2,}[a-z]*$/;
const PLANNED_KEY = /^[0-9]{2,}$/;
const AMENDMENT_KEY = /^amend-[0-9]+$/;
const PLAN_ID = /^r[0-9]+$/;
const JUDGE_OWNER = /^[A-Za-z0-9-]+-[0-9]+$/;

const AUTO_FLAG = /(^|[^\w-])--auto(?![\w-])/;

const MAX_PRINTED_VIOLATIONS = 20;

function canonicalJson(value) {
  if (Array.isArray(value)) {
    return `[${value.map(canonicalJson).join(",")}]`;
  }
  if (value !== null && typeof value === "object") {
    const keys = Object.keys(value).sort();
    return `{${keys.map((k) => `${JSON.stringify(k)}:${canonicalJson(value[k])}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

function isParentTurn(turn) {
  return isObject(turn) && isObject(turn.dispatch_plan) && turn.dispatch_plan.route === PARENT_ROUTE;
}

// The planned turns a close reads: every planned turn recorded before it that
// no amendment before it superseded, in ledger order.
function closeInputs(entries) {
  const superseded = new Set();
  const keys = [];
  for (const entry of entries) {
    if (entry.record === "amendment" && Array.isArray(entry.supersedes)) entry.supersedes.forEach((key) => superseded.add(key));
    if (entry.record === "turn" && entry.kind === "planned") keys.push(entry.key);
  }
  return keys.filter((key) => !superseded.has(key));
}

// The number after the highest numbered turn key, at least two digits wide.
function nextCloseKey(entries) {
  let highest = 0;
  let width = 2;
  for (const entry of entries) {
    const match = entry.record === "turn" && typeof entry.key === "string" ? /^([0-9]+)/.exec(entry.key) : null;
    if (match === null) continue;
    highest = Math.max(highest, Number(match[1]));
    width = Math.max(width, match[1].length);
  }
  return String(highest + 1).padStart(width, "0");
}

function closeRecord(plan, key, inputs, request) {
  return {
    record: "turn", plan, key, kind: "close", step: null, parent: null, inherits: null, inputs,
    mode: CLOSE_MODE, effort: CLOSE_EFFORT, effort_source: CLOSE_EFFORT_SOURCE,
    budget_refs: { recovery_owner: key, decision_owner: key, restart_owner: key },
    rebinds: null, amendment_ref: null,
    selection: request.selection, dispatch_plan: request.dispatch_plan, deadline: request.deadline,
  };
}

// What is wrong with a close request ({selection, dispatch_plan, deadline}),
// as append-close and amend-todolist read it.
function closeRequestProblems(request) {
  if (!isObject(request)) return ["the close request is not a JSON object"];
  const keys = Object.keys(request);
  const wrong = CLOSE_REQUEST_FIELDS.filter((k) => !keys.includes(k)).map((k) => `missing ${k}`)
    .concat(keys.filter((k) => !CLOSE_REQUEST_FIELDS.includes(k)).map((k) => `unlisted ${k}`));
  if (wrong.length > 0) return [`close request fields: ${wrong.join(", ")}`];
  const probe = new Checker(null, {});
  if (isObject(request.selection)) probe.checkSelection(request.selection, "close");
  else probe.violation("close", "selection must be an object");
  probe.checkDispatchPlan(request.dispatch_plan, "close");
  if (isObject(request.dispatch_plan)) {
    probe.check(request.dispatch_plan.route === NATIVE_ROUTE_CURRENT, "close", `a close goes through ${NATIVE_ROUTE_CURRENT}`);
    probe.check(!("agent" in request.dispatch_plan) && !("agent_scope" in request.dispatch_plan), "close", "a close names no agent and no agent scope: it runs as the run default agent");
    probe.checkThinkingBinding(request.selection, request.dispatch_plan.args, "close", "dispatch_plan.args");
  }
  probe.check(Number.isInteger(request.deadline) && request.deadline > 0 && request.deadline <= PI_MAX_TIMEOUT_SECONDS, "close",
    `deadline must be a whole number of seconds from 1 to ${PI_MAX_TIMEOUT_SECONDS}`);
  return probe.violations;
}

// Why the close cannot be dispatched yet: a planned turn of its plan has not
// run or is left stale or aborted, or the run has stopped.
function closeNotReady(ledger, close) {
  const superseded = new Set(ledger.amendments.flatMap(({ entry }) => entry.supersedes || []));
  const lastAttempt = new Map();
  for (const { entry } of ledger.attempts) lastAttempt.set(entry.turn, entry);
  const reasons = [];
  for (const { entry } of ledger.turns) {
    if (entry.plan !== close.plan || entry.kind !== "planned" || superseded.has(entry.key)) continue;
    const last = lastAttempt.get(entry.key);
    if (last === undefined) reasons.push(`turn ${entry.key} of plan ${close.plan} has not run`);
    else if (["stale-plan", "aborted"].includes(last.effective_status)) reasons.push(`turn ${entry.key} of plan ${close.plan} was left ${last.effective_status}`);
  }
  for (const { entry } of ledger.attempts) {
    const turn = ledger.get(entry.turn);
    const stops = entry.effective_status === "blocked"
      || (entry.effective_status === "needs-human" && !(turn && turn.record === "turn" && turn.kind === "decision-turn"))
      || (isParentTurn(turn) && entry.effective_status !== "ok");
    if (stops) reasons.push(`the run stopped at turn ${entry.turn} (${entry.effective_status}); a stopped run does not go on to its close`);
  }
  return reasons;
}

// The `## Items` and `## Open` sections of a close's report, read line by
// line, and what is wrong with their form. Headings inside a code fence are
// not headings.
function readCloseReport(text) {
  const lines = text.replace(/\r\n?/g, "\n").split("\n");
  const headings = [];
  let fence = null;
  lines.forEach((line, index) => {
    const mark = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(line);
    if (fence !== null) {
      if (mark && mark[1][0] === fence[0] && mark[1].length >= fence.length && mark[2].trim() === "") fence = null;
      return;
    }
    if (mark) {
      fence = mark[1];
      return;
    }
    const heading = /^ {0,3}(#{1,6})(?:[ \t]+(.*?))?[ \t]*$/.exec(line);
    if (heading) headings.push({ index, title: heading[1].length === 2 ? (heading[2] || "").replace(/[ \t]+#+$/, "") : null });
  });
  const problems = [];
  const body = (title) => {
    const found = headings.filter((h) => h.title === title);
    if (found.length !== 1) {
      problems.push(`the report has ${found.length} \`## ${title}\` headings; it has exactly one`);
      return null;
    }
    const next = headings.find((h) => h.index > found[0].index);
    return { at: found[0].index, rows: lines.slice(found[0].index + 1, next === undefined ? lines.length : next.index)
      .map((line, i) => ({ line, number: found[0].index + 2 + i })).filter(({ line }) => line.trim() !== "") };
  };
  const items = [];
  const points = [];
  let none = false;
  const itemSection = body("Items");
  const openSection = body("Open");
  if (itemSection && openSection && openSection.at < itemSection.at) problems.push("`## Items` comes before `## Open`");
  for (const { line, number } of itemSection ? itemSection.rows : []) {
    const match = CLOSE_ITEM_LINE.exec(line);
    if (match) items.push({ item: match[1], state: match[2] });
    else problems.push(`report line ${number} under ## Items is not \`- <item id>: <done|open|not-run>\``);
  }
  for (const { line, number } of openSection ? openSection.rows : []) {
    const match = CLOSE_OPEN_LINE.exec(line);
    if (CLOSE_NONE_LINE.test(line)) none = true;
    else if (match) points.push({ id: match[1], item: match[2] ?? null, handed: match[3] ?? null, undecided: match[4] !== undefined });
    else problems.push(`report line ${number} under ## Open is not \`- <id> [item <item id>|handed <turn key>|undecided] <the point>\` or \`- none\``);
  }
  if (openSection && none && (points.length > 0 || openSection.rows.length > 1)) problems.push("`- none` is the only line of `## Open` when it is there");
  if (openSection && openSection.rows.length === 0) problems.push("`## Open` is empty: with no open point its only line is `- none`");
  return { items, points, problems };
}

// What is wrong with a close's report against its plan's source items and the
// ledger's turn keys: every item once, an open item with an [item N] point,
// unique point ids, and points that name an item or a turn that exists.
function closeReportProblems(report, sourceItems, turnKeys) {
  const problems = [...report.problems];
  const listed = new Map();
  for (const { item, state } of report.items) listed.set(item, [...(listed.get(item) || []), state]);
  for (const item of sourceItems) {
    const states = listed.get(item) || [];
    if (states.length !== 1) problems.push(`item ${item} is listed ${states.length} times under ## Items; every item of the run's todolists is listed once (the items to list: ${sourceItems.join(", ")})`);
  }
  for (const item of listed.keys()) {
    if (!sourceItems.includes(item)) problems.push(`## Items lists item ${item}, which is not an item to list (the items to list: ${sourceItems.join(", ")})`);
  }
  for (const [item, states] of listed) {
    if (states.includes("open") && !report.points.some((point) => point.item === item)) {
      problems.push(`item ${item} is open but no point under ## Open is [item ${item}]`);
    }
  }
  const seen = new Set();
  for (const point of report.points) {
    if (seen.has(point.id)) problems.push(`point id ${point.id} is used twice under ## Open`);
    seen.add(point.id);
    if (point.item !== null && !sourceItems.includes(point.item)) problems.push(`point ${point.id} names item ${point.item}, which the todolist does not have`);
    if (point.handed !== null && !turnKeys.has(point.handed)) problems.push(`point ${point.id} names turn ${point.handed}, which the ledger does not have`);
  }
  return problems;
}

// The close of the run's last plan, its last attempt and that attempt's report
// and tail paths, read for close-check, dispose and end-check.
function lastClose(ledger, run) {
  const plan = ledger.plans.length > 0 ? ledger.plans[ledger.plans.length - 1].entry : undefined;
  const close = plan === undefined ? undefined : ledger.turns.map(({ entry }) => entry).find((turn) => turn.plan === plan.id && turn.kind === "close");
  const attempts = close === undefined ? [] : ledger.attempts.filter(({ entry }) => entry.turn === close.key).map(({ entry }) => entry);
  const attempt = attempts[attempts.length - 1];
  let report = null;
  if (attempt !== undefined && isText(attempt.file)) report = path.isAbsolute(attempt.file) ? util.absolutePath(attempt.file) : path.join(run, attempt.file);
  const tail = report !== null && /\.md$/i.test(report) ? report.replace(/\.md$/i, "-tail.md") : null;
  return { plan, close, attempt, report, tail };
}

// The ids of the items a close judges: those of every plan's source table
// beside the ledger up to the close's own plan, an item of the first plan by
// its number and an item of an amended plan as <plan>.<number>. An item one of
// whose turns an amendment superseded is left out: the tail that took it over
// lists it.
function sourceItemsOf(run, ledger, closePlan) {
  const passed = new Map();
  for (const { entry } of ledger.amendments) {
    passed.set(entry.replaces, new Set([...(passed.get(entry.replaces) || []), ...(entry.supersedes || [])]));
  }
  const ids = [];
  for (const { entry: plan } of ledger.plans) {
    const name = `${plan.id}-task-sources.json`;
    const table = util.readJson(path.join(run, name));
    if (table === null || table.plan !== plan.id || !Array.isArray(table.items) || table.items.length === 0
      || !table.items.every((row) => isObject(row) && Number.isSafeInteger(row.item))) {
      throw new Refusal(`${name} is missing, unreadable or lists no items`);
    }
    const superseded = passed.get(plan.id) || new Set();
    for (const row of table.items) {
      if (Array.isArray(row.turns) && row.turns.some((key) => superseded.has(key))) continue;
      ids.push(plan.replaces === null ? String(row.item) : `${plan.id}.${row.item}`);
    }
    if (plan.id === closePlan) break;
  }
  return ids;
}

// The report and its problems; an unreadable report is one problem.
function checkedCloseReport(ctx, run, ledger) {
  let text;
  try {
    text = fs.readFileSync(ctx.report, "utf8");
  } catch (err) {
    return { report: { items: [], points: [] }, problems: [`cannot read the close's report ${ctx.report} (${(err && err.code) || "IO"})`] };
  }
  const report = readCloseReport(text);
  const turnKeys = new Set(ledger.turns.map(({ entry }) => entry.key));
  return { report, problems: closeReportProblems(report, sourceItemsOf(run, ledger, ctx.close.plan), turnKeys) };
}

// The non-blank lines of a JSONL file the helpers append to, with their line
// numbers; a missing file has none, an unparseable line is reported.
function appendedLines(file) {
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (err) {
    if (err && err.code === "ENOENT") return { rows: [], problems: [] };
    throw new Refusal(`cannot read ${path.basename(file)} (${(err && err.code) || "IO"})`);
  }
  const rows = [];
  const problems = [];
  text.split("\n").forEach((raw, index) => {
    if (raw.trim() === "") return;
    try {
      rows.push({ number: index + 1, entry: JSON.parse(raw) });
    } catch {
      problems.push(`${path.basename(file)} line ${index + 1} is not JSON`);
    }
  });
  return { rows, problems };
}

// Why a disposition's reference does not hold: a direct-actions.jsonl line of
// the run directory that parent_step.js wrote, or a human decision record of
// the run, whichever turn it answers.
function dispositionRefProblem(run, ledger, close, by, ref) {
  if (by === "parent") {
    if (!Number.isSafeInteger(ref) || ref < 1) return `a parent disposition names a ${DIRECT_ACTIONS} line number (got ${JSON.stringify(ref)})`;
    let text;
    try {
      text = fs.readFileSync(path.join(run, DIRECT_ACTIONS), "utf8");
    } catch {
      return `${DIRECT_ACTIONS} is not in the run directory`;
    }
    const raw = text.split("\n")[ref - 1];
    if (raw === undefined || raw.trim() === "") return `${DIRECT_ACTIONS} has no line ${ref}`;
    let entry;
    try {
      entry = JSON.parse(raw);
    } catch {
      return `${DIRECT_ACTIONS} line ${ref} is not JSON`;
    }
    const problems = require("./parent_step").directActionProblems(entry);
    return problems.length > 0 ? `${DIRECT_ACTIONS} line ${ref} is not a direct-action record (${problems.join("; ")})` : null;
  }
  const decision = ledger.get(ref);
  if (decision === null || decision.record !== "decision") return `the ledger has no decision record ${JSON.stringify(ref)}`;
  return decision.decider === "human" ? null : `decision ${ref} was not made by a human`;
}

function plannedHostRef(turn) {
  const args = turn.dispatch_plan && turn.dispatch_plan.args;
  return args ? args.resolution_ref : undefined;
}

function originKey(key) {
  return key.replace(/[a-z]+$/, "");
}

function sameJson(a, b) {
  return canonicalJson(a) === canonicalJson(b);
}

function isObject(v) {
  return v !== null && typeof v === "object" && !Array.isArray(v);
}

function isText(v) {
  return typeof v === "string" && v.trim() !== "";
}

function agentRecordProblems(entry) {
  const problems = [];
  const nullOrTexts = (value) => value === null || (Array.isArray(value) && value.every(isText));
  if (!isText(entry.name)) problems.push("name must be an agent name");
  for (const field of ["scope", "effective_scope"]) {
    if (entry[field] !== null && !PI_AGENT_SCOPES.includes(entry[field])) {
      problems.push(`${field} not in ${PI_AGENT_SCOPES.join("|")}|null`);
    }
  }
  if (entry.project_trusted !== null && typeof entry.project_trusted !== "boolean") problems.push("project_trusted must be true, false or null");
  if (entry.source !== null && !AGENT_SOURCES.includes(entry.source)) problems.push(`source not in ${AGENT_SOURCES.join("|")}|null`);
  if (entry.file !== null && !isText(entry.file)) problems.push("file must be a path or null");
  for (const field of ["tools", "disallowedTools", "model"]) {
    if (!nullOrTexts(entry[field])) problems.push(`${field} must be a list of names or null`);
  }
  if (entry.description !== null && typeof entry.description !== "string") problems.push("description must be text or null");
  if (!AGENT_STATES.includes(entry.state)) problems.push(`state not in ${AGENT_STATES.join("|")}`);
  if (!isText(entry.grounds)) problems.push("grounds must name the evidence");
  if (entry.state === "not-found") {
    for (const field of NOT_FOUND_ONLY_NULL) {
      if (entry[field] !== null) problems.push(`a not-found record carries no definition (${field} is not null)`);
    }
  }
  if (entry.state === "tools-unknown" && (entry.tools !== null || entry.disallowedTools !== null)) {
    problems.push("a tools-unknown record has null tools and disallowedTools");
  }
  if ((entry.source === "user" || entry.source === "project") && !isText(entry.file)) problems.push(`a ${entry.source} definition names its file`);
  if (entry.source === "built-in" && entry.file !== null) problems.push("a built-in agent has no definition file");
  return problems;
}

function lastAgentRecord(policy, name, scope) {
  let found;
  for (const { entry } of policy.entries) {
    if (entry.record === "agent" && entry.name === name && (entry.scope ?? null) === scope) found = entry;
  }
  return found;
}

// The agent a run's turns name when their dispatch_plan names none: the
// contract record's default_agent, else the host's built-in default.
function recordedDefaultAgent(ledger) {
  const first = ledger?.records?.[0]?.entry;
  if (!isObject(first) || first.record !== "contract") return undefined;
  return isText(first.default_agent) ? first.default_agent : undefined;
}

// Why an agent can start a subagent of its own on Claude Code, or null when
// its record shows the Agent tool withheld. Only a whole-tool exclusion of
// Agent counts; Task, the older name, counts as a grant, never as a denial.
function agentDelegationProblem(record) {
  if (record === undefined) return "it has no agent record excluding Agent";
  if (record.state === "not-found") return null;
  if (record.state === "tools-unknown") return "its tools are unknown, so the exclusion of Agent cannot be shown";
  const bare = (entry) => entry.replace(/\(.*$/s, "").trim().toLowerCase();
  const denied = new Set((record.disallowedTools ?? []).filter((entry) => !entry.includes("(")).map(bare));
  if (denied.has("agent")) return null;
  if (record.tools === null) return "its record shows every tool inherited and no exclusion of Agent";
  return record.tools.some((entry) => ["*", "agent", "task"].includes(bare(entry))) ? "its tools include Agent" : null;
}

function agentCannotWrite(record) {
  if (record.state !== "found") return false;
  const bare = (entry) => entry.replace(/\(.*$/s, "").trim().toLowerCase();
  const denied = new Set((record.disallowedTools ?? []).filter((entry) => !entry.includes("(")).map(bare));
  const all = record.tools === null || record.tools.some((entry) => bare(entry) === "*");
  const granted = all ? WRITE_TOOLS : record.tools.map(bare);
  return !granted.some((tool) => WRITE_TOOLS.includes(tool) && !denied.has(tool));
}

function declaredModelNote(record, turn) {
  if (!Array.isArray(record.model)) return null;
  const level = new RegExp(`:(?:${THINKING_LEVELS.join("|")})$`);
  const declared = record.model.map((entry) => entry.replace(level, "")).filter((entry) => entry !== "inherit");
  if (declared.length === 0) return null;
  const resolved = turn.selection.resolved_model;
  if (typeof resolved !== "string") return `turn ${turn.key} binds its model by effort, so the declared model is not compared`;
  if (declared.some((entry) => entry === resolved || resolved.split("/").pop() === entry)) return null;
  return `WARNING turn ${turn.key} resolved ${resolved}, not among the declared ${declared.join(", ")}; the turn's model is used`;
}

// The path the assemble_turn.js lastReply sentence names, or null when the
// handoff is not that sentence.
function lastReplyPath(handoff) {
  const template = require("./prompt_fragments.json").lastReply;
  const [before, after] = template.split("<last reply path>");
  if (typeof handoff !== "string" || handoff.length <= before.length + after.length) return null;
  if (!handoff.startsWith(before) || !handoff.endsWith(after)) return null;
  return handoff.slice(before.length, handoff.length - after.length);
}

// The harness and selection args of a saved assemble_turn.js call.
function readCall(file) {
  let text;
  try {
    text = fs.readFileSync(util.absolutePath(file), "utf8");
  } catch {
    throw new UsageError(`${file}: cannot read the call file`);
  }
  let call;
  try {
    call = JSON.parse(text);
  } catch {
    throw new UsageError(`${file}: the call file is not JSON`);
  }
  if (!isObject(call)) throw new UsageError(`${file}: the call is not a JSON object`);
  const keys = Object.keys(call);
  const listed = (spec) => spec.required.concat(spec.optional);
  const shapes = Object.keys(CALL_SHAPES).filter((name) => keys.some((k) => listed(CALL_SHAPES[name]).includes(k)));
  if (shapes.length !== 1) {
    throw new UsageError(`${file}: the call matches ${shapes.length === 0 ? "no harness shape" : "both harness shapes"}`);
  }
  const harness = shapes[0];
  const spec = CALL_SHAPES[harness];
  const wrong = spec.required.filter((k) => !keys.includes(k)).map((k) => `missing ${k}`)
    .concat(keys.filter((k) => !listed(spec).includes(k)).map((k) => `unlisted ${k}`));
  if (wrong.length > 0) throw new UsageError(`${file}: ${harness} call fields: ${wrong.join(", ")}`);
  const valid = harness === "pi"
    ? isText(call.agent) && isText(call.task) && isText(call.expectedResolution) && call.nested === false
      && Number.isInteger(call.timeout) && call.timeout > 0 && call.timeout <= PI_MAX_TIMEOUT_SECONDS
      && (call.agentScope === undefined || PI_AGENT_SCOPES.includes(call.agentScope))
      && (call.contextMode === undefined) === (call.handoff === undefined)
      && (call.contextMode === undefined || (call.contextMode === "handoff" && isText(call.handoff)))
    : isText(call.description) && isText(call.prompt) && isText(call.subagent_type)
      && isText(call.model) && call.run_in_background === true;
  if (!valid) throw new UsageError(`${file}: ${harness} call field values do not match the assemble_turn.js output`);
  return {
    harness,
    args: harness === "pi" ? { resolution_ref: call.expectedResolution } : { model: call.model },
    deadline: harness === "pi" ? call.timeout : undefined,
    agent: harness === "pi" ? call.agent : call.subagent_type,
    agentScope: harness === "pi" ? call.agentScope : undefined,
    handoff: harness === "pi" ? call.handoff : undefined,
  };
}

class Ledger {
  constructor(records, source) {
    this.records = records;
    this.source = source;
    this.byKey = new Map();
    this.turns = [];
    this.plans = [];
    this.amendments = [];
    this.delegations = [];
    this.attempts = [];
    this.decisions = [];
    this.contracts = [];
  }

  index() {
    for (const { line, entry } of this.records) {
      const record = entry.record;
      if (record === "contract") this.contracts.push({ line, entry });
      else if (record === "plan") this.plans.push({ line, entry });
      else if (record === "turn") this.turns.push({ line, entry });
      else if (record === "amendment") this.amendments.push({ line, entry });
      else if (record === "delegation") this.delegations.push({ line, entry });
      else if (record === "attempt") this.attempts.push({ line, entry });
      else if (record === "decision") this.decisions.push({ line, entry });
    }
    for (const list of [this.plans, this.turns, this.amendments, this.delegations, this.decisions]) {
      for (const { line, entry } of list) {
        const keyField = entry.id !== undefined ? "id" : "key";
        const key = entry[keyField];
        if (this.byKey.has(key)) {
          throw new Refusal(`${this.source}: duplicate key at line ${line}: ${key}`);
        }
        this.byKey.set(key, { line, entry });
      }
    }
  }

  lineOf(key) {
    const found = this.byKey.get(key);
    return found ? found.line : null;
  }

  get(key) {
    const found = this.byKey.get(key);
    return found ? found.entry : null;
  }

  recordOf(key) {
    const found = this.byKey.get(key);
    return found ? found.entry.record : null;
  }
}

function extractLedgerBlock(text, source, locate = false) {
  const lines = text.split("\n");
  const blocks = [];
  let inBlock = false;
  let current = [];
  for (const [index, line] of lines.entries()) {
    if (!inBlock && /^```/.test(line)) {
      inBlock = true;
      current = [];
      continue;
    }
    if (inBlock && /^```/.test(line)) {
      blocks.push({ lines: current, close: index });
      inBlock = false;
      continue;
    }
    if (inBlock) current.push(line);
  }
  const matches = [];
  for (const { lines: block, close } of blocks) {
    const first = block.map((l) => l.trim()).find((l) => l !== "");
    if (!first) continue;
    let parsed;
    try {
      parsed = JSON.parse(first);
    } catch {
      continue;
    }
    if (isObject(parsed) && parsed.record === CONTRACT_FIRST) {
      if (!locate) return block.join("\n");
      matches.push(close);
    }
  }
  if (locate && matches.length === 1 && /^```[ \t]*\r?$/.test(lines[matches[0]])) {
    return lines.slice(0, matches[0]).join("\n").length + 1;
  }
  if (locate && matches.length) throw new Refusal(`${source}: ambiguous or malformed ledger fence`);
  throw new Refusal(`${source}: no JSONL block whose first record is ${CONTRACT_FIRST}`);
}

function readLedger(file, text) {
  try {
    text ??= fs.readFileSync(util.absolutePath(file), "utf8");
  } catch {
    throw new Refusal(`${file}: cannot read`);
  }
  const body = /\.md$/i.test(file) ? extractLedgerBlock(text, file) : text;
  const records = [];
  const lines = body.split("\n");
  for (let index = 0; index < lines.length; index += 1) {
    const trimmed = lines[index].trim();
    if (trimmed === "") continue;
    let entry;
    try {
      entry = JSON.parse(trimmed);
    } catch {
      throw new Refusal(`${file}: unparseable ledger line ${index + 1}`);
    }
    if (!isObject(entry) || typeof entry.record !== "string") {
      throw new Refusal(`${file}: line ${index + 1} is not a record object`);
    }
    records.push({ line: index + 1, entry });
  }
  if (records.length === 0) {
    throw new Refusal(`${file}: empty ledger`);
  }
  const first = records[0].entry;
  if (first.record !== "contract" || first.version !== V2) {
    const version = first.record === "contract" ? first.version : "(no contract record first)";
    throw new Refusal(`${file}: not a ${V2} ledger (first record: ${version})`);
  }
  return new Ledger(records, file);
}

function readEvidenceFile(file, kinds, label, text) {
  try {
    text ??= fs.readFileSync(util.absolutePath(file), "utf8");
  } catch {
    throw new Refusal(`${file}: cannot read`);
  }
  const byKey = new Map();
  const entries = [];
  const lines = text.split("\n");
  for (let index = 0; index < lines.length; index += 1) {
    const trimmed = lines[index].trim();
    if (trimmed === "") continue;
    let entry;
    try {
      entry = JSON.parse(trimmed);
    } catch {
      throw new Refusal(`${file}: unparseable ${label} line ${index + 1}`);
    }
    if (!isObject(entry) || !kinds.includes(entry.record)) {
      throw new Refusal(`${file}: line ${index + 1} is not a ${kinds.join("/")} record`);
    }
    const spec = EVIDENCE_SETS[label][entry.record];
    const extra = Object.keys(entry).filter((k) => !spec.required.includes(k) && !spec.optional.includes(k));
    if (extra.length > 0) {
      throw new Refusal(`${file}: line ${index + 1} ${entry.record} has unlisted keys: ${extra.join(", ")}`);
    }
    for (const key of spec.required) {
      if (!(key in entry)) {
        throw new Refusal(`${file}: line ${index + 1} ${entry.record} misses ${key}`);
      }
    }
    if (byKey.has(entry.key)) {
      throw new Refusal(`${file}: duplicate ${entry.record} key at line ${index + 1}: ${entry.key}`);
    }
    byKey.set(entry.key, entry);
    entries.push({ line: index + 1, entry });
  }
  return { byKey, entries, file };
}

class Checker {
  constructor(ledger, evidence) {
    this.ledger = ledger;
    this.evidence = evidence;
    this.violations = [];
    this.checks = 0;
    this.ccCall = false;
  }

  get runDefault() {
    return recordedDefaultAgent(this.ledger) ?? DEFAULT_AGENT;
  }

  // Claude Code is known from the call's shape (dispatch-check) or from the
  // default_agent only a Claude Code run records.
  get onClaudeCode() {
    return this.ccCall || recordedDefaultAgent(this.ledger) !== undefined;
  }

  violation(where, message) {
    this.violations.push(`${where}: ${message}`);
  }

  check(condition, where, message) {
    this.checks += 1;
    if (!condition) this.violation(where, message);
    return condition;
  }

  fieldSet(entry, where) {
    const spec = FIELD_SETS[entry.record];
    if (!spec) return;
    const present = Object.keys(entry);
    for (const key of present) {
      if (!spec.required.includes(key) && !spec.optional.includes(key)) {
        this.violation(where, `unlisted key: ${key}`);
      }
    }
    for (const key of spec.required) {
      if (!(key in entry)) this.violation(where, `missing key: ${key}`);
    }
    if (spec.optional.includes("amendment_item") && entry.amendment_item !== undefined) {
      if (entry.amendment_ref === null || entry.amendment_ref === undefined) {
        this.violation(where, "amendment_item present without amendment_ref");
      }
    }
  }

  checkSelection(selection, where) {
    const spec = { required: ["source", "request", "scope_ref", "resolution_ref", "resolved_model", "granularity", "thinking"], optional: [] };
    for (const key of Object.keys(selection)) {
      if (!spec.required.includes(key)) this.violation(where, `selection unlisted key: ${key}`);
    }
    for (const key of spec.required) {
      if (!(key in selection)) this.violation(where, `selection missing key: ${key}`);
    }
    if (!SOURCES.includes(selection.source)) {
      this.violation(where, `selection.source not in ${SOURCES.join("|")}: ${selection.source}`);
    }
    if (!GRANULARITIES.includes(selection.granularity)) {
      this.violation(where, `selection.granularity not in ${GRANULARITIES.join("|")}`);
    }
    const thinking = selection.thinking;
    if (!isObject(thinking) || !THINKING_STATES.includes(thinking.state)) {
      this.violation(where, `selection.thinking.state not in ${THINKING_STATES.join("|")}`);
    } else if (thinking.state === "fixed" && typeof thinking.value !== "string") {
      this.violation(where, "selection.thinking fixed without value");
    }
    if (isObject(thinking)) {
      if ("source" in thinking && !SOURCES.includes(thinking.source)) {
        this.violation(where, `selection.thinking.source not in ${SOURCES.join("|")}`);
      }
      if ("request" in thinking && (typeof thinking.request !== "string" || thinking.request.trim() === "")) {
        this.violation(where, "selection.thinking.request must be nonempty wording");
      }
      if (thinking.state === "fixed" && ("source" in thinking || "request" in thinking) && !THINKING_LEVELS.includes(thinking.value)) {
        this.violation(where, `selection.thinking.value not in ${THINKING_LEVELS.join("|")}`);
      }
    }
    if (typeof selection.request !== "string" || selection.request === "") {
      this.violation(where, "selection.request must be the original wording");
    }
    if (typeof selection.scope_ref !== "string") {
      this.violation(where, "selection.scope_ref must be a reference");
    }
  }

  checkDispatchPlan(plan, where) {
    if (isObject(plan) && plan.route === PARENT_ROUTE) {
      const extra = Object.keys(plan).filter((k) => k !== "route");
      if (extra.length > 0) this.violation(where, `a route-parent dispatch_plan carries route alone (got ${extra.join(", ")})`);
      return;
    }
    if (!isObject(plan) || !("route" in plan) || !("args" in plan)) {
      this.violation(where, "dispatch_plan needs route and args");
      return;
    }
    const extra = Object.keys(plan).filter((k) => !["route", "args", "agent", "agent_scope"].includes(k));
    if (extra.length > 0) this.violation(where, `dispatch_plan unlisted keys: ${extra.join(", ")}`);
    if ("agent" in plan && !isText(plan.agent)) {
      this.violation(where, "dispatch_plan.agent must be an agent name");
    }
    if ("agent_scope" in plan && !PI_AGENT_SCOPES.includes(plan.agent_scope)) {
      this.violation(where, `dispatch_plan.agent_scope not in ${PI_AGENT_SCOPES.join("|")}`);
    }
    if (typeof plan.route !== "string" || plan.route === "") {
      this.violation(where, "dispatch_plan.route must be a route name");
    } else if (!NATIVE_ROUTES.includes(plan.route)) {
      this.violation(where, `a v2 dispatch_plan goes only through a native route (got ${plan.route})`);
    }
    this.checkBindingArgs(plan.args, where, "dispatch_plan.args");
  }

  // A route-parent turn is a planned step the parent session does itself: no
  // child, so no mode, model or deadline (delegation-contract.md §5).
  checkParentTurn(entry, where) {
    this.check(entry.kind === "planned", where, `a route-parent turn is a planned turn (got kind ${entry.kind})`);
    for (const field of PARENT_NULL_FIELDS) {
      this.check(entry[field] === null, where, `a route-parent turn has null ${field} (got ${JSON.stringify(entry[field])})`);
    }
    this.check(entry.role === undefined, where, "a route-parent turn has no role");
  }

  // A close turn has the fields append-close and amend-todolist write; its
  // inputs are the planned turns recorded before it that were not superseded.
  checkCloseTurn(entry, where, earlier) {
    const fixed = { step: null, parent: null, inherits: null, rebinds: null, amendment_ref: null,
      mode: CLOSE_MODE, effort: CLOSE_EFFORT, effort_source: CLOSE_EFFORT_SOURCE };
    for (const [field, value] of Object.entries(fixed)) {
      this.check(entry[field] === value, where, `a close turn has ${field} ${JSON.stringify(value)} (got ${JSON.stringify(entry[field])})`);
    }
    this.check(entry.role === undefined, where, "a close turn has no role");
    this.check(typeof entry.key === "string" && PLANNED_KEY.test(entry.key), where, "a close turn's key is a number");
    const plan = entry.dispatch_plan;
    this.check(isObject(plan) && NATIVE_ROUTES.includes(plan.route), where, "a close turn goes through a native route");
    this.check(isObject(plan) && !("agent" in plan) && !("agent_scope" in plan), where, "a close turn names no agent and no agent scope: it runs as the run default agent");
    const expected = closeInputs(earlier);
    this.check(sameJson(entry.inputs, expected), where, `a close turn's inputs are the planned turns before it that no amendment superseded (want ${JSON.stringify(expected)})`);
  }

  // Each plan ends with exactly one close turn: no planned turn of the plan
  // comes after it in the ledger.
  closeTurns() {
    const entries = [];
    const closes = new Map();
    const lastLine = new Map();
    for (const { line, entry } of this.ledger.records) {
      if (entry.record === "turn" && (entry.kind === "planned" || entry.kind === "close")) {
        lastLine.set(entry.plan, line);
        if (entry.kind === "close") {
          closes.set(entry.plan, [...(closes.get(entry.plan) || []), line]);
          this.checkCloseTurn(entry, `line ${line} (turn ${entry.key})`, entries);
        }
      }
      entries.push(entry);
    }
    for (const { line, entry } of this.ledger.plans) {
      const where = `line ${line} (plan ${entry.id})`;
      const own = closes.get(entry.id) || [];
      if (!this.check(own.length === 1, where, `plan ${entry.id} has ${own.length} close turns; it ends with exactly one`)) continue;
      this.check(own[0] === lastLine.get(entry.id), where, `the close turn of plan ${entry.id} is not its last turn: a planned turn follows it at line ${lastLine.get(entry.id)}`);
    }
  }

  checkBindingArgs(args, where, label) {
    if (!isObject(args)) {
      this.violation(where, `${label} must be an object`);
      return null;
    }
    const allowed = ["model", "effort", "resolution_ref"];
    const present = Object.keys(args).filter((k) => allowed.includes(k));
    const extra = Object.keys(args).filter((k) => !allowed.includes(k));
    if (extra.length > 0) this.violation(where, `${label} unlisted keys: ${extra.join(", ")}`);
    this.check(present.length === 1, where, `${label} carries exactly one of model|effort|resolution_ref (got ${present.join(",") || "none"})`);
    return present;
  }

  checkThinkingBinding(selection, args, where, label) {
    const thinking = selection?.thinking;
    if (thinking?.state === "fixed" && ["runtime", "skill"].includes(thinking.source)) {
      this.check(typeof args?.resolution_ref === "string" && args.resolution_ref.trim() !== "", where,
        `${label} must carry resolution_ref for fixed ${thinking.source} thinking`);
    }
  }

  checkBudgetRefs(refs, where) {
    const spec = ["recovery_owner", "decision_owner", "restart_owner"];
    if (!isObject(refs)) {
      this.violation(where, "budget_refs must be an object");
      return;
    }
    const extra = Object.keys(refs).filter((k) => !spec.includes(k));
    if (extra.length > 0) this.violation(where, `budget_refs unlisted keys: ${extra.join(", ")}`);
    for (const key of spec) {
      if (typeof refs[key] !== "string" || refs[key] === "") {
        this.violation(where, `budget_refs.${key} must be a turn key`);
      }
    }
  }

  checkApprovedAgent(plan, where) {
    if (!isObject(plan) || !this.evidence.policy) return;
    if (plan.agent !== undefined && !isText(plan.agent)) return;
    const name = plan.agent ?? this.runDefault;
    const scope = plan.agent_scope ?? null;
    const record = lastAgentRecord(this.evidence.policy, name, scope);
    if (record === undefined) {
      this.check(name === DEFAULT_AGENT, where, `agent ${name} has no agent record in the policy evidence (scope ${scope ?? "omitted"})`);
      if (name === DEFAULT_AGENT && this.onClaudeCode) {
        this.violation(where, `agent ${name} can start a subagent on Claude Code (${agentDelegationProblem(record)}): a plan using it cannot be approved or dispatched`);
      }
      return;
    }
    const problems = agentRecordProblems(record);
    if (problems.length > 0) {
      this.violation(where, `agent record ${record.key} for ${name} is malformed (${problems.join("; ")})`);
      return;
    }
    this.check(record.state !== "not-found", where, `agent ${name} was not found (scope ${scope ?? "omitted"}): a plan using it cannot be approved or dispatched`);
    this.check(!agentCannotWrite(record), where, `agent ${name} cannot write the turn's deliverable: its tools hold no write tool or shell`);
    if (this.onClaudeCode) {
      const reason = agentDelegationProblem(record);
      this.check(reason === null, where, `agent ${name} can start a subagent on Claude Code (${reason}): a plan using it cannot be approved or dispatched`);
    }
  }

  agents() {
    const policy = this.evidence.policy;
    if (!policy) return;
    for (const { line, entry } of policy.entries) {
      if (entry.record !== "agent") continue;
      for (const problem of agentRecordProblems(entry)) {
        this.violation(`${path.basename(policy.file)} line ${line} (agent ${entry.key})`, problem);
      }
    }
    const superseded = new Set(this.ledger.amendments.flatMap(({ entry }) => entry.supersedes || []));
    for (const { line, entry } of this.ledger.turns) {
      if (!superseded.has(entry.key) && !isParentTurn(entry)) this.checkApprovedAgent(entry.dispatch_plan, `line ${line} (turn ${entry.key})`);
    }
  }

  insertedAgents(only) {
    const agentOf = (turn) => ({ name: turn.dispatch_plan.agent ?? this.runDefault, scope: turn.dispatch_plan.agent_scope ?? null });
    const show = ({ name, scope }) => `${name}${scope === null ? "" : ` [${scope}]`}`;
    for (const { line, entry } of this.ledger.turns) {
      if (only !== undefined && entry.key !== only) continue;
      if (!DYNAMIC_KINDS.includes(entry.kind) || typeof entry.key !== "string" || !isObject(entry.dispatch_plan)) continue;
      const where = `line ${line} (turn ${entry.key})`;
      const own = agentOf(entry);
      if (entry.kind === "recovery-debug" || entry.kind === "decision-turn") {
        this.check(own.name === this.runDefault, where, `an inserted ${entry.kind} turn names ${this.runDefault} (got ${show(own)})`);
        continue;
      }
      const originOf = originKey(entry.key);
      if (originOf === entry.key) continue;
      const origin = this.ledger.get(originOf);
      if (origin === null || origin.record !== "turn" || !isObject(origin.dispatch_plan)) continue;
      const inherited = agentOf(origin);
      this.check(own.name === inherited.name && own.scope === inherited.scope, where,
        `an inserted ${entry.kind} turn carries the agent of its origin turn ${origin.key} (${show(own)} vs ${show(inherited)})`);
    }
  }

  structure() {
    const ledger = this.ledger;
    const first = ledger.records[0];
    this.check(first.entry.record === "contract" && first.entry.version === V2, `line ${first.line}`, "first record must be the v2 contract");
    const seenTurnKeys = new Set();
    for (const { line, entry } of ledger.records) {
      const where = `line ${line} (${entry.record})`;
      if (!FIELD_SETS[entry.record]) {
        this.violation(where, "unknown record kind");
        continue;
      }
      this.fieldSet(entry, where);
      if (entry.record === "contract" && "default_agent" in entry && !isText(entry.default_agent)) {
        this.violation(where, "contract.default_agent must be an agent name");
      }
      if (entry.record === "turn") {
        if (typeof entry.key !== "string" || !TURN_KEY.test(entry.key)) {
          this.violation(where, `turn key shape: ${entry.key}`);
        } else if (seenTurnKeys.has(entry.key)) {
          this.violation(where, `duplicate turn key: ${entry.key}`);
        }
        seenTurnKeys.add(entry.key);
        if (entry.kind !== undefined && !KINDS.includes(entry.kind)) {
          this.violation(where, `kind not in ${KINDS.join("|")}: ${entry.kind}`);
        }
        if (entry.effort !== null && entry.effort !== undefined && !EFFORTS.includes(entry.effort)) {
          this.violation(where, `effort not in ${EFFORTS.join("|")}|null: ${entry.effort}`);
        }
        if (!Array.isArray(entry.inputs)) this.violation(where, "inputs must be an array of record keys");
        if (isParentTurn(entry)) {
          this.checkParentTurn(entry, where);
        } else {
          if (!EFFORT_SOURCES.includes(entry.effort_source)) {
            this.violation(where, `effort_source not in ${EFFORT_SOURCES.join("|")}`);
          }
          if ("mode" in entry) this.check(isText(entry.mode), where, "a turn on a native route has a mode (a null mode is a route-parent turn's)");
          if (isObject(entry.selection)) this.checkSelection(entry.selection, where);
          else if ("selection" in entry) this.violation(where, "selection must be an object (a null selection is a route-parent turn's)");
        }
        this.checkDispatchPlan(entry.dispatch_plan, where);
        this.checkThinkingBinding(entry.selection, entry.dispatch_plan?.args, where, "dispatch_plan.args");
        this.checkBudgetRefs(entry.budget_refs, where);
        if (entry.amendment_ref !== null && entry.amendment_ref !== undefined && typeof entry.amendment_item !== "string") {
          this.violation(where, "amendment_item required when amendment_ref is set");
        }
      } else if (entry.record === "plan") {
        if (typeof entry.id !== "string" || !PLAN_ID.test(entry.id)) this.violation(where, `plan id shape: ${entry.id}`);
      } else if (entry.record === "delegation") {
        if (!OWNER_KINDS.includes(entry.owner_kind)) this.violation(where, `owner_kind not in ${OWNER_KINDS.join("|")}`);
        if (entry.owner_kind === "restart-judge" && !JUDGE_OWNER.test(String(entry.owner))) {
          this.violation(where, "restart-judge owner must derive from an attempt stem");
        }
        this.checkBindingArgs(entry.actual_selection_args, where, "actual_selection_args");
        if (typeof entry.route !== "string" || entry.route === "") this.violation(where, "delegation.route must be a route name");
        if ("agent" in entry && !isText(entry.agent)) this.violation(where, "delegation.agent must be an agent name");
      } else if (entry.record === "attempt") {
        if (typeof entry.attempt !== "number" || !Number.isInteger(entry.attempt) || entry.attempt < 1) {
          this.violation(where, "attempt must be a positive integer");
        }
        if (entry.effective_status !== undefined && !EFFECTIVE_STATUS.includes(entry.effective_status)) {
          this.violation(where, `effective_status not in ${EFFECTIVE_STATUS.join("|")}: ${entry.effective_status}`);
        }
        if (entry.reported_status !== null && entry.reported_status !== undefined && !REPORTED_STATUS.includes(entry.reported_status)) {
          this.violation(where, `reported_status not in ${REPORTED_STATUS.join("|")}|null: ${entry.reported_status}`);
        }
        if (EFFECTIVE_ONLY.includes(entry.effective_status) && entry.reported_status !== null) {
          this.violation(where, `${entry.effective_status} is effective-only; reported_status must be null`);
        }
      } else if (entry.record === "amendment") {
        if (!AMENDMENT_CAUSES.includes(entry.cause)) this.violation(where, `cause not in ${AMENDMENT_CAUSES.join("|")}`);
        if (!Array.isArray(entry.supersedes)) this.violation(where, "supersedes must be an array of turn keys");
        if (!Array.isArray(entry.replacements)) {
          this.violation(where, "replacements must be an array");
        } else {
          for (const replacement of entry.replacements) {
            if (!isObject(replacement)) {
              this.violation(where, "each replacement must be an object");
              continue;
            }
            const keys = Object.keys(replacement);
            if (keys.length !== 2 || !keys.includes("key") || !keys.includes("amendment_item")) {
              this.violation(where, `replacement must be exactly {key, amendment_item}: ${JSON.stringify(replacement)}`);
            }
          }
        }
        if (typeof entry.source_sha256 !== "string" || !/^[0-9a-f]{64}$/.test(entry.source_sha256)) {
          this.violation(where, "source_sha256 must be sha256 hex");
        }
      } else if (entry.record === "decision") {
        if (entry.decider !== "human") this.violation(where, "decision record is human-limited");
      }
      this.checks += 1;
    }
  }

  references() {
    const ledger = this.ledger;
    for (const { line, entry } of ledger.turns) {
      const where = `line ${line} (turn ${entry.key})`;
      if (ledger.get(entry.plan) === null || ledger.get(entry.plan).record !== "plan") {
        this.violation(where, `plan reference unresolved: ${entry.plan}`);
      }
      const parentRecords = ["decision-rerun", "recovery-reexecute"].includes(entry.kind) ? ["turn", "decision"] : ["turn"];
      for (const [field, accepted] of [["parent", parentRecords], ["inherits", ["turn"]]]) {
        const value = entry[field];
        if (value !== null && (ledger.get(value) === null || !accepted.includes(ledger.get(value).record))) {
          this.violation(where, `${field} reference unresolved: ${value}`);
        }
      }
      if (Array.isArray(entry.inputs)) {
        for (const input of entry.inputs) {
          if (ledger.get(input) === null || !["turn", "decision"].includes(ledger.get(input).record)) {
            this.violation(where, `inputs reference unresolved: ${input}`);
          }
        }
      }
      if (entry.rebinds !== null && entry.rebinds !== undefined) {
        const target = ledger.get(entry.rebinds);
        if (target === null || target.record !== "turn") {
          this.violation(where, `rebinds reference unresolved: ${entry.rebinds}`);
        }
      }
      if (entry.amendment_ref !== null && entry.amendment_ref !== undefined) {
        const amendment = ledger.get(entry.amendment_ref);
        if (amendment === null || amendment.record !== "amendment") {
          this.violation(where, `amendment_ref unresolved: ${entry.amendment_ref}`);
        }
      }
    }
    for (const { line, entry } of ledger.plans) {
      const where = `line ${line} (plan ${entry.id})`;
      if (entry.replaces !== null && (ledger.get(entry.replaces) === null || ledger.get(entry.replaces).record !== "plan")) {
        this.violation(where, `replaces unresolved: ${entry.replaces}`);
      }
      if (entry.after_turn !== null && (ledger.get(entry.after_turn) === null || ledger.get(entry.after_turn).record !== "turn")) {
        this.violation(where, `after_turn unresolved: ${entry.after_turn}`);
      }
    }
    for (const { line, entry } of ledger.amendments) {
      const where = `line ${line} (amendment ${entry.key})`;
      if (ledger.get(entry.plan) === null || ledger.get(entry.plan).record !== "plan") {
        this.violation(where, `plan unresolved: ${entry.plan}`);
      }
      if (ledger.get(entry.replaces) === null || ledger.get(entry.replaces).record !== "plan") {
        this.violation(where, `replaces unresolved: ${entry.replaces}`);
      }
      if (entry.parent !== null && (ledger.get(entry.parent) === null || !["turn", "decision"].includes(ledger.get(entry.parent).record))) {
        this.violation(where, `parent unresolved: ${entry.parent}`);
      }
      if (entry.after_turn !== null && (ledger.get(entry.after_turn) === null || ledger.get(entry.after_turn).record !== "turn")) {
        this.violation(where, `after_turn unresolved: ${entry.after_turn}`);
      }
      for (const key of entry.supersedes || []) {
        const target = ledger.get(key);
        if (target === null || target.record !== "turn") this.violation(where, `supersedes unresolved: ${key}`);
      }
      for (const replacement of entry.replacements || []) {
        if (!isObject(replacement)) continue;
        const turn = ledger.get(replacement.key);
        if (turn === null || turn.record !== "turn") {
          this.violation(where, `replacement key has no turn record: ${replacement.key}`);
        } else if (turn.amendment_ref !== entry.key || turn.amendment_item !== replacement.amendment_item) {
          this.violation(where, `replacement turn does not carry this amendment_ref/amendment_item: ${replacement.key}`);
        }
      }
    }
    for (const { line, entry } of ledger.delegations) {
      const where = `line ${line} (delegation ${entry.id})`;
      if (entry.owner_kind === "turn" && (ledger.get(entry.owner) === null || ledger.get(entry.owner).record !== "turn")) {
        this.violation(where, `owner turn unresolved: ${entry.owner}`);
      } else if (entry.owner_kind === "turn" && isParentTurn(ledger.get(entry.owner))) {
        this.violation(where, `turn ${entry.owner} is a route-parent step: the parent does it itself and never delegates it`);
      }
      if (ledger.get(entry.plan) === null || ledger.get(entry.plan).record !== "plan") {
        this.violation(where, `plan unresolved: ${entry.plan}`);
      }
      if (this.evidence.approvals) {
        this.check(this.evidence.approvals.byKey.has(entry.approval_ref), where, `approval_ref unresolved: ${entry.approval_ref}`);
      }
      if (this.evidence.resolutions) {
        this.check(this.evidence.resolutions.byKey.has(entry.resolution_ref), where, `resolution_ref unresolved: ${entry.resolution_ref}`);
      }
      if (this.evidence.policy) {
        this.check(this.evidence.policy.byKey.has(entry.policy_ref), where, `policy_ref unresolved: ${entry.policy_ref}`);
      }
    }
    for (const { line, entry } of ledger.attempts) {
      const where = `line ${line} (attempt ${entry.turn}-${entry.attempt})`;
      if (ledger.get(entry.turn) === null || ledger.get(entry.turn).record !== "turn") {
        this.violation(where, `turn unresolved: ${entry.turn}`);
      }
      if (isParentTurn(ledger.get(entry.turn))) {
        this.check(entry.delegation_id === null, where, "a route-parent attempt has no delegation (delegation_id null)");
        continue;
      }
      const delegation = ledger.get(entry.delegation_id);
      if (delegation === null || delegation.record !== "delegation") {
        this.violation(where, `delegation_id unresolved: ${entry.delegation_id}`);
      }
    }
    for (const { line, entry } of ledger.decisions) {
      const where = `line ${line} (decision ${entry.key})`;
      if (ledger.get(entry.parent) === null || ledger.get(entry.parent).record !== "turn") {
        this.violation(where, `parent unresolved: ${entry.parent}`);
      }
    }
  }

  lineage() {
    const ledger = this.ledger;
    for (const { line, entry } of ledger.turns) {
      const where = `line ${line} (turn ${entry.key})`;
      const kind = entry.kind;
      const isDynamic = DYNAMIC_KINDS.includes(kind);
      const planned = kind === "planned";
      if (planned && (entry.parent !== null || entry.inherits !== null)) {
        this.violation(where, "a planned turn has null parent/inherits");
      }
      if (isDynamic && entry.parent === null) {
        this.violation(where, "a dynamic turn needs its loop parent");
      }
      if (isDynamic && typeof entry.key === "string") {
        const origin = ledger.get(originKey(entry.key));
        if (origin !== null && origin.record === "turn" && isParentTurn(origin)) {
          this.violation(where, `turn ${origin.key} is a route-parent step, which takes no inserted turn`);
        }
      }
      if (entry.rebinds !== null && entry.rebinds !== undefined) {
        if (entry.amendment_ref === null || entry.amendment_ref === undefined) {
          this.violation(where, "a rebind goes through an amendment (amendment_ref required)");
        }
        const target = ledger.get(entry.rebinds);
        if (target !== null && target.record === "turn") {
          const old = target;
          this.check(kind === old.kind, where, `rebind keeps kind (${old.kind} -> ${kind})`);
          this.check(entry.mode === old.mode, where, "rebind keeps mode");
          this.check(entry.role === old.role, where, "rebind keeps role");
          this.check(entry.step === old.step, where, "rebind keeps the step's own work text");
          this.check(sameJson(entry.budget_refs, old.budget_refs), where, "rebind keeps budget_refs from the origin turn");
          this.check((entry.dispatch_plan?.agent ?? this.runDefault) === (old.dispatch_plan?.agent ?? this.runDefault)
            && (entry.dispatch_plan?.agent_scope ?? null) === (old.dispatch_plan?.agent_scope ?? null), where, "rebind keeps the agent and agent scope");
          this.check(entry.plan !== old.plan, where, "a rebind's turn belongs to the new plan");
          this.check(entry.parent === this.mappedParent(old, entry), where, "rebind keeps the loop parent (mapped within the replacement tail)");
        }
      }
    }
    const rebindTargets = new Map();
    for (const { line, entry } of ledger.turns) {
      if (entry.rebinds === null || entry.rebinds === undefined) continue;
      if (rebindTargets.has(entry.rebinds)) {
        this.violation(`line ${line} (turn ${entry.key})`, `branching successors rebind one target: ${entry.rebinds} already rebound at line ${rebindTargets.get(entry.rebinds)}`);
      }
      rebindTargets.set(entry.rebinds, line);
    }
    for (const { line, entry } of ledger.turns) {
      const seen = new Set();
      let cursor = entry;
      while (cursor !== null && cursor.rebinds !== null && cursor.rebinds !== undefined) {
        if (seen.has(cursor.key)) {
          this.violation(`line ${line} (turn ${entry.key})`, `rebinds chain is cyclic at ${cursor.key}`);
          break;
        }
        seen.add(cursor.key);
        const next = ledger.get(cursor.rebinds);
        if (next === null || next.record !== "turn") break;
        cursor = next;
      }
    }
  }

  mappedParent(oldTurn, newTurn) {
    const amendment = newTurn.amendment_ref ? this.ledger.get(newTurn.amendment_ref) : null;
    if (!amendment || amendment.record !== "amendment") return oldTurn.parent;
    const supersedes = amendment.supersedes || [];
    const replacements = amendment.replacements || [];
    const index = supersedes.indexOf(oldTurn.parent);
    if (oldTurn.parent !== null && index >= 0 && isObject(replacements[index])) {
      return replacements[index].key;
    }
    return oldTurn.parent;
  }

  budgets() {
    const ledger = this.ledger;
    for (const { line, entry } of ledger.turns) {
      const where = `line ${line} (turn ${entry.key})`;
      const refs = entry.budget_refs;
      if (!isObject(refs) || typeof refs.recovery_owner !== "string") continue;
      const isDynamic = DYNAMIC_KINDS.includes(entry.kind);
      if (entry.rebinds !== null && entry.rebinds !== undefined) continue;
      if (isDynamic) {
        const origin = originKey(entry.key);
        this.check(refs.recovery_owner === origin && refs.decision_owner === origin, where, "dynamic turn charges recovery/decision to its originating turn");
        this.check(refs.restart_owner === entry.key, where, "dynamic turn owns its restart budget");
      } else {
        this.check(refs.recovery_owner === entry.key && refs.decision_owner === entry.key && refs.restart_owner === entry.key, where, "first-appearance planned turn owns all three budgets");
      }
    }
  }

  planTurnKeys(planEntry) {
    const isInitial = planEntry.replaces === null;
    const keys = [];
    for (const { entry } of this.ledger.turns) {
      if (entry.plan !== planEntry.id) continue;
      if (isInitial) {
        if ((entry.kind === "planned" || entry.kind === "close") && (entry.amendment_ref === null || entry.amendment_ref === undefined) && (entry.rebinds === null || entry.rebinds === undefined)) {
          keys.push(entry.key);
        }
      } else if ((entry.amendment_ref !== null && entry.amendment_ref !== undefined) || entry.kind === "close") {
        keys.push(entry.key);
      }
    }
    return keys;
  }

  approvals() {
    const evidence = this.evidence;
    if (!evidence.approvals) return;
    const ledger = this.ledger;
    for (const { line, entry } of ledger.plans) {
      const where = `line ${line} (plan ${entry.id})`;
      const approval = evidence.approvals.byKey.get(entry.approval_ref);
      if (!approval) {
        this.violation(where, `approval_ref unresolved in approvals evidence: ${entry.approval_ref}`);
        continue;
      }
      if (!APPROVAL_KINDS.includes(approval.kind)) {
        this.violation(where, `approval kind not in ${APPROVAL_KINDS.join("|")}: ${approval.kind}`);
        continue;
      }
      if (approval.kind === "auto-invocation") {
        this.check(typeof approval.event_ref === "string" && approval.event_ref !== "", where, "auto-invocation carries the original invocation event reference");
        this.check(AUTO_FLAG.test(String(approval.event_ref)), where, "auto-invocation event_ref must contain the invocation's --auto");
        if (evidence.resolutions) {
          for (const key of this.planTurnKeys(entry)) {
            const turn = ledger.get(key);
            if (!turn || turn.record !== "turn" || !isObject(turn.selection)) continue;
            const resolution = evidence.resolutions.byKey.get(turn.selection.resolution_ref);
            this.check(resolution !== undefined && resolution.match === "exact", where, `auto-invocation needs exact resolution for ${key} (got ${resolution ? resolution.match : "unresolved"})`);
          }
        }
      } else if (approval.kind === "user-plan") {
        this.check(typeof approval.event_ref === "string" && approval.event_ref !== "", where, "user-plan carries the original approval event reference");
      } else if (approval.kind === "derived") {
        const parent = evidence.approvals.byKey.get(approval.parent_approval_ref);
        this.check(parent !== undefined, where, `derived parent approval unresolved: ${approval.parent_approval_ref}`);
      }
      if (entry.contingency_policy_ref !== null && entry.contingency_policy_ref !== undefined) {
        const contingency = evidence.approvals.byKey.get(entry.contingency_policy_ref);
        this.check(contingency !== undefined && contingency.record === "contingency", where, `contingency_policy_ref unresolved: ${entry.contingency_policy_ref}`);
      }
    }
  }

  evidenceRequirements() {
    const evidence = this.evidence;
    if (!evidence.approvals && this.ledger.plans.length > 0) {
      this.violation("evidence", "approval evidence required (--approvals): plan approval bindings unverifiable without it");
    }
    if (!evidence.resolutions && this.ledger.turns.length > 0) {
      this.violation("evidence", "resolution evidence required (--resolutions): source and match rules unverifiable without it");
    }
    if (!evidence.policy && this.ledger.delegations.length > 0) {
      this.violation("evidence", "policy evidence required (--policy): route availability rule unverifiable without it");
    }
  }

  insertions() {
    const evidence = this.evidence;
    if (!evidence.approvals) return;
    const ledger = this.ledger;
    for (const { line, entry } of ledger.turns) {
      if (!DYNAMIC_KINDS.includes(entry.kind)) continue;
      if (entry.amendment_ref !== null && entry.amendment_ref !== undefined) continue;
      const where = `line ${line} (turn ${entry.key})`;
      const plan = ledger.get(entry.plan);
      if (!plan || plan.record !== "plan") continue;
      const contingencyRef = plan.contingency_policy_ref;
      if (contingencyRef === null || contingencyRef === undefined) {
        this.violation(where, `dynamic insertion requires the plan's approved contingency policy (plan ${plan.id} has none)`);
        continue;
      }
      const contingency = evidence.approvals.byKey.get(contingencyRef);
      if (!contingency || contingency.record !== "contingency") {
        this.violation(where, `contingency policy unresolved: ${contingencyRef}`);
        continue;
      }
      this.check(Array.isArray(contingency.allowed_kinds) && contingency.allowed_kinds.includes(entry.kind), where, `insertion kind not allowed by the contingency policy: ${entry.kind}`);
      for (const { line: delegationLine, entry: delegation } of ledger.delegations) {
        if (delegation.owner_kind !== "turn" || delegation.owner !== entry.key) continue;
        const dWhere = `line ${delegationLine} (delegation ${delegation.id})`;
        const covering = evidence.approvals.byKey.get(delegation.approval_ref);
        if (!covering || covering.kind !== "derived" || covering.contingency_ref !== contingencyRef) {
          this.violation(dWhere, `an insertion's delegation carries the covering derived approval (got ${delegation.approval_ref}, want a derived approval with contingency_ref ${contingencyRef})`);
          continue;
        }
        this.checkDerivedChain(covering, dWhere);
      }
    }
  }

  checkDerivedChain(approval, where) {
    const seen = new Set();
    let cursor = approval;
    while (cursor && cursor.kind === "derived") {
      if (seen.has(cursor.key)) {
        this.violation(where, `derived approval chain is cyclic at ${cursor.key}`);
        return;
      }
      seen.add(cursor.key);
      const parent = this.evidence.approvals.byKey.get(cursor.parent_approval_ref);
      if (!parent) {
        this.violation(where, `derived parent approval unresolved: ${cursor.parent_approval_ref}`);
        return;
      }
      if (!APPROVAL_KINDS.includes(parent.kind)) {
        this.violation(where, `derived parent kind invalid: ${parent.kind}`);
        return;
      }
      cursor = parent;
    }
  }

  sources() {
    const evidence = this.evidence;
    if (!evidence.resolutions) return;
    for (const { line, entry } of this.ledger.turns) {
      const where = `line ${line} (turn ${entry.key})`;
      if (!isObject(entry.selection)) continue;
      const resolution = evidence.resolutions.byKey.get(entry.selection.resolution_ref);
      if (!resolution) continue;
      this.check(MATCH_KINDS.includes(resolution.match), where, `resolution match kind not in ${MATCH_KINDS.join("|")}: ${resolution.match}`);
      if (entry.selection.source === "skill") {
        this.check(ENV_FALL_THROUGH.includes(resolution.observed_state), where, `skill default requires environment state ${ENV_FALL_THROUGH.join("|")} (got ${resolution.observed_state})`);
      } else if (entry.selection.source === "environment") {
        this.check(resolution.observed_state === ENV_CONFIGURED, where, `environment source requires observed_state ${ENV_CONFIGURED} (got ${resolution.observed_state})`);
      }
      this.check(resolution.turn === entry.key, where, "resolution record names its turn");
      this.check(resolution.source === entry.selection.source, where, "resolution source agrees with the selection");
    }
    if (evidence.policy) {
      for (const { line, entry } of this.ledger.delegations) {
        const where = `line ${line} (delegation ${entry.id})`;
        this.check(NATIVE_ROUTES.includes(entry.route), where, `a v2 delegation goes only through a native route (got ${entry.route})`);
        const policy = evidence.policy.byKey.get(entry.policy_ref);
        if (!policy) continue;
        this.check(POLICY_REF_RECORDS.includes(policy.record), where, `policy_ref must name a route-policy record (got ${policy.record})`);
        if (policy.record !== "route-policy") continue;
        if (ROUTE_STATES_CURRENT.includes(policy.state)) {
          this.check(policy.state === "available", where, `delegation only on an available native route (got ${policy.state})`);
          this.check(NATIVE_ROUTES.includes(policy.route), where, `route-policy names a non-native route: ${policy.route}`);
        } else {
          this.check(ROUTE_STATES_LEGACY.includes(policy.state), where, `route-policy state not recognized: ${policy.state}`);
        }
      }
    }
  }

  conversion() {
    const ledger = this.ledger;
    const attemptsByDelegation = new Map();
    for (const attempt of ledger.attempts) {
      const id = attempt.entry.delegation_id;
      if (!attemptsByDelegation.has(id)) attemptsByDelegation.set(id, attempt);
    }
    for (const { line, entry } of ledger.delegations) {
      const where = `line ${line} (delegation ${entry.id})`;
      if (entry.owner_kind === "restart-judge") {
        this.check(!attemptsByDelegation.has(entry.id), where, "a judge delegation creates no attempt");
        continue;
      }
      this.check(attemptsByDelegation.has(entry.id), where, "a turn delegation has at least one attempt");
    }
    for (const { line, entry } of ledger.attempts) {
      if (!isParentTurn(ledger.get(entry.turn))) continue;
      const where = `line ${line} (attempt ${entry.turn}-${entry.attempt})`;
      this.check(entry.reported_status === null, where, "a route-parent attempt has no child report (reported_status null)");
      this.check(PARENT_ATTEMPT_STATUS.includes(entry.effective_status), where,
        `a route-parent attempt's effective_status is ${PARENT_ATTEMPT_STATUS.join("|")} (got ${entry.effective_status})`);
    }
    const judgeOwners = new Map();
    for (const { line, entry } of ledger.delegations) {
      if (entry.owner_kind !== "restart-judge") continue;
      if (judgeOwners.has(entry.owner)) {
        this.violation(`line ${line} (delegation ${entry.id})`, `one judge per attempt: ${entry.owner} already judged at line ${judgeOwners.get(entry.owner)}`);
      }
      judgeOwners.set(entry.owner, line);
    }
    for (const { line, entry } of ledger.attempts) {
      const where = `line ${line} (attempt ${entry.turn}-${entry.attempt})`;
      const delegation = ledger.get(entry.delegation_id);
      const turn = ledger.get(entry.turn);
      if (!delegation || delegation.record !== "delegation" || !turn || turn.record !== "turn") continue;
      const started = entry.reported_status !== null;
      this.check(started || ["blocked", "aborted", "stale-plan"].includes(entry.effective_status), where, `reported_status null only on the unstarted paths (got ${entry.effective_status})`);
      if (delegation.owner_kind === "turn") {
        this.check(delegation.owner === entry.turn, where, "delegation owner agrees with the attempt's turn");
      }
      const selection = turn.selection;
      const binding = delegation.actual_selection_args;
      if (binding && binding.model !== undefined) {
        this.check(selection.resolved_model !== null && binding.model === selection.resolved_model, where, "actual model must equal the approved resolution");
      } else if (binding && binding.effort !== undefined) {
        this.check(turn.effort !== null && binding.effort === turn.effort, where, "actual effort must equal the turn's effort");
      } else if (binding && binding.resolution_ref !== undefined) {
        const planned = plannedHostRef(turn);
        if (planned !== undefined) this.check(binding.resolution_ref === planned, where, "actual resolution_ref must equal the planned one");
      }
      if (turn.dispatch_plan && turn.dispatch_plan.route !== undefined) {
        this.check(delegation.route === turn.dispatch_plan.route, where, "delegation route agrees with dispatch_plan");
      }
    }
    const lastAttemptOfTurn = new Map();
    for (const { entry } of ledger.attempts) {
      lastAttemptOfTurn.set(entry.turn, entry);
    }
    for (const { line, entry } of ledger.attempts) {
      if (entry.effective_status !== "stale-plan") continue;
      const where = `line ${line} (attempt ${entry.turn}-${entry.attempt})`;
      const delegation = ledger.get(entry.delegation_id);
      if (delegation && delegation.record === "delegation") {
        this.check(delegation.reported_model === null, where, "a stale-plan attempt reports no model");
        this.check(delegation.reported_thinking === null, where, "a stale-plan attempt reports no thinking");
      }
      const later = lastAttemptOfTurn.get(entry.turn);
      this.check(later === entry, where, `no attempt after stale-plan on the same key (${entry.turn})`);
      this.staleLineage(entry.turn, line, where);
    }
    for (const { line, entry } of ledger.delegations) {
      if (entry.owner_kind !== "turn") continue;
      const turn = ledger.get(entry.owner);
      if (!turn || turn.record !== "turn" || isParentTurn(turn)) continue;
      const where = `line ${line} (delegation ${entry.id})`;
      this.checkThinkingBinding(turn.selection, entry.actual_selection_args, where, "actual_selection_args");
      const approvedAgent = turn.dispatch_plan?.agent ?? this.runDefault;
      const actualAgent = entry.agent ?? this.runDefault;
      this.check(actualAgent === approvedAgent, where, `delegation agent differs from the approved dispatch_plan agent (${actualAgent} vs ${approvedAgent})`);
      this.reportContradictionDelegation(entry, turn, attemptsByDelegation.get(entry.id), where);
    }
  }

  reportContradictionDelegation(delegationEntry, turnEntry, attempt, where) {
    const selection = turnEntry.selection;
    const status = attempt?.entry.effective_status;
    if (delegationEntry.reported_model !== null && selection.resolved_model !== null && delegationEntry.reported_model !== selection.resolved_model) {
      this.check(status === "blocked", where, `reported model contradicts the approved resolution: turn must be blocked (got ${status ?? "no attempt"})`);
      if (attempt) this.noFurtherWork(turnEntry.key, attempt.line, where, "reported model contradiction");
    }
    const reported = delegationEntry.reported_thinking;
    const approved = selection.thinking;
    const reportedLevel = THINKING_LEVELS.includes(reported) ? reported
      : isObject(reported) && reported.state === "fixed" ? reported.value : null;
    if (reportedLevel !== null && isObject(approved) && approved.state === "fixed" && reportedLevel !== approved.value) {
      this.check(status === "blocked", where, "reported thinking contradicts the approved fixed thinking: turn must be blocked");
      if (attempt) this.noFurtherWork(turnEntry.key, attempt.line, where, "reported thinking contradiction");
    }
  }

  noFurtherWork(turnKey, anchor, where, why) {
    const ledger = this.ledger;
    for (const { line, entry } of ledger.attempts) {
      if (entry.turn === turnKey && line > anchor) {
        this.violation(where, `${why}: later attempt on ${turnKey} at line ${line}`);
      }
    }
    for (const { line, entry } of ledger.turns) {
      if (entry.rebinds === turnKey) {
        this.violation(where, `${why}: ${entry.key} rebinds the started turn ${turnKey}`);
      }
      const touches = entry.parent === turnKey || entry.inherits === turnKey || (Array.isArray(entry.inputs) && entry.inputs.includes(turnKey));
      if (touches && DYNAMIC_KINDS.includes(entry.kind)) {
        const covered = ledger.amendments.some(({ entry: amendment }) => amendment.supersedes.includes(turnKey));
        this.check(covered, where, `${why}: dynamic successor ${entry.key} of ${turnKey} needs an amendment superseding it`);
      }
    }
  }

  staleLineage(turnKey, staleLine, where) {
    const ledger = this.ledger;
    const coveredBy = ledger.amendments.filter(({ entry }) => entry.supersedes.includes(turnKey));
    if (coveredBy.length > 0) return;
    for (const { line, entry } of ledger.turns) {
      if (line <= staleLine) continue;
      const touches = entry.parent === turnKey || entry.inherits === turnKey || (Array.isArray(entry.inputs) && entry.inputs.includes(turnKey));
      if (touches && DYNAMIC_KINDS.includes(entry.kind)) {
        this.violation(where, `stale-plan ${turnKey}: dynamic successor ${entry.key} at line ${line} without an amendment superseding it`);
      }
    }
  }

  amendments() {
    const ledger = this.ledger;
    const supersededEarlier = new Set();
    const STARTED = ["ok", "failed", "needs-human", "needs-decision"];
    const isExecuted = (turnKey) => ledger.attempts.some(({ entry }) => entry.turn === turnKey && STARTED.includes(entry.effective_status));
    for (const { line, entry } of ledger.amendments) {
      const where = `line ${line} (amendment ${entry.key})`;
      const oldPlan = entry.replaces;
      const unexecuted = new Set();
      for (const { line: turnLine, entry: turn } of ledger.turns) {
        if (turn.plan !== oldPlan || turnLine >= line) continue;
        if (supersededEarlier.has(turn.key)) continue;
        if (!isExecuted(turn.key)) unexecuted.add(turn.key);
      }
      const supersedes = new Set(entry.supersedes || []);
      for (const key of supersedes) {
        if (!unexecuted.has(key)) {
          this.violation(where, `supersedes names a key that is not an unexecuted turn of ${oldPlan}: ${key}`);
        }
      }
      for (const key of unexecuted) {
        if (!supersedes.has(key)) {
          this.violation(where, `incomplete tail: unexecuted turn ${key} of ${oldPlan} is not superseded`);
        }
      }
      for (const key of supersedes) supersededEarlier.add(key);
      for (const { line: attemptLine, entry: attempt } of ledger.attempts) {
        if (attemptLine > line && supersedes.has(attempt.turn)) {
          this.violation(`line ${attemptLine} (attempt ${attempt.turn}-${attempt.attempt})`, `attempt for a superseded turn (${attempt.turn})`);
        }
      }
      const replacementKeys = new Set();
      for (const replacement of entry.replacements || []) {
        if (!isObject(replacement)) continue;
        if (replacementKeys.has(replacement.key)) {
          this.violation(where, `duplicate replacement key: ${replacement.key}`);
        }
        replacementKeys.add(replacement.key);
        const turn = ledger.get(replacement.key);
        if (turn && turn.record === "turn" && turn.plan !== entry.plan) {
          this.violation(where, `replacement ${replacement.key} belongs to plan ${turn.plan}, not ${entry.plan}`);
        }
      }
    }
  }

  amendmentApprovals() {
    const evidence = this.evidence;
    if (!evidence.approvals) return;
    const ledger = this.ledger;
    for (const { line, entry } of ledger.amendments) {
      if (entry.cause !== "todolist" || entry.parent === null) continue;
      const where = `line ${line} (amendment ${entry.key})`;
      const plan = ledger.get(entry.plan);
      const parent = ledger.get(entry.parent);
      if (plan === null || plan.record !== "plan" || parent === null) continue;
      const approval = evidence.approvals.byKey.get(plan.approval_ref);
      if (approval === undefined || approval.record !== "approval") continue;
      const other = ledger.plans.find(({ entry: candidate }) => candidate !== plan && candidate.approval_ref === plan.approval_ref);
      this.check(other === undefined, where, `tail approval ${approval.key} is also the approval of plan ${other ? other.entry.id : "(none)"}`);
      const tokens = typeof approval.event_ref === "string" ? approval.event_ref.split(/[^\w-]+/) : [];
      this.check(tokens.includes(entry.parent), where, `tail approval ${approval.key} event_ref does not name the amendment parent ${entry.parent}`);
      this.check(tokens.includes(entry.source_sha256), where, `tail approval ${approval.key} event_ref does not name the amendment source_sha256`);
      if (parent.record === "decision") {
        this.check(approval.kind === "user-plan", where, `a human decision parent needs a user-plan approval (got ${approval.kind})`);
      } else if (parent.record === "turn") {
        const replaced = ledger.get(entry.replaces);
        const rooted = approval.kind === "derived" && replaced !== null && replaced.record === "plan" && approval.parent_approval_ref === replaced.approval_ref;
        this.check(rooted || approval.kind === "user-plan", where, `a decision-turn parent needs a derived approval of the replaced plan's approval or a user-plan approval (got ${approval.kind}, parent_approval_ref ${approval.parent_approval_ref})`);
      }
    }
  }

  // A planned turn's integer step is the item that lists the turn in
  // <plan>-task-sources.json beside the ledger. Read-only; a table that is
  // absent, unreadable or not in that shape, and a non-integer step, are skipped.
  stepSources(only) {
    const run = path.dirname(util.absolutePath(this.ledger.source));
    const tables = new Map();
    for (const { line, entry } of this.ledger.turns) {
      if (only !== undefined && entry.key !== only) continue;
      if (entry.kind !== "planned" || !Number.isInteger(entry.step)) continue;
      const name = `${entry.plan}-task-sources.json`;
      if (!tables.has(name)) {
        const table = util.readJson(path.join(run, name));
        const usable = table !== null && Array.isArray(table.items)
          && table.items.every((row) => isObject(row) && Array.isArray(row.turns));
        tables.set(name, usable ? table : null);
      }
      const table = tables.get(name);
      if (table === null) continue;
      const owners = table.items.filter((row) => row.turns.includes(entry.key)).map((row) => row.item);
      this.check(owners.length === 1 && owners[0] === entry.step, `line ${line} (turn ${entry.key})`,
        `step ${entry.step} does not match ${name} (items listing ${entry.key}: ${owners.length ? owners.join(", ") : "none"})`);
    }
  }

  // A dynamic turn's integer step is the integer step of its originating
  // turn (its key without the trailing letters). A key without letters, an
  // origin that is absent or not a turn, a key that is not text, and a
  // non-integer step on either side are skipped.
  dynamicSteps(only) {
    for (const { line, entry } of this.ledger.turns) {
      if (only !== undefined && entry.key !== only) continue;
      if (!DYNAMIC_KINDS.includes(entry.kind) || !Number.isInteger(entry.step)) continue;
      if (typeof entry.key !== "string") continue;
      const originOf = originKey(entry.key);
      if (originOf === entry.key) continue;
      const origin = this.ledger.get(originOf);
      if (origin === null || origin.record !== "turn" || !Number.isInteger(origin.step)) continue;
      this.check(entry.step === origin.step, `line ${line} (turn ${entry.key})`,
        `step ${entry.step} does not match origin turn ${origin.key} (step ${origin.step})`);
    }
  }

  // A todolist-replacement turn's integer step is the item it carries as
  // amendment_item. A rebind, an amendment of another cause or one the ledger
  // lacks, and a non-integer step are skipped.
  replacementSteps(only) {
    for (const { line, entry } of this.ledger.turns) {
      if (only !== undefined && entry.key !== only) continue;
      if (entry.kind !== "planned" || !Number.isInteger(entry.step)) continue;
      if (entry.rebinds !== null && entry.rebinds !== undefined) continue;
      if (entry.amendment_ref === null || entry.amendment_ref === undefined) continue;
      const amendment = this.ledger.get(entry.amendment_ref);
      if (amendment === null || amendment.record !== "amendment" || amendment.cause !== "todolist") continue;
      this.check(String(entry.step) === entry.amendment_item, `line ${line} (turn ${entry.key})`,
        `step ${entry.step} does not match amendment_item ${JSON.stringify(entry.amendment_item)}`);
    }
  }

  deadlines() {
    const { turns, delegations, attempts } = this.ledger;
    for (const list of [turns, delegations]) {
      for (const { line, entry } of list) {
        const where = `line ${line} (${entry.record} ${entry.key ?? entry.id})`;
        if (entry.deadline === undefined || (entry.record === "turn" && isParentTurn(entry))) continue;
        this.check(Number.isInteger(entry.deadline) && entry.deadline > 0 && entry.deadline <= PI_MAX_TIMEOUT_SECONDS, where,
          `deadline must be a whole number of seconds from 1 to ${PI_MAX_TIMEOUT_SECONDS}`);
      }
    }
    const lastOfTurn = new Map();
    const seen = new Set();
    for (const { line, entry } of attempts) {
      const where = `line ${line} (attempt ${entry.turn}-${entry.attempt})`;
      const delegation = this.ledger.get(entry.delegation_id);
      const turn = this.ledger.get(entry.turn);
      if (!delegation || delegation.record !== "delegation" || !turn || turn.record !== "turn") continue;
      const first = !seen.has(entry.turn);
      seen.add(entry.turn);
      const previous = lastOfTurn.get(entry.turn);
      if (Number.isInteger(delegation.deadline)) lastOfTurn.set(entry.turn, delegation.deadline);
      if (!Number.isInteger(delegation.deadline)) continue;
      if (first) {
        if (Number.isInteger(turn.deadline)) {
          this.check(delegation.deadline === turn.deadline, where,
            `the first attempt's deadline (${delegation.deadline}) must equal the turn's approved deadline (${turn.deadline})`);
        }
      } else if (previous !== undefined) {
        this.check(delegation.deadline === previous, where,
          `a re-run's deadline (${delegation.deadline}) must equal the previous attempt's (${previous})`);
      }
    }
  }

  run() {
    this.evidenceRequirements();
    this.structure();
    this.references();
    this.deadlines();
    this.lineage();
    this.budgets();
    this.approvals();
    this.insertions();
    this.sources();
    this.insertedAgents();
    this.agents();
    this.closeTurns();
  }

  runAudit() {
    this.run();
    this.conversion();
    this.amendments();
    this.amendmentApprovals();
    this.stepSources();
    this.dynamicSteps();
    this.replacementSteps();
  }
}

function printViolations(checker) {
  const shown = checker.violations.slice(0, MAX_PRINTED_VIOLATIONS);
  for (const line of shown) process.stdout.write(`VIOLATION ${line}\n`);
  if (checker.violations.length > shown.length) {
    process.stdout.write(`VIOLATION ... ${checker.violations.length - shown.length} more\n`);
  }
  process.stdout.write(`FAILED ${checker.violations.length} violation(s), ${checker.checks} checks\n`);
}

function evidenceFromFlags(flags, snapshot = {}) {
  const evidence = {};
  if (flags.approvals) evidence.approvals = readEvidenceFile(flags.approvals, ["approval", "contingency"], "approvals", snapshot.approvals);
  if (flags.resolutions) evidence.resolutions = readEvidenceFile(flags.resolutions, ["resolution"], "resolutions", snapshot.resolutions);
  if (flags.policy) evidence.policy = readEvidenceFile(flags.policy, ["permission", "route-policy", "env-model-setting", "agent"], "policy", snapshot.policy);
  return evidence;
}

function opValidate(args) {
  const { flags } = parseArguments(args, ["file", "approvals", "resolutions", "policy"]);
  const ledger = readLedger(requireFlag(flags, "file"));
  ledger.index();
  const evidence = evidenceFromFlags(flags);
  const checker = new Checker(ledger, evidence);
  checker.run();
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  process.stdout.write(`OK validate records=${ledger.records.length} plans=${ledger.plans.length} turns=${ledger.turns.length} delegations=${ledger.delegations.length} attempts=${ledger.attempts.length} checks=${checker.checks}\n`);
  return 0;
}

function opAudit(args) {
  const { flags } = parseArguments(args, ["file", "approvals", "resolutions", "policy"]);
  const ledger = readLedger(requireFlag(flags, "file"));
  ledger.index();
  const evidence = evidenceFromFlags(flags);
  const checker = new Checker(ledger, evidence);
  checker.runAudit();
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  process.stdout.write(`OK audit records=${ledger.records.length} plans=${ledger.plans.length} turns=${ledger.turns.length} delegations=${ledger.delegations.length} attempts=${ledger.attempts.length} checks=${checker.checks}\n`);
  return 0;
}

function sameTodolistCheck(checker, ledger, evidence, file) {
  const plan = initialPlanOf(ledger);
  if (plan === undefined || typeof plan.id !== "string") return;
  const run = path.dirname(file);
  const table = util.readJson(path.join(run, `${plan.id}-task-sources.json`));
  if (table === null || !isObject(table.source) || !isText(todolistKey(table.source))) return;
  const others = sameTodolistRuns(run, todolistKey(table.source));
  if (others.length === 0) return;
  const approval = evidence.approvals === undefined ? undefined : evidence.approvals.byKey.get(plan.approval_ref);
  const shown = approval !== undefined && approval.kind !== "auto-invocation" ? shownSameTodolist(run, plan.id) : "";
  const haystack = `, ${shown}, `;
  const fold = (text) => (process.platform === "win32" ? text.toLowerCase() : text);
  for (const other of others) {
    if (!fold(haystack).includes(fold(`, ${other}, `))) checker.violation("same-todolist", other);
  }
}

function opDispatchCheck(args) {
  const { flags } = parseArguments(args, ["file", "turn", "call", "approvals", "resolutions", "policy", "deadline"]);
  const file = requireFlag(flags, "file");
  const turnKey = requireFlag(flags, "turn");
  if (!TURN_KEY.test(turnKey)) throw new UsageError(`invalid turn key: ${turnKey}`);
  const callFile = requireFlag(flags, "call");
  const call = readCall(callFile);
  let flagDeadline;
  if (flags.deadline !== undefined) {
    if (!/^[0-9]+$/.test(flags.deadline) || Number(flags.deadline) < 1 || Number(flags.deadline) > PI_MAX_TIMEOUT_SECONDS) {
      throw new UsageError(`--deadline must be a whole number of seconds from 1 to ${PI_MAX_TIMEOUT_SECONDS}`);
    }
    flagDeadline = Number(flags.deadline);
  }
  const route = NATIVE_ROUTE_CURRENT;
  const ledger = readLedger(file);
  ledger.index();
  const evidence = evidenceFromFlags(flags);
  const checker = new Checker(ledger, evidence);
  const where = `call ${callFile}`;
  const turn = ledger.get(turnKey);
  if (!turn || turn.record !== "turn") throw new Refusal(`${where}: turn unresolved: ${turnKey}`);
  if (isParentTurn(turn)) throw new Refusal(`${where}: ${turnKey} is a route-parent step: the parent does it itself and it is never dispatched`);
  const turnEntry = turn;
  const superseding = checker.ledger.amendments.find(({ entry }) => (entry.supersedes || []).includes(turnKey));
  if (superseding) {
    const amendment = superseding.entry;
    const index = (amendment.supersedes || []).indexOf(turnKey);
    const replacement = isObject(amendment.replacements[index]) ? amendment.replacements[index].key : "(none)";
    throw new Refusal(`${where}: ${turnKey} is superseded by ${amendment.key} (replacement ${replacement}); dispatch the successor instead`);
  }
  const latest = checker.ledger.attempts.filter(({ entry }) => entry.turn === turnKey);
  if (latest.length > 0) {
    const last = latest[latest.length - 1].entry;
    if (last.effective_status === "stale-plan") {
      throw new Refusal(`${where}: ${turnKey} is stale-plan; replan and approval required before any further dispatch`);
    }
    if (last.effective_status === "blocked") {
      throw new Refusal(`${where}: ${turnKey} is blocked; no re-dispatch`);
    }
  }
  if (turnEntry.kind === "decision-turn") {
    let first = turnKey;
    const seen = new Set([turnKey]);
    for (let cursor = turnEntry; cursor.rebinds !== null && cursor.rebinds !== undefined;) {
      const previous = ledger.get(cursor.rebinds);
      if (previous === null || previous.record !== "turn" || seen.has(cursor.rebinds)) break;
      seen.add(cursor.rebinds);
      first = cursor.rebinds;
      cursor = previous;
    }
    const remaining = `${first}-remaining.md`;
    let regular = false;
    try {
      regular = fs.lstatSync(path.join(path.dirname(util.absolutePath(file)), remaining)).isFile();
    } catch {
      regular = false;
    }
    if (!regular) {
      throw new Refusal(first === turnKey
        ? `${where}: ${remaining} is not a regular file in the run directory; run remaining-steps for ${turnKey} first`
        : `${where}: ${remaining} (the remaining-steps file of ${turnKey}'s first turn ${first}) is not a regular file in the run directory`);
    }
  }
  const plan = turnEntry.dispatch_plan || {};
  checker.check(route === plan.route, where, `route differs from the approved dispatch_plan (${route} vs ${plan.route})`);
  checker.check(NATIVE_ROUTES.includes(route), where, `a v2 dispatch goes only through a native route (got ${route})`);
  if (evidence.policy) {
    let latest = null;
    for (const record of evidence.policy.byKey.values()) {
      if (record.record === "route-policy" && record.route === route && ROUTE_STATES_CURRENT.includes(record.state)) latest = record;
    }
    if (latest === null) {
      checker.violation(where, `launch blocked: no available route-policy record for ${route}`);
    } else if (latest.state !== "available") {
      checker.violation(where, `launch blocked: native route ${latest.route} unavailable (${latest.grounds})`);
    }
  }
  checker.checkBindingArgs(call.args, where, "call args");
  const selection = turnEntry.selection;
  checker.checkThinkingBinding(selection, plan.args, where, "dispatch_plan.args");
  checker.checkThinkingBinding(selection, call.args, where, "call args");
  if (call.harness === "cc") {
    checker.check(selection.resolved_model !== null && call.args.model === selection.resolved_model, where, `dispatch model differs from the approved resolution (${call.args.model} vs ${selection.resolved_model})`);
  } else {
    const planned = plannedHostRef(turnEntry);
    if (planned !== undefined) checker.check(call.args.resolution_ref === planned, where, "dispatch resolution_ref differs from the planned one");
  }
  checker.ccCall = call.harness === "cc";
  const approvedAgent = plan.agent === undefined ? checker.runDefault : plan.agent;
  checker.check(call.agent === approvedAgent, where, `dispatch agent differs from the approved one (${call.agent} vs ${approvedAgent})`);
  if (call.harness === "pi") {
    checker.check(call.agentScope === plan.agent_scope, where,
      `dispatch agentScope differs from the approved one (${call.agentScope ?? "omitted"} vs ${plan.agent_scope ?? "omitted"})`);
  } else {
    checker.check(plan.agent_scope === undefined, where, `a Claude Code call carries no agentScope; the plan approved ${plan.agent_scope}`);
  }
  if (call.handoff !== undefined) {
    if (turnEntry.kind !== "decision-rerun") {
      checker.violation(where, `only a decision-rerun carries a handoff; ${turnKey} is ${turnEntry.kind}`);
    } else {
      const record = lastReplyPath(call.handoff);
      let regular = false;
      try {
        regular = record !== null && util.samePath(path.dirname(util.absolutePath(record)), path.dirname(util.absolutePath(file)))
          && fs.lstatSync(util.absolutePath(record)).isFile();
      } catch {
        regular = false;
      }
      checker.check(regular, where, record === null
        ? "the handoff is not the assemble_turn.js sentence naming the previous attempt's record"
        : `the handoff names ${record}, which is not a regular file in the run directory`);
    }
  }
  checker.checkApprovedAgent(plan, where);
  checker.insertedAgents(turnKey);
  const carriedDeadline = call.harness === "pi" ? call.deadline : flagDeadline;
  if (call.harness === "pi" && flagDeadline !== undefined) {
    checker.check(flagDeadline === call.deadline, where, `--deadline (${flagDeadline}) differs from the call's timeout (${call.deadline})`);
  }
  if (!Number.isInteger(turnEntry.deadline)) {
    checker.violation(where, `turn ${turnKey} records no deadline`);
  } else {
    if (carriedDeadline === undefined) {
      checker.violation(where, "a Claude Code call carries no deadline: pass the watchdog's deadline as --deadline");
    } else if (latest.length === 0) {
      checker.check(carriedDeadline === turnEntry.deadline, where,
        `the call's deadline (${carriedDeadline}) must equal the turn's approved deadline (${turnEntry.deadline})`);
    } else {
      const previous = ledger.get(latest[latest.length - 1].entry.delegation_id);
      if (previous && previous.record === "delegation" && Number.isInteger(previous.deadline)) {
        checker.check(carriedDeadline === previous.deadline, where,
          `a re-run's deadline (${carriedDeadline}) must equal the previous attempt's (${previous.deadline})`);
      } else {
        checker.violation(where, `the previous attempt's delegation of turn ${turnKey} records no deadline to compare a re-run with`);
      }
    }
  }
  checker.stepSources(turnKey);
  checker.dynamicSteps(turnKey);
  checker.replacementSteps(turnKey);
  if (turnEntry.kind === "close") {
    for (const reason of closeNotReady(ledger, turnEntry)) checker.violation(where, `close ${turnKey} cannot run yet: ${reason}`);
  }
  if (ledger.delegations.length === 0) sameTodolistCheck(checker, ledger, evidence, util.absolutePath(file));
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  process.stdout.write(`OK dispatch-check turn=${turnKey} route=${route} checks=${checker.checks}\n`);
  return 0;
}

function opAmendTodolist(args) {
  const names = ["file", "input", "approvals", "resolutions", "policy"];
  const { flags } = parseArguments(args, names);
  for (const name of names) requireFlag(flags, name);
  return require("./amend_todolist").apply(flags, {
    readLedger, evidenceFromFlags, extractLedgerBlock, closeRequestProblems, closeRecord, closeInputs, nextCloseKey,
    audit(ledger, evidence) {
      const checker = new Checker(ledger, evidence);
      checker.runAudit();
      if (checker.violations.length) {
        printViolations(checker);
        throw new Refusal("amend-todolist: ledger audit failed");
      }
    },
  });
}

function opRemainingSteps(args) {
  const { flags } = parseArguments(args, ["file", "key"]);
  const key = requireFlag(flags, "key");
  const index = util.absolutePath(requireFlag(flags, "file"));
  const refuse = (message) => { throw new Refusal(`remaining-steps: ${message}`); };
  if (!/^[0-9]{2,}[a-z]+$/.test(key)) throw new UsageError(`remaining-steps: invalid decision turn key: ${key}`);
  const ledger = readLedger(index);
  ledger.index();
  const plan = ledger.plans.length ? ledger.plans[ledger.plans.length - 1].entry.id : undefined;
  if (plan === undefined) refuse("the ledger has no plan");
  const run = path.dirname(index);
  const tableName = `${plan}-task-sources.json`;
  let table;
  try {
    table = JSON.parse(fs.readFileSync(path.join(run, tableName), "utf8"));
  } catch (err) {
    refuse(err && err.code === "ENOENT" ? `${tableName} is missing` : `cannot read ${tableName}`);
  }
  if (!isObject(table) || table.plan !== plan) refuse(`${tableName} does not name plan ${plan}`);
  if (!Array.isArray(table.items) || table.items.length === 0 || !table.items.every((row) => isObject(row)
    && Array.isArray(row.turns) && row.turns.every((turn) => typeof turn === "string"))) {
    refuse(`${tableName} lacks turns`);
  }
  if (!table.items.every((row) => typeof row.text === "string" && row.text.trim() !== "")) {
    refuse(`${tableName} has an item without text`);
  }
  const planned = new Set(ledger.turns.filter(({ entry }) => entry.plan === plan && entry.kind === "planned")
    .map(({ entry }) => entry.key));
  for (const row of table.items) {
    for (const turn of row.turns) {
      if (!planned.has(turn)) refuse(`${tableName} lists turn ${turn}, which is not a planned turn of plan ${plan}`);
    }
  }
  const turnByKey = new Map(ledger.turns.map(({ entry }) => [entry.key, entry]));
  const lineage = (turnKey) => {
    const chain = [];
    let current = turnByKey.get(turnKey);
    while (current && !chain.includes(current.key)) {
      chain.push(current.key);
      current = current.inherits ? turnByKey.get(current.inherits) : undefined;
    }
    return chain;
  };
  const okFiles = new Map();
  for (const { entry } of ledger.attempts) {
    if (entry.effective_status !== "ok") continue;
    for (const turnKey of lineage(entry.turn)) {
      okFiles.set(turnKey, [...(okFiles.get(turnKey) || []), entry.file]);
    }
  }
  const lines = [];
  let listed = 0;
  for (const row of table.items) {
    const done = row.turns.filter((turn) => okFiles.has(turn));
    if (row.turns.length > 0 && done.length === row.turns.length) continue;
    listed += 1;
    const [first, ...rest] = row.text.split("\n");
    lines.push(`${listed}. ${first}`, ...rest);
    if (done.length > 0) {
      const files = done.flatMap((turn) => okFiles.get(turn));
      if (!files.every((file) => typeof file === "string" && file !== "")) {
        refuse(`an ok attempt of item ${row.item} records no deliverable file`);
      }
      lines.push(`   Already done: ${files.map((file) => file.split(/[\\/]/).pop()).join(", ")}`);
    }
  }
  if (listed === 0) refuse(`no remaining step: every item of plan ${plan} has run`);
  const target = path.join(run, `${key}-remaining.md`);
  const content = `${lines.join("\n")}\n`;
  try {
    fs.writeFileSync(target, content, { flag: "wx" });
  } catch (err) {
    if (!(err && err.code === "EEXIST")) refuse(`cannot write ${path.basename(target)} (${(err && err.code) || "IO"})`);
    let same = false;
    try {
      same = fs.lstatSync(target).isFile() && fs.readFileSync(target).equals(Buffer.from(content, "utf8"));
    } catch {
      same = false;
    }
    if (!same) refuse(`${path.basename(target)} already exists`);
  }
  process.stdout.write(`OK remaining-steps file=${target} items=${listed}\n`);
  return 0;
}

function proseLines(text) {
  const lines = [];
  let fenced = false;
  for (const raw of text.split(/\r?\n/)) {
    if (/^```/.test(raw)) {
      fenced = !fenced;
      continue;
    }
    if (!fenced) lines.push(raw);
  }
  return lines;
}

function proseValues(lines, label) {
  const pattern = new RegExp(`^(?:[-*][ \\t]+)?${label}:[ \\t]*(.*?)[ \\t]*$`);
  return lines.map((line) => pattern.exec(line)).filter(Boolean).map((match) => match[1]);
}

const SAME_TODOLIST_LABEL = "Same todolist";

// A run is the same todolist as another by the hash of the document its steps
// came from: source.from.sha256 for a steps.md run, else source.sha256.
function todolistKey(source) {
  return isObject(source.from) && isText(source.from.sha256) ? source.from.sha256 : source.sha256;
}

function wellFormedFrom(from) {
  return isObject(from) && isText(from.file) && Number.isInteger(from.heading_line) && from.heading_line >= 0
    && isText(from.sha256) && Number.isInteger(from.items) && from.items >= 0 && Array.isArray(from.marks)
    && from.marks.every((entry) => isObject(entry) && Number.isInteger(entry.item) && isText(entry.mark));
}

function initialPlanOf(ledger) {
  const found = ledger.plans.find(({ entry }) => entry.replaces === null);
  return found === undefined ? undefined : found.entry;
}

function approvedSameTodolist(other, sha256) {
  let ledger;
  try {
    ledger = readLedger(path.join(other, "index.md"));
    ledger.index();
  } catch {
    return false;
  }
  const plan = initialPlanOf(ledger);
  if (plan === undefined || typeof plan.id !== "string") return false;
  const table = util.readJson(path.join(other, `${plan.id}-task-sources.json`));
  if (table === null || table.plan !== plan.id || !isObject(table.source) || todolistKey(table.source) !== sha256) return false;
  const first = Array.isArray(table.items) ? table.items[0] : undefined;
  const approvalRef = isObject(first) && isObject(first.evidence) ? first.evidence.approvalRef : undefined;
  if (!isText(approvalRef)) return false;
  return util.jsonLines(path.join(other, "approvals.jsonl"))
    .some(({ entry }) => entry.record === "approval" && entry.key === approvalRef);
}

function sameTodolistRuns(run, sha256) {
  const runsDir = path.dirname(run);
  let names;
  try {
    names = fs.readdirSync(runsDir);
  } catch {
    return [];
  }
  const found = [];
  for (const name of names) {
    const other = path.join(runsDir, name);
    if (util.samePath(other, run)) continue;
    if (approvedSameTodolist(other, sha256)) found.push(other.split(path.sep).join("/"));
  }
  return found.sort();
}

function shownSameTodolist(run, planId) {
  let text;
  try {
    text = fs.readFileSync(path.join(run, `${planId}-table.md`), "utf8");
  } catch {
    return "";
  }
  const found = text.split(/\r?\n/).map((line) => new RegExp(`^${SAME_TODOLIST_LABEL}:[ \\t]*(.*?)[ \\t]*$`).exec(line)).find(Boolean);
  return found === undefined || found[1] === "none" ? "" : found[1];
}

function opPlanTable(args) {
  const auto = args.includes("--auto");
  const { flags } = parseArguments(args.filter((arg) => arg !== "--auto"), ["file"]);
  const autoStops = [];
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (path.basename(index) !== "index.md") throw new UsageError("plan-table: --file must be the run's index.md");
  const refuse = (message) => { throw new Refusal(`plan-table: ${message}`); };
  const { interactive, marksOfLine } = require("./task_sources");
  const run = path.dirname(index);
  let text;
  try {
    text = fs.readFileSync(index, "utf8");
  } catch {
    refuse(`cannot read ${index}`);
  }
  const ledger = readLedger(index, text);
  ledger.index();
  if (ledger.plans.length !== 1 || ledger.plans[0].entry.replaces !== null) {
    refuse("the ledger must hold the initial plan alone: a table is drawn for a plan that is not yet approved");
  }
  const planId = ledger.plans[0].entry.id;
  const contingencyRef = ledger.plans[0].entry.contingency_policy_ref;
  const turns = ledger.turns.map(({ entry }) => entry).filter((entry) => entry.plan === planId && entry.kind === "planned");
  if (turns.length === 0) refuse(`plan ${planId} has no planned turn`);
  const ownTurns = ledger.turns.map(({ entry }) => entry).filter((entry) => entry.plan === planId);
  const closes = ownTurns.filter((entry) => entry.kind === "close");
  if (closes.length !== 1) {
    refuse(closes.length === 0 ? `plan ${planId} has no close turn: run append-close before plan-table` : `plan ${planId} has ${closes.length} close turns`);
  }
  const close = closes[0];
  if (ownTurns[ownTurns.length - 1] !== close) refuse(`the close turn ${close.key} is not the last turn of plan ${planId}`);
  const selectionKeys = ["source", "request", "scope_ref", "resolution_ref", "resolved_model", "granularity", "thinking"];
  const gaps = [];
  for (const turn of turns.concat([close])) {
    for (const key of FIELD_SETS.turn.required) {
      if (!(key in turn)) gaps.push(`turn ${turn.key} misses ${key}`);
    }
    if (isParentTurn(turn)) continue;
    if (isObject(turn.selection)) {
      for (const key of selectionKeys) {
        if (!(key in turn.selection)) gaps.push(`turn ${turn.key} selection misses ${key}`);
      }
      if (isObject(turn.selection.thinking) ? !THINKING_STATES.includes(turn.selection.thinking.state) : "thinking" in turn.selection) {
        gaps.push(`turn ${turn.key} selection.thinking has no state`);
      }
    } else if ("selection" in turn) {
      gaps.push(`turn ${turn.key} selection is not an object`);
    }
    if ("dispatch_plan" in turn && !(isObject(turn.dispatch_plan) && isText(turn.dispatch_plan.route))) {
      gaps.push(`turn ${turn.key} dispatch_plan has no route`);
    }
    if ("deadline" in turn && !(Number.isInteger(turn.deadline) && turn.deadline > 0)) {
      gaps.push(`turn ${turn.key} deadline is not a number of seconds`);
    }
  }
  if (gaps.length > 0) refuse(gaps.slice(0, MAX_PRINTED_VIOLATIONS).join("; "));

  const tableName = `${planId}-task-sources.json`;
  const table = util.readJson(path.join(run, tableName));
  if (table === null) refuse(`${tableName} is missing or unreadable`);
  if (table.plan !== planId) refuse(`${tableName} does not name plan ${planId}`);
  if (!isObject(table.source) || !Array.isArray(table.items) || table.items.length === 0
    || !table.items.every((row) => isObject(row) && Number.isInteger(row.item) && isText(row.text) && (row.mode === null || isText(row.mode))
      && Array.isArray(row.turns) && row.turns.every((key) => typeof key === "string"))) {
    refuse(`${tableName} lacks items with text, mode and turns`);
  }
  if (table.source.from !== undefined && !wellFormedFrom(table.source.from)) {
    refuse(`${tableName} has a source.from that lacks file, heading_line, sha256, items and marks`);
  }
  const byKey = new Map(turns.map((turn) => [turn.key, turn]));
  const owner = new Map();
  for (const row of table.items) {
    if (interactive(row.mode)) {
      if (row.turns.length > 0) refuse(`item ${row.item} is the interactive mode ${row.mode} but lists turns`);
    } else if (row.turns.length === 0) {
      refuse(`item ${row.item} is neither an interactive item nor listed by any turn`);
    }
    for (const key of row.turns) {
      if (!byKey.has(key)) refuse(`${tableName} lists turn ${key}, which is not a planned turn of plan ${planId}`);
      if (owner.has(key)) refuse(`turn ${key} appears under items ${owner.get(key)} and ${row.item}`);
      owner.set(key, row.item);
    }
    const native = row.turns.filter((key) => !isParentTurn(byKey.get(key)));
    if (row.mode === null && native.length > 0) refuse(`item ${row.item} has no mode, but its turn ${native[0]} is not a route-parent step`);
    if (row.mode !== null && row.turns.length > 0 && native.length === 0) {
      refuse(`item ${row.item} is carried by route-parent steps alone, so its mode is null (got ${row.mode})`);
    }
  }
  for (const key of byKey.keys()) {
    if (!owner.has(key)) refuse(`planned turn ${key} belongs to no item of ${tableName}`);
  }

  const policyFile = path.join(run, "policy.jsonl");
  const policy = fs.existsSync(policyFile)
    ? readEvidenceFile(policyFile, ["permission", "route-policy", "env-model-setting", "agent"], "policy") : null;
  if (policy !== null) {
    for (const { line, entry } of policy.entries) {
      if (entry.record !== "agent") continue;
      for (const problem of agentRecordProblems(entry)) refuse(`policy.jsonl line ${line} (agent ${entry.key}): ${problem}`);
    }
  }
  const onClaudeCode = recordedDefaultAgent(ledger) !== undefined;
  const agentInfo = new Map(turns.concat([close]).filter((turn) => !isParentTurn(turn)).map((turn) => {
    const name = turn.dispatch_plan.agent ?? recordedDefaultAgent(ledger) ?? DEFAULT_AGENT;
    const scope = turn.dispatch_plan.agent_scope ?? null;
    const record = policy === null ? undefined : lastAgentRecord(policy, name, scope);
    if (record === undefined && name !== DEFAULT_AGENT) {
      refuse(`turn ${turn.key} names agent ${name} (scope ${scope ?? "omitted"}) but policy.jsonl has no agent record for it`);
    }
    const delegation = onClaudeCode && record?.state !== "not-found" ? agentDelegationProblem(record) : null;
    return [turn.key, { name, scope, explicit: turn.dispatch_plan.agent !== undefined, record, delegation }];
  }));

  const prose = proseLines(text);
  const exactlyOnce = (label, assigned) => {
    for (const key of byKey.keys()) {
      const count = assigned.filter((candidate) => candidate === key).length;
      if (count !== 1) refuse(`${label} lines name turn ${key} ${count} times; every planned turn of plan ${planId} appears exactly once`);
    }
    for (const key of new Set(assigned)) {
      if (!byKey.has(key)) refuse(`${label} lines name ${key}, which is not a planned turn of plan ${planId}`);
    }
  };
  const projects = new Map();
  const projectLines = proseValues(prose, "taskflow-pj").map((body) => {
    const segments = body.split(";").map((segment) => segment.trim());
    const plan = segments.find((segment) => segment.startsWith("plan:"))?.slice(5).trim();
    const listed = segments.find((segment) => segment.startsWith("turns:"))?.slice(6).trim();
    if (!segments[0] || !plan || !listed) refuse(`malformed taskflow-pj line: ${body}`);
    const entries = listed.split(",").map((part) => /^([0-9]{2,})=([A-Za-z-]+)$/.exec(part.trim()));
    if (entries.some((match) => match === null)) refuse(`malformed taskflow-pj turns: ${listed}`);
    return { name: segments[0], plan, entries: entries.map((match) => [match[1], match[2]]) };
  }).filter((line) => line.plan === planId);
  if (projectLines.length > 0) {
    exactlyOnce("taskflow-pj", projectLines.flatMap((line) => line.entries.map(([key]) => key)));
    for (const line of projectLines) for (const [key, source] of line.entries) projects.set(key, `${line.name} (${source})`);
  }
  const groupOf = new Map();
  const groupLines = proseValues(prose, "groups").map((body) => body.split(";").map((part) => part.trim()))
    .filter((parts) => parts[0] === planId);
  if (groupLines.length > 1) refuse(`more than one groups line for plan ${planId}`);
  if (groupLines.length === 1) {
    const groups = groupLines[0].slice(1).map((group) => group.split(",").map((key) => key.trim()));
    if (groups.length === 0 || groups.some((group) => group.some((key) => !PLANNED_KEY.test(key)))) {
      refuse(`malformed groups line: ${groupLines[0].join("; ")}`);
    }
    exactlyOnce("groups", groups.flat());
    groups.forEach((group, position) => group.forEach((key) => groupOf.set(key, position + 1)));
    groupOf.set(close.key, groups.length + 1);
  } else {
    [...byKey.keys()].forEach((key, position) => groupOf.set(key, position + 1));
    groupOf.set(close.key, byKey.size + 1);
  }
  const closeProject = projects.get(turns[turns.length - 1].key) ?? "none (default)";

  const cell = (value) => String(value).replace(/\r?\n/g, " ").replace(/\|/g, "\\|");
  const rowFor = (item, turn) => {
    const step = item === null ? CLOSE_STEP_CELL : `${item.item}: ${item.text.split("\n", 1)[0].trim()}`;
    if (turn === null) {
      return ["\u2014", step, `${item.mode} / not run`, ...Array(7).fill(NO_VALUE)];
    }
    if (isParentTurn(turn)) {
      return [turn.key, step, `${NO_VALUE} / ${NO_VALUE}`, NO_VALUE, NO_VALUE, NO_VALUE, NO_VALUE, `${PARENT_ROUTE} / ${NO_VALUE}`,
        projects.get(turn.key) ?? "none (default)", String(groupOf.get(turn.key))];
    }
    const selection = turn.selection;
    const thinking = selection.thinking;
    const info = agentInfo.get(turn.key);
    const scope = info.scope === null ? "" : ` [${info.scope}]`;
    const status = info.record === undefined ? ""
      : info.record.state === "not-found" ? ` ${NO_VALUE} not found`
        : agentCannotWrite(info.record) ? ` ${NO_VALUE} cannot write deliverable` : "";
    const delegates = status === "" && info.delegation !== null ? ` ${NO_VALUE} can delegate` : "";
    const agent = `${info.name} (${info.explicit ? "runtime" : "skill"})${scope}${status}${delegates}`;
    if (status !== "" || delegates !== "") autoStops.push(`turn ${turn.key} Agent: ${agent}`);
    const model = selection.resolved_model === null
      ? `${NO_VALUE} [effort-bound: ${turn.dispatch_plan.args?.effort ?? turn.effort ?? NO_VALUE}]`
      : `${selection.resolved_model} [${selection.granularity}]`;
    const thought = [thinking.state, thinking.value].filter((part) => part !== undefined).join(" ")
      + (thinking.source === undefined ? "" : ` (${thinking.source})`)
      + (thinking.request === undefined ? "" : ` \u2190 "${thinking.request}"`);
    return [
      turn.key,
      step,
      `${turn.mode} / ${turn.role ?? NO_VALUE}`,
      agent,
      turn.effort === null || turn.effort === undefined ? NO_VALUE : `${turn.effort} (${turn.effort_source})`,
      `${model} \u2190 "${selection.request}" (${selection.source}, ${selection.scope_ref})`,
      thought,
      `${turn.dispatch_plan.route} / ${turn.deadline}s`,
      turn === close ? closeProject : projects.get(turn.key) ?? "none (default)",
      String(groupOf.get(turn.key)),
    ];
  };
  const rows = [];
  for (const item of table.items) {
    if (item.turns.length === 0) rows.push(rowFor(item, null));
    for (const key of item.turns) rows.push(rowFor(item, byKey.get(key)));
  }
  rows.push(rowFor(null, close));
  const line = (cells) => `| ${cells.map(cell).join(" | ")} |`;
  const lines = [line(PLAN_TABLE_HEADER), line(PLAN_TABLE_HEADER.map(() => "---")), ...rows.map(line), ""];

  const source = table.source;
  let origin = `${source.kind} ${source.file}`;
  if (source.kind === "taskflow-next-steps") {
    const saved = util.readJson(path.join(run, "next-steps.json"));
    if (saved === null) refuse("next-steps.json is missing or unreadable: save the --next-steps output in the run directory");
    if (typeof saved.task !== "string" || !util.samePath(saved.task, source.file) || saved.sha256 !== source.sha256
      || typeof saved.linked_at !== "string" || !Array.isArray(saved.prior_runs)) {
      refuse(`next-steps.json does not describe ${source.file} as sourced in ${tableName}`);
    }
    origin += ` (linked_at ${saved.linked_at}; prior_runs: ${saved.prior_runs.length === 0 ? "none" : saved.prior_runs.join(", ")})`;
  } else if (Number.isInteger(source.heading_line)) {
    origin += ` (heading line ${source.heading_line})`;
  }
  const from = source.from;
  if (from !== undefined) {
    origin += `, written by the orchestrator from ${from.file} (heading line ${from.heading_line}; ${from.items} numbered line${from.items === 1 ? "" : "s"})`;
  }
  lines.push(`Source: ${origin}`);
  const sameTodolist = isText(todolistKey(source)) ? sameTodolistRuns(run, todolistKey(source)) : [];
  lines.push(`${SAME_TODOLIST_LABEL}: ${sameTodolist.length === 0 ? "none" : sameTodolist.join(", ")}`);

  let contingency = "none";
  if (contingencyRef !== null && contingencyRef !== undefined) {
    let record;
    try {
      record = fs.readFileSync(path.join(run, "approvals.jsonl"), "utf8").split("\n").map((entry) => entry.trim())
        .filter(Boolean).map((entry) => JSON.parse(entry)).find((entry) => entry.key === contingencyRef);
    } catch {
      refuse("cannot read approvals.jsonl for the contingency policy");
    }
    if (!record || record.record !== "contingency" || !Array.isArray(record.allowed_kinds)) {
      refuse(`contingency policy ${contingencyRef} is not a contingency record of approvals.jsonl`);
    }
    const caps = typeof record.caps === "string" ? record.caps : JSON.stringify(record.caps);
    contingency = `allows ${record.allowed_kinds.join(", ")}; caps: ${caps}`;
  }
  lines.push(`Contingency: ${contingency}`);
  const agentGroups = new Map();
  for (const key of table.items.flatMap((item) => item.turns).concat([close.key])) {
    const info = agentInfo.get(key);
    if (info === undefined || info.record === undefined) continue;
    const id = `${info.name}\u0000${info.scope ?? ""}`;
    if (!agentGroups.has(id)) agentGroups.set(id, { ...info, using: [] });
    agentGroups.get(id).using.push(key === close.key ? close : byKey.get(key));
  }
  const agentEntries = [...agentGroups.values()].map(({ name, scope, record, using }) => {
    const label = `${name}${scope === null ? "" : ` [${scope}]`}`;
    if (record.state === "not-found") return `${label}: not found (${record.grounds})`;
    const parts = [`source ${record.source ?? "unknown"}`];
    if (record.file !== null) parts.push(`file ${record.file}`);
    if (record.state === "tools-unknown") {
      parts.push("WARNING tools unknown, so a write tool cannot be checked");
    } else {
      if (record.tools !== null) parts.push(`tools ${record.tools.length === 0 ? "none" : record.tools.join(", ")}`);
      if (record.disallowedTools !== null && record.disallowedTools.length > 0) {
        parts.push(`disallowedTools ${record.disallowedTools.join(", ")}`);
      }
    }
    if (record.model !== null) parts.push(`declared model ${record.model.join(", ")}`);
    if (agentCannotWrite(record)) {
      parts.push("WARNING no write tool or shell, so it cannot write the deliverable and this plan cannot be approved");
    }
    if (onClaudeCode) {
      const reason = agentDelegationProblem(record);
      if (reason !== null) parts.push(`WARNING can start a subagent on Claude Code (${reason}), so this plan cannot be approved`);
    }
    for (const turn of using) {
      const note = declaredModelNote(record, turn);
      if (note !== null) parts.push(note);
      if (note !== null && note.startsWith("WARNING")) autoStops.push(note);
    }
    return `${label}: ${parts.join("; ")}`;
  });
  lines.push(`Agents: ${agentEntries.length === 0 ? "none" : agentEntries.join(" | ").replace(/\r?\n/g, " ")}`);

  let ignored = "none";
  const continues = proseValues(prose, "continues")[0];
  const carried = new Set(from === undefined ? [] : table.items.flatMap((item) => marksOfLine(item.text.split("\n", 1)[0])));
  let delivered = false;
  if (continues !== undefined && source.kind === "document") {
    const prior = util.absolutePath(continues.replace(/[ \t]+\(.*$/, ""));
    const documentFile = from === undefined ? source.file : from.file;
    if (util.samePath(path.dirname(util.absolutePath(documentFile)), prior)) {
      try {
        const previous = readLedger(path.join(prior, "index.md"));
        previous.index();
        const name = path.basename(util.absolutePath(documentFile)).toLowerCase();
        delivered = previous.attempts.some(({ entry }) => typeof entry.file === "string"
          && entry.file.split(/[\\/]/).pop().toLowerCase() === name);
      } catch {
        delivered = false;
      }
    }
  }
  if (from !== undefined) {
    const shown = from.marks.filter(({ mark }) => delivered || !carried.has(mark));
    const found = [];
    for (const { item, mark } of shown) {
      const last = found[found.length - 1];
      if (last !== undefined && last.item === item) last.marks.push(mark);
      else found.push({ item, marks: [mark] });
    }
    if (found.length > 0) ignored = found.map(({ item, marks }) => `document item ${item}: ${marks.join(", ")}`).join("; ");
  } else if (continues !== undefined && source.kind === "document") {
    if (delivered) {
      const found = [];
      for (const item of table.items) {
        const first = item.text.split("\n", 1)[0];
        const marks = [...first.matchAll(/\(\s*(?:model|thinking|pj|agent)\s*:[^)]*\)/g)].map((match) => match[0]);
        for (const match of first.matchAll(/\bauto-(?:survey|plan|execute)\b/g)) marks.push(`mode ${match[0]}`);
        if (marks.length > 0) found.push(`item ${item.item}: ${marks.join(", ")}`);
      }
      if (found.length > 0) ignored = found.join("; ");
    }
  }
  lines.push(`Ignored metadata: ${ignored}`);
  if (from !== undefined) {
    lines.push("Steps:");
    for (const item of table.items) lines.push(`${item.item}. ${item.text}`);
  }

  const content = `${lines.join("\n")}\n`;
  const target = path.join(run, `${planId}-table.md`);
  try {
    fs.writeFileSync(target, content, { flag: "wx" });
  } catch (err) {
    if (!(err && err.code === "EEXIST")) refuse(`cannot write ${path.basename(target)} (${(err && err.code) || "IO"})`);
    let same = false;
    try {
      same = fs.lstatSync(target).isFile() && fs.readFileSync(target).equals(Buffer.from(content, "utf8"));
    } catch {
      same = false;
    }
    if (!same) refuse(`${path.basename(target)} already exists with other content: draw a changed plan in a new run directory`);
  }
  process.stdout.write(content);
  if (auto && autoStops.length > 0) {
    const shown = autoStops.slice(0, MAX_PRINTED_VIOLATIONS);
    for (const stop of shown) process.stdout.write(`VIOLATION auto-stop: ${stop}\n`);
    if (autoStops.length > shown.length) process.stdout.write(`VIOLATION ... ${autoStops.length - shown.length} more\n`);
    return 1;
  }
  return 0;
}

// Appends the initial plan's close turn as the last turn record of the
// ledger, after task_sources.js and before plan-table.
function opAppendClose(args) {
  const { flags } = parseArguments(args, ["file", "input"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (path.basename(index) !== "index.md") throw new UsageError("append-close: --file must be the run's index.md");
  const inputFile = util.absolutePath(requireFlag(flags, "input"));
  if (!util.samePath(path.dirname(inputFile), path.dirname(index))) throw new UsageError("append-close: --input must be in the run directory");
  let request;
  try {
    request = JSON.parse(fs.readFileSync(inputFile, "utf8").replace(/^\uFEFF/, ""));
  } catch (err) {
    throw new UsageError(`append-close: cannot read the request (${err && err.code ? err.code : "not valid JSON"})`);
  }
  const problems = closeRequestProblems(request);
  if (problems.length > 0) throw new UsageError(`append-close: ${problems.slice(0, MAX_PRINTED_VIOLATIONS).join("; ")}`);
  const refuse = (message) => { throw new Refusal(`append-close: ${message}`); };
  let text;
  try {
    text = fs.readFileSync(index, "utf8");
  } catch {
    refuse(`cannot read ${index}`);
  }
  const ledger = readLedger(index, text);
  ledger.index();
  if (ledger.plans.length !== 1 || ledger.plans[0].entry.replaces !== null) refuse("the ledger must hold the initial plan alone");
  const planId = ledger.plans[0].entry.id;
  const others = ledger.records.filter(({ entry }) => !["contract", "plan", "turn"].includes(entry.record));
  if (others.length > 0) refuse(`the plan has a ${others[0].entry.record} record already: a close is appended before the plan is approved`);
  const turns = ledger.turns.map(({ entry }) => entry);
  const foreign = turns.find((turn) => turn.plan !== planId || !["planned", "close"].includes(turn.kind));
  if (foreign !== undefined) refuse(`turn ${foreign.key} is not a planned turn of plan ${planId}`);
  const planned = turns.filter((turn) => turn.kind === "planned");
  if (planned.length === 0) refuse(`plan ${planId} has no planned turn`);
  const existing = turns.filter((turn) => turn.kind === "close");
  const entries = ledger.records.map(({ entry }) => entry);
  if (existing.length > 0) {
    const before = entries.slice(0, entries.indexOf(existing[0]));
    const same = existing.length === 1 && turns[turns.length - 1] === existing[0]
      && sameJson(existing[0], closeRecord(planId, nextCloseKey(before), closeInputs(before), request));
    if (!same) refuse(`plan ${planId} holds a close turn already`);
    process.stdout.write(`OK append-close plan=${planId} turn=${existing[0].key} unchanged\n`);
    return 0;
  }
  const record = closeRecord(planId, nextCloseKey(entries), closeInputs(entries), request);
  const fence = extractLedgerBlock(text, index, true);
  const eol = text.slice(fence - 2, fence) === "\r\n" ? "\r\n" : "\n";
  const candidate = text.slice(0, fence) + JSON.stringify(record) + eol + text.slice(fence);
  const stage = path.join(path.dirname(index), `.append-close-${require("crypto").randomUUID()}.tmp`);
  try {
    fs.writeFileSync(stage, candidate, { flag: "wx" });
    fs.renameSync(stage, index);
  } catch (err) {
    fs.rmSync(stage, { force: true });
    refuse(`cannot publish the close turn (${(err && err.code) || "IO"})`);
  }
  process.stdout.write(`OK append-close plan=${planId} turn=${record.key}\n`);
  return 0;
}

// The ledger of a run index and the close of its last plan, which must have
// ended ok; anything else is a refusal.
function endedClose(index, operation) {
  if (path.basename(index) !== "index.md") throw new UsageError(`${operation}: --file must be the run's index.md`);
  const ledger = readLedger(index);
  ledger.index();
  const run = path.dirname(index);
  const ctx = lastClose(ledger, run);
  if (ctx.plan === undefined) throw new Refusal(`${operation}: the ledger has no plan`);
  if (ctx.close === undefined) throw new Refusal(`${operation}: plan ${ctx.plan.id} has no close turn`);
  if (ctx.attempt === undefined || ctx.attempt.effective_status !== "ok") {
    throw new Refusal(`${operation}: close ${ctx.close.key} has not ended ok (${ctx.attempt === undefined ? "no attempt" : ctx.attempt.effective_status})`);
  }
  if (ctx.report === null) throw new Refusal(`${operation}: the ok attempt of close ${ctx.close.key} records no report file`);
  return { ledger, run, ctx };
}

// Checks the close's report (## Items covers every item once, an open item
// has an [item N] point, point ids are unique) and its close: line (open= is
// the number of points, tail= agrees with whether the tail file exists).
function opCloseCheck(args) {
  const { flags } = parseArguments(args, ["file", "line"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (flags.line === undefined) throw new UsageError("close-check: --line is required: the close's close: line as its gist gave it, empty when it gave none");
  const { ledger, run, ctx } = endedClose(index, "close-check");
  const checker = new Checker(null, {});
  const where = `close ${ctx.close.key} attempt ${ctx.attempt.attempt}`;
  const { report, problems } = checkedCloseReport(ctx, run, ledger);
  for (const problem of problems) checker.violation(where, problem);
  const line = CLOSE_LINE.exec(flags.line.trim());
  let tail = null;
  if (line === null) {
    checker.violation(where, `the close: line is not \`close: open=<n>; tail=<written|none>\` (got ${JSON.stringify(flags.line)})`);
  } else {
    tail = line[2];
    checker.check(Number(line[1]) === report.points.length, where, `the close: line says open=${line[1]} but ## Open has ${report.points.length} points`);
    let exists = false;
    try {
      exists = ctx.tail !== null && fs.lstatSync(ctx.tail).isFile();
    } catch {
      exists = false;
    }
    if (ctx.tail === null) checker.violation(where, "the close's report is not a .md file, so it has no tail path");
    else checker.check((tail === "written") === exists, where, `the close: line says tail=${tail} but ${path.basename(ctx.tail)} ${exists ? "exists" : "does not exist"}`);
  }
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  process.stdout.write(`OK close-check turn=${ctx.close.key} attempt=${ctx.attempt.attempt} items=${report.items.length} open=${report.points.length} tail=${tail}\n`);
  return 0;
}

// Records that one open point of the last close was disposed of: by the
// parent (a direct-actions.jsonl line) or by the user (a decision record on
// the close). Appends to close-dispositions.jsonl; the parent never writes it.
function opDispose(args) {
  const { flags } = parseArguments(args, ["file", "open", "by", "ref"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  const open = requireFlag(flags, "open");
  const by = requireFlag(flags, "by");
  const given = requireFlag(flags, "ref");
  if (!/^O[1-9][0-9]*$/.test(open)) throw new UsageError(`dispose: --open must be a point id such as O1 (got ${open})`);
  if (!DISPOSERS.includes(by)) throw new UsageError(`dispose: --by must be ${DISPOSERS.join(" or ")} (got ${by})`);
  if (by === "parent" && !/^[1-9][0-9]*$/.test(given)) throw new UsageError(`dispose: --by parent takes the ${DIRECT_ACTIONS} line number as --ref (got ${given})`);
  if (by === "user" && !DECISION_KEY.test(given)) throw new UsageError(`dispose: --by user takes the decision record's key as --ref (got ${given})`);
  const ref = by === "parent" ? Number(given) : given;
  const { ledger, run, ctx } = endedClose(index, "dispose");
  const refuse = (message) => { throw new Refusal(`dispose: ${message}`); };
  const { report, problems } = checkedCloseReport(ctx, run, ledger);
  if (problems.length > 0) refuse(`the report of close ${ctx.close.key} fails close-check (${problems[0]})`);
  if (!report.points.some((point) => point.id === open)) refuse(`close ${ctx.close.key} has no open point ${open}`);
  const refProblem = dispositionRefProblem(run, ledger, ctx.close, by, ref);
  if (refProblem !== null) refuse(refProblem);
  const record = { record: "disposition", close: ctx.close.key, open, by, ref };
  const file = path.join(run, DISPOSITIONS);
  const { rows, problems: unreadable } = appendedLines(file);
  if (unreadable.length > 0) refuse(unreadable[0]);
  const earlier = rows.filter(({ entry }) => isObject(entry) && entry.close === ctx.close.key && entry.open === open);
  if (earlier.length > 0) {
    if (earlier.length === 1 && sameJson(earlier[0].entry, record)) {
      process.stdout.write(`OK dispose close=${ctx.close.key} open=${open} by=${by} ref=${ref} unchanged\n`);
      return 0;
    }
    refuse(`point ${open} of close ${ctx.close.key} is disposed of already (${DISPOSITIONS} line ${earlier[0].number})`);
  }
  let existing = Buffer.alloc(0);
  try {
    existing = fs.readFileSync(file);
  } catch (err) {
    if (!(err && err.code === "ENOENT")) refuse(`cannot read ${DISPOSITIONS} (${(err && err.code) || "IO"})`);
  }
  const lead = existing.length > 0 && existing[existing.length - 1] !== 0x0a ? "\n" : "";
  try {
    fs.appendFileSync(file, lead + JSON.stringify(record) + "\n");
  } catch (err) {
    refuse(`cannot write ${DISPOSITIONS} (${(err && err.code) || "IO"})`);
  }
  process.stdout.write(`OK dispose close=${ctx.close.key} open=${open} by=${by} ref=${ref}\n`);
  return 0;
}

// The run has ended only when the close of its last plan ended ok and each
// open point of its report has exactly one disposition whose reference holds.
function opEndCheck(args) {
  const { flags } = parseArguments(args, ["file"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (path.basename(index) !== "index.md") throw new UsageError("end-check: --file must be the run's index.md");
  const ledger = readLedger(index);
  ledger.index();
  const run = path.dirname(index);
  const ctx = lastClose(ledger, run);
  const checker = new Checker(null, {});
  if (ctx.plan === undefined) throw new Refusal("end-check: the ledger has no plan");
  if (ctx.close === undefined) {
    checker.violation(`plan ${ctx.plan.id}`, `plan ${ctx.plan.id} has no close turn`);
  } else if (ctx.attempt === undefined) {
    checker.violation(`close ${ctx.close.key}`, `close ${ctx.close.key} of plan ${ctx.plan.id} has not run: the run has not reached its end`);
  } else if (ctx.attempt.effective_status !== "ok") {
    checker.violation(`close ${ctx.close.key}`, `close ${ctx.close.key} ended ${ctx.attempt.effective_status}, not ok`);
  } else if (ctx.report === null) {
    checker.violation(`close ${ctx.close.key}`, `the ok attempt of close ${ctx.close.key} records no report file`);
  }
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  const where = `close ${ctx.close.key}`;
  const { report, problems } = checkedCloseReport(ctx, run, ledger);
  for (const problem of problems) checker.violation(where, problem);
  const { rows, problems: unreadable } = appendedLines(path.join(run, DISPOSITIONS));
  for (const problem of unreadable) checker.violation(DISPOSITIONS, problem);
  const byPoint = new Map();
  for (const { number, entry } of rows) {
    if (!isObject(entry) || entry.close !== ctx.close.key) continue;
    const at = `${DISPOSITIONS} line ${number}`;
    const keys = Object.keys(entry);
    if (keys.length !== DISPOSITION_FIELDS.length || !DISPOSITION_FIELDS.every((k) => keys.includes(k)) || entry.record !== "disposition"
      || !DISPOSERS.includes(entry.by)) {
      checker.violation(at, `not a disposition record {${DISPOSITION_FIELDS.join(", ")}}`);
      continue;
    }
    if (!report.points.some((point) => point.id === entry.open)) checker.violation(at, `close ${ctx.close.key} has no open point ${entry.open}`);
    const refProblem = dispositionRefProblem(run, ledger, ctx.close, entry.by, entry.ref);
    if (refProblem !== null) checker.violation(at, refProblem);
    byPoint.set(entry.open, (byPoint.get(entry.open) || 0) + 1);
  }
  for (const point of report.points) {
    const count = byPoint.get(point.id) || 0;
    checker.check(count === 1, where, count === 0 ? `open point ${point.id} has no disposition` : `open point ${point.id} has ${count} dispositions`);
  }
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  process.stdout.write(`OK end-check close=${ctx.close.key} open=${report.points.length} disposed=${report.points.length}\n`);
  return 0;
}

const USAGE = [
  `usage: node ${SCRIPT}.js validate --file <index.md|ledger.jsonl> [--approvals f] [--resolutions f] [--policy f]`,
  `       node ${SCRIPT}.js audit --file <...> [same evidence flags]`,
  `       node ${SCRIPT}.js amend-todolist --file <index.md> --input <request.json> --approvals <f> --resolutions <f> --policy <f>`,
  `       node ${SCRIPT}.js remaining-steps --file <index.md> --key <decision turn key>`,
  `       node ${SCRIPT}.js append-close --file <index.md> --input <request.json>`,
  `       node ${SCRIPT}.js close-check --file <index.md> --line <the close's close: line, empty when it gave none>`,
  `       node ${SCRIPT}.js dispose --file <index.md> --open <point id> --by parent|user --ref <direct-actions.jsonl line number | decision key>`,
  `       node ${SCRIPT}.js end-check --file <index.md>`,
  `       node ${SCRIPT}.js plan-table --file <index.md> [--auto]`,
  `       node ${SCRIPT}.js dispatch-check --file <index.md|ledger.jsonl> --turn <key> --call <saved assemble_turn.js output> [--deadline <seconds>, required for a Claude Code call] [same evidence flags]`,
];

runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  const rest = args.slice(1);
  if (operation === "validate") return opValidate(rest);
  if (operation === "audit") return opAudit(rest);
  if (operation === "amend-todolist") return opAmendTodolist(rest);
  if (operation === "remaining-steps") return opRemainingSteps(rest);
  if (operation === "append-close") return opAppendClose(rest);
  if (operation === "close-check") return opCloseCheck(rest);
  if (operation === "dispose") return opDispose(rest);
  if (operation === "end-check") return opEndCheck(rest);
  if (operation === "plan-table") return opPlanTable(rest);
  if (operation === "dispatch-check") return opDispatchCheck(rest);
  throw new UsageError(`unknown operation: ${operation}`);
});
