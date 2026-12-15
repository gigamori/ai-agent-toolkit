"use strict";

const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, foldPath, parseArguments, readJson, requireFlag, samePath } = require("./gate_util");
const { appendRecord, claim, holds, planHash, readRecords, replay } = require("./run_state");
const { currentSha256, initialTable, marksOfLine, publish, publishProblem } = require("./task_sources");
const { deliverablePath } = require("./turn_call");
const { editsTree, loadRun } = require("./exec_state");
const { workTree } = require("./work_tree");
const { resolveProject } = require("./taskflow_pj");
const { agentLine, agentWarnings, bindTurns, checkAgents, inexactSelections, normalizeAgents, normalizeHost, normalizeRoute, normalizeSelections, renderPolicy, renderResolutions, selectionCell } = require("./binding");

const LEDGER = "ledger.jsonl";
const RESOLUTIONS = "resolutions.jsonl";
const POLICY = "policy.jsonl";
const TURN_KEY = /^[0-9]{2,}$/;
const INPUT_FIELDS = ["plan", "approvalRef", "source", "items", "userEdited", "workflowSpec", "turns", "gates", "groups", "ws", "auto", "decider", "continues", "host", "selections", "route", "agents"];
const DECIDERS = ["human", "llm"];
const TURN_FIELDS = ["key", "mode", "role", "part", "inputs", "effort", "agent", "agentScope", "project", "selection", "deadline"];
const GATE_FIELDS = ["target", "holds", "carries"];
const APPROVAL_KINDS = ["user-plan", "auto-invocation"];
const MODES = ["survey", "plan", "execute", "debug", "review-process", "review-dev", "review-doc", "auto-survey", "auto-plan", "auto-execute"];

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const nonempty = (value) => typeof value === "string" && value.trim() !== "";
const baseMode = (mode) => (mode === "implement" ? "execute" : mode);

function onlyFields(object, allowed, label) {
  for (const name of Object.keys(object)) {
    if (!allowed.includes(name)) throw new UsageError(`${label} has an unknown field "${name}"`);
  }
}

function normalizeTurn(turn, index) {
  const label = `turn ${index + 1}`;
  if (!isObject(turn)) throw new UsageError(`${label} must be an object`);
  onlyFields(turn, TURN_FIELDS, label);
  if (typeof turn.key !== "string" || !TURN_KEY.test(turn.key)) throw new UsageError(`${label} needs a key of two or more digits`);
  if (turn.mode !== null && !nonempty(turn.mode)) throw new UsageError(`turn ${turn.key} needs a mode, or null for a parent step`);
  if (turn.mode !== null && !MODES.includes(turn.mode)) {
    throw new UsageError(`turn ${turn.key} has mode ${turn.mode}, which is not a mode a turn runs: one of ${MODES.join(", ")} (implement is written execute)`);
  }
  const inputs = turn.inputs === undefined ? [] : turn.inputs;
  if (!Array.isArray(inputs) || inputs.some((key) => typeof key !== "string")) throw new UsageError(`turn ${turn.key} inputs must be an array of turn keys`);
  for (const name of ["role", "part", "effort", "agent", "agentScope", "project", "selection"]) {
    if (turn[name] !== undefined && turn[name] !== null && !nonempty(turn[name])) throw new UsageError(`turn ${turn.key} ${name} must be text or null`);
  }
  if (turn.deadline !== undefined && turn.deadline !== null && !(Number.isInteger(turn.deadline) && turn.deadline >= 1)) {
    throw new UsageError(`turn ${turn.key} deadline must be a whole number of seconds or null`);
  }
  return {
    key: turn.key, mode: turn.mode, role: turn.role ?? null, part: turn.part ?? null, inputs,
    effort: turn.effort ?? null, agent: turn.agent ?? null, agentScope: turn.agentScope ?? null,
    project: turn.project === "none" ? null : turn.project ?? null,
    selection: turn.selection ?? null, deadline: turn.deadline ?? null,
  };
}

function normalizeGate(gate, index) {
  const label = `gate ${index + 1}`;
  if (!isObject(gate)) throw new UsageError(`${label} must be an object`);
  onlyFields(gate, GATE_FIELDS, label);
  if (gate.carries !== undefined && !nonempty(gate.carries)) throw new UsageError(`${label} carries must name a gate of the run it continues`);
  const target = gate.target === null && gate.carries !== undefined ? null : gate.target;
  if ((target !== null && typeof target !== "string") || !Array.isArray(gate.holds) || gate.holds.length === 0 || gate.holds.some((key) => typeof key !== "string")) {
    throw new UsageError(`${label} needs a target turn key (null only for a gate it carries) and a non-empty holds array of turn keys`);
  }
  return { target, holds: gate.holds, ...(gate.carries === undefined ? {} : { carries: gate.carries }) };
}

function ancestors(key, byKey) {
  const found = new Set();
  const stack = [...byKey.get(key).inputs];
  while (stack.length > 0) {
    const next = stack.pop();
    if (found.has(next)) continue;
    found.add(next);
    stack.push(...byKey.get(next).inputs);
  }
  return found;
}

function checkPlan(table, turns, gates, groups) {
  const refuse = (message) => { throw new Refusal(message); };
  if (turns.length === 0) refuse("a plan needs at least one turn");
  const byKey = new Map();
  for (const turn of turns) {
    if (byKey.has(turn.key)) refuse(`turn key ${turn.key} appears twice`);
    byKey.set(turn.key, turn);
  }
  const itemOf = new Map();
  for (const row of table.items) for (const key of row.turns) itemOf.set(key, row);
  for (const key of byKey.keys()) {
    if (!itemOf.has(key)) refuse(`turn ${key} belongs to no item of the source`);
  }
  for (const key of itemOf.keys()) {
    if (!byKey.has(key)) refuse(`item ${itemOf.get(key).item} lists turn ${key}, which the plan does not define`);
  }
  for (const turn of turns) {
    for (const input of turn.inputs) {
      if (!byKey.has(input)) refuse(`turn ${turn.key} takes input ${input}, which is not a turn of the plan`);
      if (input === turn.key) refuse(`turn ${turn.key} takes itself as input`);
    }
  }
  for (const turn of turns) {
    if (ancestors(turn.key, byKey).has(turn.key)) refuse(`turn ${turn.key} depends on itself through its inputs`);
  }
  const groupOf = new Map();
  groups.forEach((group, position) => {
    if (group.length === 0) refuse("a group is empty");
    for (const key of group) {
      if (!byKey.has(key)) refuse(`a group names turn ${key}, which the plan does not define`);
      if (groupOf.has(key)) refuse(`turn ${key} is in two groups`);
      groupOf.set(key, position);
    }
  });
  for (const key of byKey.keys()) {
    if (!groupOf.has(key)) refuse(`turn ${key} is in no group`);
  }
  for (const turn of turns) {
    for (const input of turn.inputs) {
      if (groupOf.get(input) >= groupOf.get(turn.key)) refuse(`turn ${turn.key} takes input ${input} from the same or a later group`);
    }
  }

  const carried = marksCarried(table);
  for (const row of table.items) {
    for (const key of row.turns) {
      const turn = byKey.get(key);
      if (turn.mode === null ? row.mode !== null : row.mode === null || baseMode(turn.mode) !== baseMode(row.mode)) {
        refuse(`turn ${key} has mode ${turn.mode}, but item ${row.item} is ${row.mode}: a turn takes the mode of the item it carries`);
      }
    }
    if (row.turns.length > 1) {
      const parts = row.turns.map((key) => byKey.get(key).part);
      if (parts.some((part) => part === null)) refuse(`item ${row.item} is split across turns, so each of its turns needs a part`);
      if (new Set(parts).size !== parts.length) refuse(`item ${row.item} gives two of its turns the same part`);
    }
    if (table.source.from !== undefined && (row.origins ?? []).length > 1) {
      const autos = row.origins.map((number) => autoOf(table.source.from, number));
      if (new Set(autos).size > 1) refuse(`item ${row.item} merges document items with different auto modes: keep auto and plain work in separate steps`);
    }
    if (typeof row.mode === "string" && row.mode.startsWith("auto-") && !carried(row)) {
      refuse(`item ${row.item} is ${row.mode}, but the document carries no ${row.mode} mark for it`);
    }
  }
  for (const turn of turns) {
    if (turn.mode === null) {
      if (groups[groupOf.get(turn.key)].length > 1) refuse(`turn ${turn.key} is a parent step and must be alone in its group`);
      continue;
    }
    for (const input of turn.inputs) {
      if (byKey.get(input).mode === null) refuse(`turn ${turn.key} takes input ${input}, a parent step with no deliverable to read`);
    }
  }
  const carriedBy = new Set();
  for (const gate of gates) {
    if (gate.carries !== undefined) {
      if (carriedBy.has(gate.carries)) refuse(`two gates carry gate ${gate.carries}`);
      carriedBy.add(gate.carries);
    }
    if (gate.target === null) {
      for (const key of gate.holds) if (!byKey.has(key)) refuse(`a gate holds turn ${key}, which the plan does not define`);
      continue;
    }
    if (!byKey.has(gate.target)) refuse(`a gate targets turn ${gate.target}, which the plan does not define`);
    for (const key of gate.holds) {
      if (!byKey.has(key)) refuse(`a gate holds turn ${key}, which the plan does not define`);
      if (key === gate.target) refuse(`the gate on turn ${gate.target} holds its own target`);
      if (ancestors(gate.target, byKey).has(key)) refuse(`the gate on turn ${gate.target} holds turn ${key}, which the target needs first`);
      if (groupOf.get(key) <= groupOf.get(gate.target)) refuse(`the gate on turn ${gate.target} holds turn ${key}, which runs in the same or an earlier group`);
    }
  }
}

function autoOf(from, number) {
  const found = from.marks.find((entry) => entry.item === number && entry.mark.startsWith("mode auto-"));
  return found === undefined ? null : found.mark;
}

function marksCarried(table) {
  const from = table.source.from;
  if (from === undefined) {
    return (row) => marksOfLine(row.text.split("\n", 1)[0]).includes(`mode ${row.mode}`);
  }
  return (row) => (row.origins ?? []).length > 0 && row.origins.every((number) => autoOf(from, number) === `mode ${row.mode}`);
}

const slashed = (p) => p.split(path.sep).join("/");
const cell = (value) => String(value).replace(/\r?\n/g, " ").replace(/\|/g, "\\|");

function taskFileOf(source) {
  if (source.kind === "taskflow-next-steps") return source.file;
  return isObject(source.from) && source.from.taskflow === true ? source.from.file : null;
}

function todolistKey(source) {
  const task = taskFileOf(source);
  if (task !== null) return `task:${foldPath(task)}`;
  return isObject(source.from) && nonempty(source.from.sha256) ? source.from.sha256 : source.sha256;
}

function scanRuns(run, key, exclude = []) {
  const parent = path.dirname(run);
  let names = [];
  try {
    names = fs.readdirSync(parent).sort();
  } catch {
    names = [];
  }
  const started = [];
  const uncontinued = [];
  let unmatched = 0;
  for (const name of names) {
    const other = path.join(parent, name);
    if (samePath(other, run) || exclude.some((entry) => samePath(entry, other))) continue;
    let stat = null;
    try {
      stat = fs.statSync(other);
    } catch {
      stat = null;
    }
    if (stat === null || !stat.isDirectory()) continue;
    const ledgerFile = path.join(other, LEDGER);
    if (!fs.existsSync(ledgerFile)) {
      if (fs.existsSync(path.join(other, "index.md"))) unmatched += 1;
      continue;
    }
    let entries;
    let replayed;
    try {
      entries = readRecords(ledgerFile);
      replayed = replay(entries);
    } catch (error) {
      if (error instanceof Refusal) { unmatched += 1; continue; }
      throw error;
    }
    const found = entries.map((entry) => entry.record).find((row) => row.record === "plan");
    if (found === undefined) continue;
    if (!isObject(found.plan) || !isObject(found.plan.source)) { unmatched += 1; continue; }
    if (todolistKey(found.plan.source) !== key) continue;
    if (holds(replayed, "start", found.id)) started.push(slashed(other));
    if (holds(replayed, "replan", found.id) && !holds(replayed, "continue", found.id)) uncontinued.push(slashed(other));
  }
  return { started, uncontinued, unmatched };
}

function splitCell(split) {
  if (!isObject(split)) return "\u2014";
  if (split.reason === "user-edited") return "edited by the user";
  if (split.reason === null) return `none needed (${split.exempt})`;
  return `${split.reason}: ${split.text}`;
}

const DESIGN_LAUNCH = /^step-design-[0-9]+\.json$/;

function designLaunches(run) {
  let names;
  try {
    names = fs.readdirSync(run);
  } catch {
    return 0;
  }
  return names.filter((name) => DESIGN_LAUNCH.test(name) && readJson(path.join(run, name))?.record === "step-design-launch").length;
}

function planTable(id, hash, plan, run, scan) {
  const dash = "\u2014";
  const gateOf = new Map(plan.gates.filter((gate) => gate.target !== null).map((gate) => [gate.target, gate]));
  const heldBy = new Map();
  for (const gate of plan.gates) for (const key of gate.holds) heldBy.set(key, gate.target ?? `carried:${gate.carries}`);
  const byKey = new Map(plan.turns.map((turn) => [turn.key, turn]));
  const header = ["Step", "Turn", "Mode / Role", "Part", "Inputs", "Deliverable", "Gate", "Agent", "Model", "Deadline", "Project", "Split", "Group"];
  const groupNumber = new Map();
  plan.groups.forEach((group, position) => group.forEach((key) => groupNumber.set(key, position + 1)));
  const rows = [];
  for (const item of plan.items) {
    const step = `${item.item}: ${item.text.split("\n", 1)[0].trim()}`;
    if (item.turns.length === 0) {
      rows.push([step, dash, `${item.mode} / not run`, ...Array(8).fill(dash), splitCell(item.split), dash]);
      continue;
    }
    for (const key of item.turns) {
      const turn = byKey.get(key);
      const gate = gateOf.get(key);
      const gateCell = gate !== undefined ? `gate: holds ${gate.holds.join(", ")}` : heldBy.has(key) ? `held by the gate on ${heldBy.get(key)}` : dash;
      rows.push([
        step, key, turn.role === null ? turn.mode ?? dash : `${turn.mode} / ${turn.role}`, turn.part ?? dash,
        turn.inputs.length === 0 ? dash : turn.inputs.join(", "),
        turn.mode === null ? dash : path.posix.basename(deliverablePath(run, turn)), gateCell,
        turn.agent === null ? "default" : `${turn.agent}${turn.agentScope === null ? "" : ` [${turn.agentScope}]`}`,
        turn.selection === null ? dash : `${turn.selection}: ${selectionCell(plan.selections[turn.selection])}`, turn.deadline === null ? dash : `${turn.deadline}s`,
        turn.project ?? "none", splitCell(item.split), groupNumber.get(key),
      ]);
    }
  }
  const lines = [`Plan ${id} (hash ${hash})`, "", `| ${header.join(" | ")} |`, `| ${header.map(() => "---").join(" | ")} |`,
    ...rows.map((row) => `| ${row.map(cell).join(" | ")} |`), ""];
  lines.push(`Route: native subagent on ${plan.host.harness === "pi" ? "Pi" : "Claude Code"} (${plan.route.state}); default agent ${plan.host.agent}`);
  for (const record of plan.agents) lines.push(agentLine(record));
  for (const warning of agentWarnings(plan)) lines.push(`Warning: ${warning.text}${warning.autoStops ? ": --auto cannot start this plan" : ""}`);
  for (const name of Object.keys(plan.selections)) {
    const selection = plan.selections[name];
    const asked = selection.request.replace(/\s+/g, " ").trim().slice(0, 120);
    lines.push(`Selection ${name}: ${selectionCell(selection)}; ${selection.source} request "${asked}"; ${selection.granularity}${selection.resolutionRef === null ? "" : `; resolution ${selection.resolutionRef}`}`);
    if (selection.match !== "exact") lines.push(`Warning: selection ${name} matched its request as ${selection.match}, not exact: --auto cannot start this plan`);
  }
  lines.push(`Automatic: ${plan.auto === null ? "none" : `--auto=${plan.auto}`}`);
  lines.push(`Decider: ${plan.decider}`);
  const sourceItems = isObject(plan.source.from) ? plan.source.from.items : plan.items.length;
  const parentSteps = plan.turns.filter((turn) => turn.mode === null).length;
  lines.push(`Cost forecast: source items ${sourceItems}, plan steps ${plan.items.length}, delegations ${plan.turns.length - parentSteps}, parent steps ${parentSteps}, conditional 0, groups ${plan.groups.length}, step-design launches used ${designLaunches(run)}`);
  if (plan.ws !== null) lines.push(`Work place: ${plan.ws}`);
  const editing = plan.turns.filter((turn) => editsTree(turn.mode)).map((turn) => turn.key);
  if (editing.length > 0) {
    const seen = plan.ws === null ? { unavailable: "the plan names no work place (ws)" } : workTree(plan.ws);
    if (seen.unavailable === undefined) lines.push(`Changed files: observed in ${seen.repo}`);
    else lines.push(`Warning: the changed files of turn${editing.length > 1 ? "s" : ""} ${editing.join(", ")} cannot be observed (${seen.unavailable})`);
  }
  if (plan.continues !== null) {
    lines.push(`Continues: ${plan.continues.run} (automatic re-plans used ${plan.continues.used}; ${plan.continues.granted ? "this plan may start unapproved" : "this plan waits for the user's approval"})`);
    for (const note of plan.continues.ambiguous) lines.push(`Warning: ${note}; this plan waits for the user's approval`);
    for (const ground of plan.continues.grounds) {
      const said = [ground.answer, ground.evidence].filter((part) => typeof part === "string" && part.trim() !== "").map((part) => part.replace(/\s+/g, " ").trim().slice(0, 200)).join("; ");
      lines.push(`Basis: step ${ground.item} rests on ${ground.token} (${ground.by}: ${said})`);
    }
  }
  lines.push(`Same todolist: ${scan.started.length === 0 ? "none" : scan.started.join(", ")}`);
  if (scan.unmatched > 0) lines.push(`Unmatched runs: ${scan.unmatched}`);
  for (const gate of plan.gates) {
    const what = gate.target === null ? `the work of gate ${gate.carries} in the run this plan continues` : `turn ${gate.target}`;
    lines.push(`Human gate: ${what} must be approved by a person before turn ${gate.holds.join(", ")}`);
  }
  return `${lines.join("\n")}\n`;
}

function fixedPlan(table, turns, gates, groups, projects, auto, decider, ws, host, selections, route, agents) {
  return {
    ws,
    host,
    selections,
    route,
    agents,
    auto,
    decider,
    continues: null,
    groups,
    projects,
    source: table.source,
    common: table.common ?? null,
    items: table.items.map((row) => ({ item: row.item, text: row.text, mode: row.mode, turns: row.turns, split: row.split ?? null, origins: row.origins ?? null, bases: row.bases ?? null })),
    turns,
    gates,
  };
}

function rootOf(plan) {
  const from = plan.source.from;
  if (isObject(from)) return { file: from.file, sha256: from.sha256, task: from.taskflow === true };
  return { file: plan.source.file, sha256: plan.source.sha256, task: plan.source.kind === "taskflow-next-steps" };
}

function originsOf(plan, key) {
  const item = plan.items.find((row) => row.turns.includes(key));
  if (item === undefined) return null;
  if (isObject(plan.source.from)) return Array.isArray(item.origins) && item.origins.length > 0 ? item.origins : null;
  return [item.item];
}

function basesOf(plan, key) {
  const item = plan.items.find((row) => row.turns.includes(key));
  return item !== undefined && Array.isArray(item.bases) && item.bases.length > 0 ? item.bases : null;
}

function groundsOf(prior, plan, ambiguous, refuse) {
  const answers = new Map((prior.replanned.data.remaining.answers ?? []).map((entry) => [entry.token, entry]));
  const modes = new Set(prior.plan.turns.map((turn) => baseMode(turn.mode)).filter((mode) => mode !== null));
  const grounds = [];
  for (const item of plan.items) {
    const bases = item.bases ?? [];
    for (const token of bases) {
      const answer = answers.get(token);
      if (answer === undefined) refuse(`step ${item.item} rests on ${token}, which is no answer of the run it continues (it holds: ${answers.size === 0 ? "none" : [...answers.keys()].join(", ")})`);
      grounds.push({ item: item.item, token, kind: answer.kind, by: answer.by, answer: answer.answer, evidence: answer.evidence });
      if (!answer.changes_plan) ambiguous.push(`step ${item.item} rests on ${token}, an answer that does not change the remaining steps, so the work it adds is not asked for`);
    }
    if (bases.length > 0 && item.turns.length > 0 && !modes.has(baseMode(item.mode))) {
      ambiguous.push(`step ${item.item} adds ${item.mode} work, and the run it continues planned no ${item.mode} step`);
    }
  }
  return grounds;
}

function readContinued(input, run) {
  const named = path.resolve(input.continues);
  if (samePath(named, run)) throw new Refusal("a plan cannot continue its own run directory");
  let prior;
  try {
    prior = loadRun(named);
  } catch (error) {
    if (error instanceof Refusal) throw new Refusal(`the run it continues, ${slashed(named)}, does not read: ${error.message}`);
    throw error;
  }
  if (prior.replanned === null) throw new Refusal(`${slashed(named)} did not re-plan: only a run that ended in a re-plan is continued`);
  if (holds(prior.replayed, "continue", prior.planId)) throw new Refusal(`${slashed(named)} is already continued by another plan`);
  return prior;
}

function checkContinuation(prior, plan) {
  const refuse = (message) => { throw new Refusal(message); };
  const priorRoot = rootOf(prior.plan);
  const root = isObject(plan.source.from) ? plan.source.from : null;
  if (root === null || !samePath(root.file, priorRoot.file) || (root.taskflow === true) !== priorRoot.task) {
    refuse(`a continuing plan is steps.md written from the ${priorRoot.task ? "task file" : "document"} of the run it continues, ${slashed(priorRoot.file)}`);
  }
  const changed = root.sha256 !== priorRoot.sha256;
  const record = prior.replanned.data;
  const open = record.remaining.gates;
  const ambiguous = [];
  if (changed) ambiguous.push(`the document changed since the run it continues was planned, so its item numbers cannot be compared with this plan's: ${slashed(priorRoot.file)}`);
  if (record.cause !== undefined && record.cause !== null && record.cause.stale_plan !== undefined) ambiguous.push(`the resolution of attempt ${record.cause.stale_plan} changed after the run it continues was approved: ${record.cause.detail}`);
  for (const gate of plan.gates) {
    if (gate.carries !== undefined && !open.some((entry) => entry.id === gate.carries)) refuse(`a gate carries ${gate.carries}, which is no unresolved gate of the run it continues`);
  }
  const byKey = new Map(plan.turns.map((turn) => [turn.key, turn]));
  for (const old of open) {
    const gate = plan.gates.find((entry) => entry.carries === old.id);
    if (gate === undefined) refuse(`the run it continues leaves the gate ${old.id} unresolved: carry it with a gate that names it in carries`);
    if (gate.target === null && old.state !== "question") refuse(`the gate carrying ${old.id} has no target, but that gate's target was not finished: target the turn that carries its work`);
    for (const held of old.holds) {
      if (changed) { ambiguous.push(`turn ${held}, which gate ${old.id} held, cannot be matched to this plan's turns because the document changed`); continue; }
      const heldOrigins = originsOf(prior.plan, held);
      if (heldOrigins === null) { ambiguous.push(`turn ${held}, which gate ${old.id} held, names no document item, so its work cannot be matched to this plan's turns`); continue; }
      const matches = plan.turns.filter((turn) => (originsOf(plan, turn.key) ?? []).some((number) => heldOrigins.includes(number)));
      for (const turn of matches.filter((entry) => entry.key !== gate.target)) {
        if (!gate.holds.includes(turn.key)) refuse(`turn ${turn.key} carries the work of turn ${held}, which gate ${old.id} held, but the gate carrying ${old.id} does not hold it`);
      }
      if (gate.target === null || !matches.some((entry) => entry.key === gate.target)) continue;
      const heldPart = prior.turns.get(held).part;
      const targetPart = byKey.get(gate.target).part;
      if (matches.length === 1 || (heldPart !== null && heldPart === targetPart)) refuse(`turn ${gate.target} carries the work of turn ${held}, which gate ${old.id} held, but it is that gate's target`);
      if (heldPart === null || targetPart === null) ambiguous.push(`turn ${gate.target}, the target of the gate carrying ${old.id}, and turn ${held}, which that gate held, come from the same document item, so its work cannot be matched to one turn`);
    }
  }
  const grounds = groundsOf(prior, plan, ambiguous, refuse);
  for (const turn of plan.turns) {
    if (originsOf(plan, turn.key) !== null || basesOf(plan, turn.key) !== null) continue;
    ambiguous.push(`turn ${turn.key} names no document item and no answer of the run it continues, so the work it adds is not grounded${open.length > 0 && !changed ? " and it cannot be matched against the unresolved gates" : ""}`);
  }
  return {
    run: slashed(prior.run), plan: prior.planId,
    chain: [...((prior.plan.continues ?? null) === null ? [] : prior.plan.continues.chain), slashed(prior.run)],
    used: record.auto.used + (record.auto.granted ? 1 : 0), granted: record.auto.granted,
    gates: open, ambiguous, grounds,
  };
}

function readInput(file) {
  let input;
  try {
    input = JSON.parse(fs.readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
  } catch (error) {
    throw new UsageError(`cannot read the init input: ${(error && error.code) || "not valid JSON"}`);
  }
  if (!isObject(input)) throw new UsageError("the init input must be a JSON object");
  onlyFields(input, INPUT_FIELDS, "input");
  if (!Array.isArray(input.turns)) throw new UsageError("the init input needs a turns array");
  if (input.gates !== undefined && !Array.isArray(input.gates)) throw new UsageError("gates must be an array");
  if (input.groups !== undefined && (!Array.isArray(input.groups) || input.groups.some((group) => !Array.isArray(group) || group.some((key) => typeof key !== "string")))) {
    throw new UsageError("groups must be an array of arrays of turn keys");
  }
  if (input.ws !== undefined && !nonempty(input.ws)) throw new UsageError("ws must be a workspace path");
  if (input.auto !== undefined && !(Number.isSafeInteger(input.auto) && input.auto >= 0)) {
    throw new UsageError("auto must be the number of re-plans --auto allows (0 or more), or absent without --auto");
  }
  if (input.continues !== undefined && !nonempty(input.continues)) throw new UsageError("continues must be the run directory the plan continues");
  if (input.continues !== undefined && input.auto !== undefined) throw new UsageError("a plan that continues a run takes --auto from that run: drop auto");
  if (input.decider !== undefined && !DECIDERS.includes(input.decider)) throw new UsageError(`decider must be ${DECIDERS.join(" or ")}, or absent for human`);
  if (input.continues !== undefined && input.decider !== undefined) throw new UsageError("a plan that continues a run takes --decider from that run: drop decider");
  return input;
}

function runDirOf(flags) {
  const run = path.resolve(requireFlag(flags, "run"));
  let stat;
  try {
    stat = fs.statSync(run);
  } catch {
    stat = null;
  }
  if (stat === null || !stat.isDirectory()) throw new Refusal(`${run} is not a directory`);
  return run;
}

function evidenceProblem(run) {
  const there = [RESOLUTIONS, POLICY].find((name) => fs.existsSync(path.join(run, name)));
  return there === undefined ? null : `${slashed(path.join(run, there))} already exists: a changed plan is a new run directory`;
}

function writeEvidence(run, planId, plan) {
  const problem = evidenceProblem(run);
  if (problem !== null) throw new Refusal(problem);
  for (const [name, text] of [[RESOLUTIONS, renderResolutions(planId, plan)], [POLICY, renderPolicy(planId, plan)]]) {
    fs.writeFileSync(path.join(run, name), text, { flag: "wx" });
  }
}

function opInit(args) {
  const { flags, positional } = parseArguments(args, ["run", "input"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = runDirOf(flags);
  const input = readInput(requireFlag(flags, "input"));
  const { host, defaultDeadline } = normalizeHost(input.host);
  const selections = normalizeSelections(input.selections, host.harness);
  const route = normalizeRoute(input.route);
  const records = normalizeAgents(input.agents, host.harness);
  const turns = bindTurns(host, defaultDeadline, selections, input.turns.map(normalizeTurn));
  const agents = checkAgents(host, records, turns);
  const gates = (input.gates ?? []).map(normalizeGate);
  const ledgerFile = path.join(run, LEDGER);
  if (readRecords(ledgerFile).some((entry) => entry.record.record === "plan")) {
    throw new Refusal(`${ledgerFile} already holds a plan: a changed plan is a new run directory`);
  }
  const sources = { origin: "initial" };
  for (const name of ["plan", "approvalRef", "source", "items", "userEdited", "workflowSpec"]) {
    if (input[name] !== undefined) sources[name] = input[name];
  }
  const sourcesFile = path.join(run, `${input.plan}-sources-input.json`);
  if (typeof input.plan !== "string" || !/^[A-Za-z0-9_][A-Za-z0-9._-]*$/.test(input.plan)) throw new UsageError("plan must be a plain name");
  fs.writeFileSync(sourcesFile, JSON.stringify(sources));
  const table = initialTable(sourcesFile);
  const groups = input.groups ?? turns.map((turn) => [turn.key]);
  checkPlan(table, turns, gates, groups);
  let ws = null;
  if (input.ws !== undefined) {
    const resolved = path.resolve(input.ws);
    let directory = false;
    try {
      directory = fs.statSync(resolved).isDirectory();
    } catch {
      directory = false;
    }
    if (!directory) throw new Refusal(`ws ${slashed(resolved)} is not a directory`);
    ws = slashed(resolved);
  }
  const projects = {};
  for (const name of new Set(turns.map((turn) => turn.project).filter((project) => project !== null))) {
    if (input.ws === undefined) throw new UsageError(`turn names project ${name}, so the init input needs ws`);
    const resolved = resolveProject(path.resolve(input.ws), name);
    if (resolved.failure !== undefined) throw new Refusal(resolved.failure);
    projects[name] = { dir: resolved.dir, index: resolved.index, rules: resolved.rules };
  }
  const prior = input.continues === undefined ? null : readContinued(input, run);
  const plan = prior === null
    ? fixedPlan(table, turns, gates, groups, projects, input.auto ?? null, input.decider ?? "human", ws, host, selections, route, agents)
    : fixedPlan(table, turns, gates, groups, projects, prior.plan.auto, prior.plan.decider, ws, host, selections, route, agents);
  if (prior !== null) plan.continues = checkContinuation(prior, plan);
  else {
    if (gates.some((gate) => gate.carries !== undefined)) throw new UsageError("a gate carries another gate only in a plan that continues a run");
    const based = plan.items.find((item) => (item.bases ?? []).length > 0);
    if (based !== undefined) throw new Refusal(`step ${based.item} names a basis, but this plan continues no run: a basis is an answer of the run it continues`);
  }
  const hash = planHash(plan);
  const scan = scanRuns(run, todolistKey(table.source), prior === null ? [] : plan.continues.chain);
  if (prior === null && scan.uncontinued.length > 0) {
    throw new Refusal(`this todolist has a run that re-planned and not continued: ${scan.uncontinued.join(", ")}; continue that run instead`);
  }
  const shownTable = planTable(input.plan, hash, plan, run, scan);
  const unwritable = publishProblem(sourcesFile, table) ?? evidenceProblem(run);
  if (unwritable !== null) throw new Refusal(unwritable);
  if (prior !== null) {
    const continued = claim(prior.ledgerFile, { kind: "continue", keys: [prior.planId], data: { at: Date.now(), run: slashed(run), plan: input.plan } });
    if (!continued.won) throw new Refusal(`${slashed(prior.run)} is already continued by another plan`);
  }
  publish(sourcesFile, table);
  writeEvidence(run, input.plan, plan);
  fs.writeFileSync(path.join(run, `${input.plan}-table.md`), shownTable);
  appendRecord(ledgerFile, { record: "plan", id: input.plan, hash, plan, approvalRef: input.approvalRef, shown: { same: scan.started, unmatched: scan.unmatched } });
  process.stdout.write(`OK init plan=${input.plan} hash=${hash} items=${table.items.length} turns=${turns.length} gates=${gates.length}\n${shownTable}`);
  return 0;
}

function opApprove(args) {
  const { flags, positional } = parseArguments(args, ["run", "plan", "hash", "kind", "evidence"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = runDirOf(flags);
  const planId = requireFlag(flags, "plan");
  const hash = requireFlag(flags, "hash");
  const kind = requireFlag(flags, "kind");
  if (!APPROVAL_KINDS.includes(kind)) throw new UsageError(`--kind must be one of ${APPROVAL_KINDS.join(", ")}`);
  const evidence = requireFlag(flags, "evidence");
  if (!nonempty(evidence)) throw new UsageError("--evidence must name the approval");
  const ledgerFile = path.join(run, LEDGER);
  const entries = readRecords(ledgerFile);
  const found = entries.map((entry) => entry.record).find((row) => row.record === "plan" && row.id === planId);
  if (found === undefined) throw new Refusal(`${ledgerFile} holds no plan ${planId}`);
  if (planHash(found.plan) !== found.hash) throw new Refusal(`the stored plan ${planId} no longer matches its own hash: it was altered after init`);
  if (hash !== found.hash) throw new Refusal(`the approval names plan hash ${hash}, but plan ${planId} is ${found.hash}: approve the plan that was presented`);
  if (currentSha256(found.plan.source) !== found.plan.source.sha256) {
    throw new Refusal(`the source of plan ${planId} changed since init: run init again and present the new plan`);
  }
  const from = found.plan.source.from ?? null;
  const fromSource = from === null ? null
    : from.taskflow === true ? { kind: "taskflow-next-steps", file: from.file } : { kind: "document", file: from.file, heading_line: from.heading_line };
  if (from !== null && currentSha256(fromSource) !== from.sha256) {
    throw new Refusal(`the document plan ${planId}'s steps were written from changed since init: run init again and present the new plan`);
  }
  if (kind === "auto-invocation" && found.plan.auto === null) {
    throw new Refusal(`plan ${planId} was not launched with --auto: present its table and wait for the user's approval`);
  }
  if (holds(replay(entries), "start", planId)) {
    throw new Refusal(`needs-human: plan ${planId} was already started`);
  }
  const inexact = kind === "auto-invocation" ? inexactSelections(found.plan) : [];
  if (inexact.length > 0) {
    throw new Refusal(`needs-human: ${inexact.map((name) => `selection ${name} matched its request as ${found.plan.selections[name].match}`).join("; ")}: only an exact match may start unapproved: present plan ${planId} and wait for the user's approval`);
  }
  const agentStops = kind === "auto-invocation" ? agentWarnings(found.plan).filter((warning) => warning.autoStops) : [];
  if (agentStops.length > 0) {
    throw new Refusal(`needs-human: ${agentStops.map((warning) => warning.text).join("; ")}: present plan ${planId} and wait for the user's approval`);
  }
  const continues = found.plan.continues ?? null;
  if (kind === "auto-invocation" && continues !== null) {
    if (!continues.granted) throw new Refusal(`the re-plan of ${continues.run} was not granted an automatic start: present this plan and wait for the user's approval`);
    if (continues.ambiguous.length > 0) throw new Refusal(`plan ${planId} cannot be matched to ${continues.run}: ${continues.ambiguous.join("; ")}: present it and wait for the user's approval`);
  }
  const started = scanRuns(run, todolistKey(found.plan.source), continues === null ? [] : continues.chain).started;
  if (kind === "auto-invocation" && started.length > 0) {
    throw new Refusal(`needs-human: this todolist already has a started run: ${started.join(", ")}`);
  }
  const shown = new Set(isObject(found.shown) && Array.isArray(found.shown.same) ? found.shown.same : []);
  const late = started.find((other) => !shown.has(other));
  if (late !== undefined) throw new Refusal(`needs-human: ${late} started this todolist after plan ${planId} was presented`);
  const result = claim(ledgerFile, { kind: "start", keys: [planId], data: { approval: kind, evidence, hash } });
  if (!result.won) throw new Refusal(`needs-human: another start of plan ${planId} was recorded first`);
  process.stdout.write(`OK approve plan=${planId} hash=${hash} kind=${kind}\n`);
  return 0;
}

module.exports = { opInit, opApprove, checkPlan, fixedPlan };
