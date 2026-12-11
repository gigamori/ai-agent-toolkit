// delegation_plan.js -- the v2 delegation-plan validator: schema, source
// priority, references, approval bindings, launch agreement, audit.
//
//   node delegation_plan.js validate --file <index.md|ledger.jsonl>
//        [--approvals approvals.jsonl] [--resolutions resolutions.jsonl]
//        [--policy policy.jsonl]
//   node delegation_plan.js dispatch-check --file <...> --turn <key>
//        --call <saved assemble_turn.js output> [--deadline <seconds>]
//        [same evidence flags]
//   node delegation_plan.js audit --file <...> [same evidence flags]
//   node delegation_plan.js remaining-steps --file <index.md> --key <decision turn key>
//   node delegation_plan.js plan-table --file <index.md> [--auto]
//   node delegation_plan.js plan-state --file <index.md> [--input <document>]
//   node delegation_plan.js start-run --file <index.md>
//        --approval <user-plan|auto-invocation>
//   node delegation_plan.js plan-compare --file <new index.md> --previous <old index.md>
//   node delegation_plan.js end-report --file <index.md>
//   node delegation_plan.js auto-budget --file <index.md>
//   node delegation_plan.js plan-change --file <index.md> --cause <key>
//
// Structures and rules: references/delegation-contract.md. This script never
// launches a model, a CLI or an agent; it proves the integrity of the data
// handed to it and nothing more.
//
// Exit 0 prints one OK line, except plan-table, which prints the table it
// drew and no OK line, and end-report, which prints its table before the OK
// line. Exit 1 prints VIOLATION lines (stdout; a plan-table --auto stop
// prints them after the table) or one REFUSED line (stderr): refused means
// the input could not be validated at all (not a mo-delegation-v2 block, an
// unparseable line), a violation means the ledger was parsed and found
// broken. Exit 64 usage: the command line or the request/call file written
// for this call is wrong and nothing was evaluated. Exit 70 internal.
//
// Required as a module it runs nothing and gives readLedger.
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
const KINDS = ["planned"].concat(DYNAMIC_KINDS);
// Kinds an earlier build wrote: a ledger holding one is read, never run.
const PAST_KINDS = ["close"];

const PARENT_ROUTE = "parent";
const PARENT_NULL_FIELDS = ["mode", "effort", "effort_source", "selection", "deadline"];
const PARENT_ATTEMPT_STATUS = ["ok", "failed", "blocked", "needs-human"];
const PLAN_CHANGE = "plan-change.json";
const PLAN_CHANGE_FIELDS = ["record", "cause", "cause_kind", "limit", "used", "granted", "remaining"];
const CAUSE_KINDS = ["human-decision", "llm-decision", "stale-plan"];
const AUTO_VALUE = /^--auto(?:=([0-9]+))?$/;
const DEFAULT_AUTO = 2;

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
const PLAN_TABLE_HEADER = ["#", "Step", "Mode / Role", "Agent", "Effort", "Model", "Thinking", "Route / Deadline", "Project", "Group", "Split reason"];
const MODE_SOURCES = ["step", "inferred", "policy"];
const ASKING_MODES = ["plan", "survey", "execute"];
const APPROVAL_PARAGRAPH = "\n\nApproval in this run: ";
const PRESENTED_SUFFIX = "-presented";
const STARTED_SUFFIX = "-started";
const APPROVAL_STARTS = ["user-plan", "auto-invocation"];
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
    optional: ["role", "amendment_item", "mode_source"],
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

function isParentTurn(turn) {
  return isObject(turn) && isObject(turn.dispatch_plan) && turn.dispatch_plan.route === PARENT_ROUTE;
}

// The items of every plan's source table beside the ledger: an item of the
// first plan by its number and an item of an amended plan as
// <plan>.<number>, each with its text and turns. An item one of whose turns an
// amendment superseded is left out: the plan that took it over lists it.
function sourceItemsOf(run, ledger) {
  const passed = new Map();
  for (const { entry } of ledger.amendments) {
    passed.set(entry.replaces, new Set([...(passed.get(entry.replaces) || []), ...(entry.supersedes || [])]));
  }
  const items = [];
  for (const { entry: plan } of ledger.plans) {
    const name = `${plan.id}-task-sources.json`;
    const table = util.readJson(path.join(run, name));
    if (table === null || table.plan !== plan.id || !Array.isArray(table.items) || table.items.length === 0
      || !table.items.every((row) => isObject(row) && Number.isSafeInteger(row.item) && isText(row.text) && Array.isArray(row.turns))) {
      throw new Refusal(`${name} is missing, unreadable or lists no items with text and turns`);
    }
    const superseded = passed.get(plan.id) || new Set();
    for (const row of table.items) {
      if (row.turns.some((key) => superseded.has(key))) continue;
      items.push({ id: plan.replaces === null ? String(row.item) : `${plan.id}.${row.item}`, text: row.text, turns: row.turns });
    }
  }
  return items;
}

function plannedHostRef(turn) {
  const args = turn.dispatch_plan && turn.dispatch_plan.args;
  return args ? args.resolution_ref : undefined;
}

function originKey(key) {
  return key.replace(/[a-z]+$/, "");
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
    text: harness === "pi" ? call.task : call.prompt,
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
        if (entry.kind !== undefined && !KINDS.includes(entry.kind) && !PAST_KINDS.includes(entry.kind)) {
          this.violation(where, `kind not in ${KINDS.join("|")}: ${entry.kind}`);
        }
        if (entry.effort !== null && entry.effort !== undefined && !EFFORTS.includes(entry.effort)) {
          this.violation(where, `effort not in ${EFFORTS.join("|")}|null: ${entry.effort}`);
        }
        if (!Array.isArray(entry.inputs)) this.violation(where, "inputs must be an array of record keys");
        if (entry.mode_source !== undefined) {
          if (!MODE_SOURCES.includes(entry.mode_source)) {
            this.violation(where, `mode_source not in ${MODE_SOURCES.join("|")}: ${entry.mode_source}`);
          } else if (entry.mode_source === "policy" && !DYNAMIC_KINDS.includes(entry.kind)) {
            this.violation(where, "mode_source policy belongs to an inserted turn: a planned turn's mode comes from the step or the parent");
          }
        }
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
    }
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
        if (entry.kind === "planned" && (entry.amendment_ref === null || entry.amendment_ref === undefined) && (entry.rebinds === null || entry.rebinds === undefined)) {
          keys.push(entry.key);
        }
      } else if (entry.amendment_ref !== null && entry.amendment_ref !== undefined) {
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
      const touches = entry.parent === turnKey || entry.inherits === turnKey || (Array.isArray(entry.inputs) && entry.inputs.includes(turnKey));
      if (touches && DYNAMIC_KINDS.includes(entry.kind)) {
        const covered = ledger.amendments.some(({ entry: amendment }) => amendment.supersedes.includes(turnKey));
        this.check(covered, where, `${why}: dynamic successor ${entry.key} of ${turnKey}; more work after the contradiction needs the plan made again (plan-change), not a turn in this run`);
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

  // A planned turn whose mode_source is step must have its mode named in the
  // item that lists it or in request.md beside the ledger. Read-only; with
  // neither file readable the turn is skipped.
  modeSources(only) {
    const run = path.dirname(util.absolutePath(this.ledger.source));
    let request = null;
    try {
      request = fs.readFileSync(path.join(run, "request.md"), "utf8");
    } catch {
      request = null;
    }
    const tables = new Map();
    for (const { line, entry } of this.ledger.turns) {
      if (only !== undefined && entry.key !== only) continue;
      if (entry.kind !== "planned" || entry.mode_source !== "step" || !isText(entry.mode)) continue;
      const name = `${entry.plan}-task-sources.json`;
      if (!tables.has(name)) {
        const table = util.readJson(path.join(run, name));
        tables.set(name, table !== null && Array.isArray(table.items) && table.items.every((row) => isObject(row) && Array.isArray(row.turns)) ? table : null);
      }
      const table = tables.get(name);
      if (table === null && request === null) continue;
      const owner = table === null ? undefined : table.items.find((row) => row.turns.includes(entry.key));
      const named = new RegExp(`(?<![\\w-])${entry.mode.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?![\\w-])`, "i");
      const found = (owner !== undefined && isText(owner.text) && named.test(owner.text)) || (request !== null && named.test(request));
      this.check(found, `line ${line} (turn ${entry.key})`, `mode_source step: the mode ${entry.mode} is named neither in the step's text nor in request.md`);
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
    this.sources();
    this.insertedAgents();
    this.agents();
  }

  runAudit() {
    this.run();
    this.conversion();
    this.stepSources();
    this.dynamicSteps();
    this.modeSources();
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

// The paragraphs assemble_turn.js draws from the plan's source table: the
// block common to every step, and for a turn whose mode asks for approval the
// one approval sentence the table and the plan's approval decide. Read-only; a
// table that is absent or unreadable is skipped, and so is the sentence of a
// turn no item lists (stepSources reports that for a turn whose step is an
// item number).
function promptSourceCheck(checker, ledger, evidence, run, turn, text, where) {
  const name = `${turn.plan}-task-sources.json`;
  const table = util.readJson(path.join(run, name));
  if (!isObject(table) || !isObject(table.source) || !Array.isArray(table.items)) return;
  const framed = `\n\n${text}\n\n`;
  const holds = (paragraph) => framed.includes(`\n\n${paragraph}\n\n`);
  if (isText(table.common)) {
    checker.check(holds(`${COMMON_LABEL}\n${table.common}`), where, `the call does not carry the block common to every step that ${name} holds`);
  }
  if (!ASKING_MODES.includes(String(turn.mode).replace(/^auto-/, ""))) return;
  const origin = originKey(turn.key);
  const row = table.items.find((item) => isObject(item) && Array.isArray(item.turns) && (item.turns.includes(turn.key) || item.turns.includes(origin)));
  if (row === undefined) return;
  const fragments = require("./prompt_fragments.json");
  let key = "approvedTask";
  if (row.source === "model") key = "modelTask";
  else if (isObject(table.source.from)) {
    const plan = ledger.get(turn.plan);
    const approval = evidence.approvals === undefined || !isObject(plan) ? undefined : evidence.approvals.byKey.get(plan.approval_ref);
    if (approval === undefined) {
      checker.violation(where, `${name} holds steps a model wrote from a document and the plan's approval record is not among the approvals, so its approval sentence cannot be told`);
      return;
    }
    if (approval.kind === "auto-invocation") key = "autoStepsTask";
  }
  const sentence = key === "autoStepsTask" ? fragments.autoStepsTask.replaceAll("<document path>", () => String(table.source.from.file)) : fragments[key];
  const count = framed.split(APPROVAL_PARAGRAPH).length - 1;
  checker.check(holds(sentence) && count === 1, where, `the call does not carry exactly one approval sentence, the ${key} one that ${name} and the plan's approval call for`);
}

// The first dispatch needs the plan's execution mark, which holds the
// approval kind start-run wrote, and that kind must be the one the plan's
// approval record holds. A mark that is missing, unreadable or holds no kind
// start-run writes is a refusal; an approval record of another kind, or one
// that cannot be read, is a violation.
function startMarkCheck(checker, ledger, evidence, run, turn, where) {
  const name = `${turn.plan}${STARTED_SUFFIX}`;
  let text;
  try {
    text = fs.readFileSync(path.join(run, name), "utf8");
  } catch (err) {
    if (err && err.code === "ENOENT") throw new Refusal(`${where}: ${name} is missing from the run directory: run start-run before the first dispatch`);
    throw new Refusal(`${where}: cannot read ${name} (${(err && err.code) || "IO"})`);
  }
  const started = text.replace(/\r?\n$/, "");
  if (!APPROVAL_STARTS.includes(started)) throw new Refusal(`${where}: ${name} holds ${JSON.stringify(started)}, not an approval kind start-run writes`);
  const plan = ledger.get(turn.plan);
  const record = evidence.approvals === undefined || !isObject(plan) ? undefined : evidence.approvals.byKey.get(plan.approval_ref);
  const approval = evidence.approvals === undefined ? "no approval evidence" : record?.record === "approval" ? record.kind : "no approval record";
  checker.check(approval === started, where, `${name} records a start on ${started}, so the plan's approval record must be ${started} (got ${approval})`);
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
  if (PAST_KINDS.includes(turn.kind)) throw new Refusal(`${where}: ${turnKey} is a ${turn.kind} turn, a kind an earlier build wrote: it is never dispatched`);
  const run = path.dirname(util.absolutePath(file));
  if (fs.existsSync(path.join(run, PLAN_CHANGE))) throw new Refusal(`${where}: ${PLAN_CHANGE} marks a plan change in this run: none of its turns is dispatched, and the next plan runs in a new run directory`);
  if (ledger.delegations.length === 0) startMarkCheck(checker, ledger, evidence, run, turn, where);
  const turnEntry = turn;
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
    const remaining = `${turnKey}-remaining.md`;
    let regular = false;
    try {
      regular = fs.lstatSync(path.join(path.dirname(util.absolutePath(file)), remaining)).isFile();
    } catch {
      regular = false;
    }
    if (!regular) {
      throw new Refusal(`${where}: ${remaining} is not a regular file in the run directory; run remaining-steps for ${turnKey} first`);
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
  checker.modeSources(turnKey);
  promptSourceCheck(checker, ledger, evidence, run, turnEntry, call.text, where);
  if (ledger.delegations.length === 0) sameTodolistCheck(checker, ledger, evidence, util.absolutePath(file));
  if (ledger.delegations.length === 0 && /\.md$/i.test(file)) {
    const refuse = (message) => { throw new Refusal(`${where}: ${message}`); };
    const prior = continuedRun(proseLines(fs.readFileSync(util.absolutePath(file), "utf8")), refuse);
    const mark = prior === null ? null : readPlanChange(prior, refuse);
    if (mark !== null && !mark.granted) {
      const planEntry = ledger.get(turnEntry.plan);
      const approval = evidence.approvals === undefined ? "no approval evidence"
        : evidence.approvals.byKey.get(planEntry === null ? undefined : planEntry.approval_ref)?.kind ?? "no approval record";
      checker.check(approval === "user-plan", where,
        `this run re-plans ${prior.split(path.sep).join("/")} after a plan change that did not go ahead unapproved, so its plan needs the user's approval (got ${approval})`);
    }
  }
  if (checker.violations.length > 0) {
    printViolations(checker);
    return 1;
  }
  process.stdout.write(`OK dispatch-check turn=${turnKey} route=${route} checks=${checker.checks}\n`);
  return 0;
}

function opRemainingSteps(args) {
  const { flags } = parseArguments(args, ["file", "key"]);
  const key = requireFlag(flags, "key");
  const index = util.absolutePath(requireFlag(flags, "file"));
  const refuse = (message) => { throw new Refusal(`remaining-steps: ${message}`); };
  if (!/^[0-9]{2,}[a-z]+$/.test(key)) throw new UsageError(`remaining-steps: invalid decision turn key: ${key}`);
  const ledger = readLedger(index);
  ledger.index();
  const { content, listed } = remainingList(index, ledger, refuse, key);
  const target = path.join(path.dirname(index), `${key}-remaining.md`);
  writeOnce(target, content, refuse);
  process.stdout.write(`OK remaining-steps file=${target} items=${listed}\n`);
  return 0;
}

// The state of each step number as the ledger records it: the record that
// decides it is the last turn or decision record whose key is the number, or
// the number with trailing letters, and the step is done when that record is
// a human decision or a turn whose last attempt ended ok.
function stepStates(ledger, numbers) {
  const lastAttempt = new Map();
  for (const { entry } of ledger.attempts) lastAttempt.set(entry.turn, entry);
  const deciding = new Map();
  for (const { entry } of ledger.records) {
    if (!(entry.record === "turn" || entry.record === "decision") || PAST_KINDS.includes(entry.kind) || typeof entry.key !== "string") continue;
    const number = numbers.has(entry.key) ? entry.key : originKey(entry.key);
    if (numbers.has(number)) deciding.set(number, entry);
  }
  const done = (number) => {
    const record = deciding.get(number);
    if (record === undefined) return false;
    if (record.record === "decision") return true;
    return lastAttempt.get(record.key)?.effective_status === "ok";
  };
  return { lastAttempt, deciding, done };
}

// The items of the run's last plan not yet done, as the numbered list
// remaining-steps and plan-change write. The step of the key they were given
// is never done: its decision is what the remaining steps are written for.
// An item part of whose turns are done names, for each, the deliverable that
// stands and the record that settled it.
function remainingList(index, ledger, refuse, key) {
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
  const { lastAttempt, deciding, done } = stepStates(ledger, new Set(table.items.flatMap((row) => row.turns)));
  const own = originKey(key);
  const settled = (turn) => turn !== own && done(turn);
  const standing = (turn) => {
    const record = deciding.get(turn);
    const fileOf = (turnKey) => lastAttempt.get(turnKey)?.file;
    if (record.record === "decision") return [fileOf(record.parent), record.file];
    if (record.kind === "decision-turn") return [fileOf(record.parent), fileOf(record.key)];
    return [fileOf(record.key)];
  };
  const lines = [];
  let listed = 0;
  for (const row of table.items) {
    const finished = row.turns.filter(settled);
    if (row.turns.length > 0 && finished.length === row.turns.length) continue;
    listed += 1;
    const [first, ...rest] = row.text.split("\n");
    lines.push(`${listed}. ${first}`, ...rest);
    if (finished.length > 0) {
      const files = finished.flatMap(standing);
      if (!files.every((file) => typeof file === "string" && file !== "")) {
        refuse(`a done turn of item ${row.item} records no deliverable file, or its settling record names none`);
      }
      lines.push(`   Already done: ${files.map((file) => file.split(/[\\/]/).pop()).join(", ")}`);
    }
  }
  if (listed === 0) refuse(`no remaining step: every item of plan ${plan} has run`);
  if (table.common !== undefined && !isText(table.common)) refuse(`${tableName} has a common block that is not text`);
  const head = table.common === undefined ? [] : [COMMON_LABEL, ...table.common.split("\n"), ""];
  return { content: `${[...head, ...lines].join("\n")}\n`, listed };
}

// Writes content to target unless the file there holds it already; anything
// else at that path is a refusal.
function writeOnce(target, content, refuse) {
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
}

// The plan-change mark of a run directory, or null when it has none; a file
// there that is not a plan-change record is a refusal.
function readPlanChange(run, refuse) {
  const file = path.join(run, PLAN_CHANGE);
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (err) {
    if (err && err.code === "ENOENT") return null;
    refuse(`cannot read ${file} (${(err && err.code) || "IO"})`);
  }
  let mark = null;
  try {
    mark = JSON.parse(text);
  } catch {
    mark = null;
  }
  const keys = isObject(mark) ? Object.keys(mark) : [];
  const wellFormed = keys.length === PLAN_CHANGE_FIELDS.length && PLAN_CHANGE_FIELDS.every((k) => keys.includes(k))
    && mark.record === "plan-change" && isText(mark.cause) && CAUSE_KINDS.includes(mark.cause_kind)
    && Number.isSafeInteger(mark.limit) && mark.limit >= 0 && Number.isSafeInteger(mark.used) && mark.used >= 0
    && typeof mark.granted === "boolean" && isText(mark.remaining);
  if (!wellFormed) refuse(`${file} is not a plan-change record`);
  return mark;
}

// How many re-plans of this invocation may go ahead without the user's
// approval, and how many have. A run that continues a run whose plan changed
// carries that mark's limit and count, one more when that change went ahead
// unapproved. Any other run takes its limit from its own auto: line (none, or
// no line, is 0; --auto is 2; --auto=<n> is n) and has used none.
function autoBudget(text, refuse) {
  const prose = proseLines(text);
  const autos = proseValues(prose, "auto");
  if (autos.length > 1) refuse(`the run index has ${autos.length} auto: lines; it has at most one`);
  let limit = 0;
  if (autos.length === 1 && autos[0] !== "none") {
    const match = AUTO_VALUE.exec(autos[0]);
    if (match === null || (match[1] !== undefined && !Number.isSafeInteger(Number(match[1])))) {
      refuse(`the auto: line holds ${JSON.stringify(autos[0])}, not none, --auto or --auto=<number>`);
    }
    limit = match[1] === undefined ? DEFAULT_AUTO : Number(match[1]);
  }
  const prior = continuedRun(prose, refuse);
  const mark = prior === null ? null : readPlanChange(prior, refuse);
  if (mark !== null) return { limit: mark.limit, used: mark.used + (mark.granted ? 1 : 0) };
  return { limit, used: 0 };
}

// The earlier run a run index names on its continues: line, or null when it
// names none; a line that names no existing directory is a refusal, never
// read as no earlier run.
function continuedRun(prose, refuse) {
  const continues = proseValues(prose, "continues")[0];
  if (continues === undefined) return null;
  const named = continues.replace(/[ \t]+\(.*$/, "");
  const prior = named === "" ? "" : util.absolutePath(named);
  let directory = false;
  try {
    directory = prior !== "" && fs.statSync(prior).isDirectory();
  } catch {
    directory = false;
  }
  if (!directory) refuse(`the continues: line names ${JSON.stringify(prior.split(path.sep).join("/"))}, which is not an existing directory`);
  return prior;
}

function opAutoBudget(args) {
  const { flags } = parseArguments(args, ["file"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (path.basename(index) !== "index.md") throw new UsageError("auto-budget: --file must be the run's index.md");
  const refuse = (message) => { throw new Refusal(`auto-budget: ${message}`); };
  let text;
  try {
    text = fs.readFileSync(index, "utf8");
  } catch {
    refuse(`cannot read ${index}`);
  }
  const budget = autoBudget(text, refuse);
  process.stdout.write(`OK auto-budget limit=${budget.limit} used=${budget.used}\n`);
  return 0;
}

// Marks that the run's plan changes at the ledger's last record: after a
// human decision, a decision turn that ended ok or a turn left stale-plan.
// Writes the remaining steps for the next run's plan and plan-change.json,
// which stops this run's dispatches, and answers whether the next plan may go
// ahead without the user's approval.
function opPlanChange(args) {
  const { flags } = parseArguments(args, ["file", "cause"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  const key = requireFlag(flags, "cause");
  if (path.basename(index) !== "index.md") throw new UsageError("plan-change: --file must be the run's index.md");
  if (!TURN_KEY.test(key)) throw new UsageError(`plan-change: invalid cause key: ${key}`);
  const refuse = (message) => { throw new Refusal(`plan-change: ${message}`); };
  let text;
  try {
    text = fs.readFileSync(index, "utf8");
  } catch {
    refuse(`cannot read ${index}`);
  }
  const ledger = readLedger(index, text);
  ledger.index();
  const run = path.dirname(index);
  const record = ledger.get(key);
  const lastAttempt = ledger.attempts.map(({ entry }) => entry).filter((entry) => entry.turn === key).pop();
  let kind = null;
  if (record !== null && record.record === "decision") kind = "human-decision";
  else if (record !== null && record.record === "turn" && lastAttempt?.effective_status === "stale-plan") kind = "stale-plan";
  else if (record !== null && record.record === "turn" && record.kind === "decision-turn" && lastAttempt?.effective_status === "ok") kind = "llm-decision";
  if (kind === null) refuse(`${key} is not a human decision record, a decision turn whose last attempt ended ok or a turn whose last attempt is stale-plan`);
  const lastRecord = ledger.records.map(({ entry }) => entry).filter((entry) => ["turn", "delegation", "attempt", "decision"].includes(entry.record)).pop();
  const atBoundary = kind === "human-decision" ? lastRecord === record : lastRecord !== undefined && lastRecord === lastAttempt;
  if (!atBoundary) refuse(`work is recorded after ${key}: the plan changes only at the ledger's last record`);
  const budget = autoBudget(text, refuse);
  const granted = kind !== "stale-plan" && budget.used < budget.limit;
  const target = path.join(run, `${key}-remaining.md`);
  const mark = { record: "plan-change", cause: key, cause_kind: kind, limit: budget.limit, used: budget.used, granted, remaining: path.basename(target) };
  const content = `${JSON.stringify(mark)}\n`;
  const markFile = path.join(run, PLAN_CHANGE);
  let held = null;
  try {
    held = fs.readFileSync(markFile);
  } catch (err) {
    if (!(err && err.code === "ENOENT")) refuse(`cannot read ${PLAN_CHANGE} (${(err && err.code) || "IO"})`);
  }
  if (held !== null && !held.equals(Buffer.from(content, "utf8"))) refuse(`${PLAN_CHANGE} already marks another plan change`);
  writeOnce(target, remainingList(index, ledger, refuse, key).content, refuse);
  if (held === null) {
    try {
      fs.writeFileSync(markFile, content, { flag: "wx" });
    } catch (err) {
      if (!(err && err.code === "EEXIST")) refuse(`cannot write ${PLAN_CHANGE} (${(err && err.code) || "IO"})`);
      let raced = null;
      try {
        raced = fs.readFileSync(markFile);
      } catch (readError) {
        refuse(`cannot read ${PLAN_CHANGE} (${(readError && readError.code) || "IO"})`);
      }
      if (!raced.equals(Buffer.from(content, "utf8"))) refuse(`${PLAN_CHANGE} already marks another plan change`);
      held = raced;
    }
  }
  process.stdout.write(`OK plan-change cause=${key} auto=${granted ? "yes" : "no"} limit=${budget.limit} used=${budget.used} remaining=${target}${held === null ? "" : " unchanged"}\n`);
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
const COMMON_LABEL = "Common to every step:";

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
  const turns = ledger.turns.map(({ entry }) => entry).filter((entry) => entry.plan === planId && entry.kind === "planned");
  if (turns.length === 0) refuse(`plan ${planId} has no planned turn`);
  const selectionKeys = ["source", "request", "scope_ref", "resolution_ref", "resolved_model", "granularity", "thinking"];
  const gaps = [];
  for (const turn of turns) {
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
  const agentInfo = new Map(turns.filter((turn) => !isParentTurn(turn)).map((turn) => {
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
  } else {
    [...byKey.keys()].forEach((key, position) => groupOf.set(key, position + 1));
  }

  if (table.common !== undefined && !isText(table.common)) refuse(`${tableName} has a common block that is not text`);
  const groupsOfItem = (number) => {
    const owner = table.items.find((row) => row.item === number);
    return new Set(owner === undefined ? [] : owner.turns.map((key) => groupOf.get(key)));
  };
  const splitCell = (item) => {
    const split = item.split;
    if (!isObject(split)) return NO_VALUE;
    if (split.reason === "user-edited") return "edited by the user";
    if (split.reason === null) {
      return `none needed (${split.exempt === "workflow-step" ? "another workflow step" : "the document sets a different model, thinking, agent or effort"})`;
    }
    let shown = `${split.reason}: ${split.text}`;
    if (split.reason === "parallel") {
      const own = groupsOfItem(item.item);
      const lead = /^\s*(\d+)/.exec(String(split.text));
      const partners = (lead === null ? [] : [Number(lead[1])]).filter((number) => number !== item.item && table.items.some((row) => row.item === number));
      const same = partners.some((number) => [...groupsOfItem(number)].some((group) => own.has(group)));
      shown += ` [${same ? "same" : "different"} group]`;
    }
    return shown;
  };
  const cell = (value) => String(value).replace(/\r?\n/g, " ").replace(/\|/g, "\\|");
  const rowFor = (item, turn) => {
    const step = `${item.item}: ${item.text.split("\n", 1)[0].trim()}`;
    if (turn === null) {
      return ["\u2014", step, `${item.mode} / not run`, ...Array(7).fill(NO_VALUE), splitCell(item)];
    }
    if (isParentTurn(turn)) {
      return [turn.key, step, `${NO_VALUE} / ${NO_VALUE}`, NO_VALUE, NO_VALUE, NO_VALUE, NO_VALUE, `${PARENT_ROUTE} / ${NO_VALUE}`,
        projects.get(turn.key) ?? "none (default)", String(groupOf.get(turn.key)), splitCell(item)];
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
      `${turn.mode}${turn.mode_source === undefined ? "" : ` (${turn.mode_source})`} / ${turn.role ?? NO_VALUE}`,
      agent,
      turn.effort === null || turn.effort === undefined ? NO_VALUE : `${turn.effort} (${turn.effort_source})`,
      `${model} \u2190 "${selection.request}" (${selection.source}, ${selection.scope_ref})`,
      thought,
      `${turn.dispatch_plan.route} / ${turn.deadline}s`,
      projects.get(turn.key) ?? "none (default)",
      String(groupOf.get(turn.key)),
      splitCell(item),
    ];
  };
  const rows = [];
  for (const item of table.items) {
    if (item.turns.length === 0) rows.push(rowFor(item, null));
    for (const key of item.turns) rows.push(rowFor(item, byKey.get(key)));
  }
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
  const agentGroups = new Map();
  for (const key of table.items.flatMap((item) => item.turns)) {
    const info = agentInfo.get(key);
    if (info === undefined || info.record === undefined) continue;
    const id = `${info.name}\u0000${info.scope ?? ""}`;
    if (!agentGroups.has(id)) agentGroups.set(id, { ...info, using: [] });
    agentGroups.get(id).using.push(byKey.get(key));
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
    if (table.common !== undefined) lines.push(COMMON_LABEL, ...table.common.split("\n"), "");
    for (const item of table.items) lines.push(`${item.item}. ${item.text}`);
  } else if (table.common !== undefined) {
    lines.push(COMMON_LABEL, ...table.common.split("\n"));
  }

  const content = `${lines.join("\n")}\n`;
  const target = path.join(run, `${planId}-table.md`);
  const presented = path.join(run, `${planId}${PRESENTED_SUFFIX}`);
  let drawn = true;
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
    drawn = false;
  }
  if (!auto) {
    if (drawn) {
      try {
        fs.writeFileSync(presented, "presented\n", { flag: "wx" });
      } catch (err) {
        if (!(err && err.code === "EEXIST")) refuse(`cannot write ${path.basename(presented)} (${(err && err.code) || "IO"})`);
      }
    } else if (!fs.existsSync(presented)) {
      refuse(`${path.basename(target)} was drawn with --auto and is not presented: present a plan drawn in a new run directory`);
    }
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

// The initial plan of a run that has no other plan, its source table and the
// run directory, or null when the ledger holds anything else.
function singleInitialPlan(index, refuse) {
  let text;
  try {
    text = fs.readFileSync(index, "utf8");
  } catch {
    return refuse(`cannot read ${index}`);
  }
  const ledger = readLedger(index, text);
  ledger.index();
  if (ledger.plans.length !== 1 || ledger.plans[0].entry.replaces !== null) return null;
  const plan = ledger.plans[0].entry;
  const run = path.dirname(index);
  return { ledger, plan, run, table: util.readJson(path.join(run, `${plan.id}-task-sources.json`)) };
}

// Whether the files a plan was drawn from still hold what its source table
// recorded: same, or edited when only steps.md changed, or changed.
function documentState(table) {
  const { currentSha256 } = require("./task_sources");
  const source = table.source;
  if (!isObject(source) || !isText(source.sha256)) return "changed";
  const own = currentSha256(source);
  if (own === null) return "changed";
  if (isObject(source.from)) {
    const original = currentSha256({ kind: "document", file: source.from.file, heading_line: source.from.heading_line });
    if (original !== source.from.sha256) return "changed";
    return own === source.sha256 ? "same" : "edited";
  }
  return own === source.sha256 ? "same" : "changed";
}

// Answers whether the run holds a plan that was presented and waits for the
// user: state=presented, state=edited when only steps.md changed since it was
// drawn, or state=none with the reason. It does not read the launch settings.
function opPlanState(args) {
  const { flags } = parseArguments(args, ["file", "input"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (path.basename(index) !== "index.md") throw new UsageError("plan-state: --file must be the run's index.md");
  const refuse = (message) => { throw new Refusal(`plan-state: ${message}`); };
  const none = (reason) => {
    process.stdout.write(`OK plan-state state=none reason=${reason}\n`);
    return 0;
  };
  const found = singleInitialPlan(index, refuse);
  if (found === null) return none("not-a-single-initial-plan");
  const { ledger, plan, run, table } = found;
  if (!fs.existsSync(path.join(run, `${plan.id}${PRESENTED_SUFFIX}`))) return none("not-presented");
  if (fs.existsSync(path.join(run, `${plan.id}${STARTED_SUFFIX}`)) || ledger.delegations.length > 0) return none("started");
  const approved = util.jsonLines(path.join(run, "approvals.jsonl"))
    .some(({ entry }) => entry.record === "approval" && entry.key === plan.approval_ref);
  if (approved) return none("approved");
  if (table === null || !isObject(table.source)) return none("no-source-table");
  if (flags.input !== undefined) {
    const input = util.absolutePath(flags.input);
    const named = [table.source.file, isObject(table.source.from) ? table.source.from.file : undefined].filter(isText);
    if (!named.some((candidate) => util.samePath(util.absolutePath(candidate), input))) return none("other-input");
  }
  const state = documentState(table);
  if (state === "changed") return none("document-changed");
  process.stdout.write(`OK plan-state state=${state === "edited" ? "edited" : "presented"} run=${run.split(path.sep).join("/")}\n`);
  return 0;
}

// Starts a plan's run: checks that the files still hold what the source table
// recorded, then makes the execution mark exclusively. A user-plan start needs
// the presented mark; an auto-invocation start needs it absent.
function opStartRun(args) {
  const { flags } = parseArguments(args, ["file", "approval"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  const approval = requireFlag(flags, "approval");
  if (path.basename(index) !== "index.md") throw new UsageError("start-run: --file must be the run's index.md");
  if (!APPROVAL_STARTS.includes(approval)) throw new UsageError(`start-run: --approval must be one of ${APPROVAL_STARTS.join(", ")}`);
  const refuse = (message) => { throw new Refusal(`start-run: ${message}`); };
  const found = singleInitialPlan(index, refuse);
  if (found === null) refuse("the ledger must hold the initial plan alone");
  const { ledger, plan, run, table } = found;
  const started = path.join(run, `${plan.id}${STARTED_SUFFIX}`);
  if (fs.existsSync(started) || ledger.delegations.length > 0) refuse(`plan ${plan.id} has started already`);
  if (table === null || !isObject(table.source)) refuse(`${plan.id}-task-sources.json is missing or unreadable`);
  const state = documentState(table);
  if (state === "changed") refuse("the document the plan was drawn from has changed since: draw the plan again");
  if (state === "edited") refuse("steps.md has changed since the plan was drawn: draw the plan again from it");
  const presented = fs.existsSync(path.join(run, `${plan.id}${PRESENTED_SUFFIX}`));
  if (approval === "user-plan" && !presented) refuse(`plan ${plan.id} was never presented, so the user cannot have approved it`);
  if (approval === "auto-invocation" && presented) refuse(`plan ${plan.id} was presented, so it starts on the user's approval`);
  try {
    fs.writeFileSync(started, `${approval}\n`, { flag: "wx" });
  } catch (err) {
    refuse(err && err.code === "EEXIST" ? `plan ${plan.id} has started already` : `cannot write ${path.basename(started)} (${(err && err.code) || "IO"})`);
  }
  process.stdout.write(`OK start-run plan=${plan.id} approval=${approval}\n`);
  return 0;
}

// Compares two runs' initial plans apart from the text of their steps and
// their plan ids: the turn count, every field of each pair of turns but
// plan and a step held as text, and the groups line.
function opPlanCompare(args) {
  const { flags } = parseArguments(args, ["file", "previous"]);
  const refuse = (message) => { throw new Refusal(`plan-compare: ${message}`); };
  const shape = (name) => {
    const index = util.absolutePath(requireFlag(flags, name));
    if (path.basename(index) !== "index.md") throw new UsageError(`plan-compare: --${name} must be a run's index.md`);
    const found = singleInitialPlan(index, refuse);
    if (found === null) refuse(`--${name} does not hold the initial plan alone`);
    const turns = found.ledger.turns.map(({ entry }) => entry).filter((entry) => entry.plan === found.plan.id && entry.kind === "planned");
    const prose = proseLines(fs.readFileSync(index, "utf8"));
    const groups = proseValues(prose, "groups").map((body) => body.split(";").map((part) => part.trim()))
      .filter((parts) => parts[0] === found.plan.id).map((parts) => parts.slice(1).join(";"));
    return { turns, groups };
  };
  const now = shape("file");
  const before = shape("previous");
  const differences = [];
  if (now.turns.length !== before.turns.length) differences.push(`turn count ${before.turns.length} -> ${now.turns.length}`);
  const shown = (value) => (value === undefined ? "absent" : JSON.stringify(value));
  const compare = (where, old, current) => {
    if (isObject(old) && isObject(current)) {
      for (const key of new Set([...Object.keys(old), ...Object.keys(current)])) compare(`${where}.${key}`, old[key], current[key]);
    } else if (JSON.stringify(old) !== JSON.stringify(current)) {
      differences.push(`${where} ${shown(old)} -> ${shown(current)}`);
    }
  };
  now.turns.forEach((turn, position) => {
    const old = before.turns[position];
    if (old === undefined) return;
    for (const key of new Set([...Object.keys(old), ...Object.keys(turn)])) {
      if (key === "plan" || (key === "step" && typeof old.step === "string" && typeof turn.step === "string")) continue;
      compare(`turn ${turn.key} ${key}`, old[key], turn[key]);
    }
  });
  if (JSON.stringify(now.groups) !== JSON.stringify(before.groups)) differences.push("groups line differs");
  if (differences.length > 0) {
    for (const difference of differences.slice(0, MAX_PRINTED_VIOLATIONS)) process.stdout.write(`VIOLATION ${difference}\n`);
    process.stdout.write(`FAILED ${differences.length} difference(s)\n`);
    return 1;
  }
  process.stdout.write(`OK plan-compare turns=${now.turns.length}\n`);
  return 0;
}

// The run's state as its ledger records it. A step is a planned turn no
// amendment superseded; it is done when its last record -- the last turn or
// human decision whose key is the step's, or the step's with trailing letters
// -- is a human decision or a turn whose last attempt ended ok. The run has
// ended when every step is done and no plan change is marked; otherwise it
// has stopped. Prints one row per turn of each item, then the OK line.
function opEndReport(args) {
  const { flags } = parseArguments(args, ["file"]);
  const index = util.absolutePath(requireFlag(flags, "file"));
  if (path.basename(index) !== "index.md") throw new UsageError("end-report: --file must be the run's index.md");
  const ledger = readLedger(index);
  ledger.index();
  if (ledger.plans.length === 0) throw new Refusal("end-report: the ledger has no plan");
  const run = path.dirname(index);
  let items;
  try {
    items = sourceItemsOf(run, ledger);
  } catch (err) {
    if (err instanceof Refusal) throw new Refusal(`end-report: ${err.message}`);
    throw err;
  }
  const superseded = new Set(ledger.amendments.flatMap(({ entry }) => entry.supersedes || []));
  const numbers = new Set(ledger.turns.map(({ entry }) => entry)
    .filter((entry) => entry.kind === "planned" && !superseded.has(entry.key)).map((entry) => entry.key));
  const { lastAttempt, deciding, done } = stepStates(ledger, numbers);
  const finished = [...numbers].every((number) => done(number));
  const marked = fs.existsSync(path.join(run, PLAN_CHANGE));
  const state = finished && !marked ? "ended" : "stopped";
  const deliverable = (file) => (isText(file) && file !== "-" ? file : NO_VALUE);
  const rows = [];
  let counted = 0;
  let completed = 0;
  for (const item of items) {
    const step = item.text.split("\n", 1)[0].trim();
    if (item.turns.length === 0) {
      rows.push([item.id, step, NO_VALUE, NO_VALUE, "not run", NO_VALUE]);
      continue;
    }
    counted += 1;
    if (item.turns.every((key) => done(key))) completed += 1;
    for (const key of item.turns) {
      const record = deciding.get(key);
      if (record === undefined) {
        rows.push([item.id, step, key, NO_VALUE, "not in the ledger", NO_VALUE]);
      } else if (record.record === "decision") {
        rows.push([item.id, step, key, record.key, "human decision", deliverable(record.file)]);
      } else {
        const attempt = lastAttempt.get(record.key);
        rows.push([item.id, step, key, record.key, attempt === undefined ? "no attempt" : attempt.effective_status,
          attempt === undefined ? NO_VALUE : deliverable(attempt.file)]);
      }
    }
  }
  const cell = (value) => String(value).replace(/\r?\n/g, " ").replace(/\|/g, "\\|");
  const line = (cells) => `| ${cells.map(cell).join(" | ")} |`;
  const header = ["Item", "Step", "Turn", "Record", "Status", "Deliverable"];
  const lines = [line(header), line(header.map(() => "---")), ...rows.map(line)];
  process.stdout.write(`${lines.join("\n")}\nOK end-report state=${state} items=${counted} done=${completed}\n`);
  return 0;
}

const USAGE = [
  `usage: node ${SCRIPT}.js validate --file <index.md|ledger.jsonl> [--approvals f] [--resolutions f] [--policy f]`,
  `       node ${SCRIPT}.js audit --file <...> [same evidence flags]`,
  `       node ${SCRIPT}.js remaining-steps --file <index.md> --key <decision turn key>`,
  `       node ${SCRIPT}.js end-report --file <index.md>`,
  `       node ${SCRIPT}.js auto-budget --file <index.md>`,
  `       node ${SCRIPT}.js plan-change --file <index.md> --cause <human decision key | decision turn key | stale-plan turn key>`,
  `       node ${SCRIPT}.js plan-table --file <index.md> [--auto]`,
  `       node ${SCRIPT}.js plan-state --file <index.md> [--input <document>]`,
  `       node ${SCRIPT}.js start-run --file <index.md> --approval <user-plan|auto-invocation>`,
  `       node ${SCRIPT}.js plan-compare --file <new index.md> --previous <old index.md>`,
  `       node ${SCRIPT}.js dispatch-check --file <index.md|ledger.jsonl> --turn <key> --call <saved assemble_turn.js output> [--deadline <seconds>, required for a Claude Code call] [same evidence flags]`,
];

module.exports = { readLedger };

if (require.main === module) runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  const rest = args.slice(1);
  if (operation === "validate") return opValidate(rest);
  if (operation === "audit") return opAudit(rest);
  if (operation === "remaining-steps") return opRemainingSteps(rest);
  if (operation === "end-report") return opEndReport(rest);
  if (operation === "auto-budget") return opAutoBudget(rest);
  if (operation === "plan-change") return opPlanChange(rest);
  if (operation === "plan-table") return opPlanTable(rest);
  if (operation === "plan-state") return opPlanState(rest);
  if (operation === "start-run") return opStartRun(rest);
  if (operation === "plan-compare") return opPlanCompare(rest);
  if (operation === "dispatch-check") return opDispatchCheck(rest);
  throw new UsageError(`unknown operation: ${operation}`);
});
