"use strict";

const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, foldPath, parseArguments, readJson, requireFlag, samePath } = require("./gate_util");
const { HARNESS_NAMES, appendRecord, claim, currentSession, effectiveHarness, holds, planHash, readRecords, replay, unfinished } = require("./run_state");
const { currentSha256, initialTable, marksOfLine, publish, publishProblem, quotesOf, withoutMetadata } = require("./task_sources");
const { checkBody } = require("./assemble_turn");
const { deliverablePath } = require("./turn_call");
const { answersOf, checkLedgerForm, decide, editsTree, effectivePlan, gateId, loadRun, stoppedRemaining, untilOf } = require("./exec_state");
const { FlagProblem, TokenProblem, hasToken, launchFlags, outsideMessage, planTokensSaid, settingsLine, startScope, untilSaid } = require("./launch_flags");
const { workTree } = require("./work_tree");
const { resolveProject } = require("./taskflow_pj");
const { agentLine, agentWarnings, bindTurns, checkAgents, checkEnvironment, environmentLine, inexactSelections, normalizeAgents, normalizeHost, normalizeRoute, normalizeSelections, selectionCell } = require("./binding");

const LEDGER = "ledger.jsonl";
const TURN_KEY = /^[0-9]{2,}$/;
const INPUT_FIELDS = ["plan", "approvalRef", "source", "items", "userEdited", "workflowSpec", "turns", "gates", "groups", "ws", "flags", "follows", "continues", "host", "selections", "route", "agents"];
const KINDS = ["user-plan", "auto-invocation", "continue-request"];
const REQUEST_FILE = "request.md";
const TODOLIST_FILE = "input-todolist.md";
const TURN_FIELDS = ["key", "mode", "role", "part", "inputs", "effort", "agent", "agentScope", "project", "selection", "deadline"];
const GATE_FIELDS = ["target", "holds", "carries", "basis"];
const MODES = ["survey", "plan", "execute", "debug", "review-process", "review-dev", "review-doc", "auto-survey", "auto-plan", "auto-execute"];

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const nonempty = (value) => typeof value === "string" && value.trim() !== "";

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
  if (gate.basis !== undefined && !nonempty(gate.basis)) throw new UsageError(basisMissing(label));
  return { target, holds: gate.holds, ...(gate.basis === undefined ? {} : { basis: gate.basis }), ...(gate.carries === undefined ? {} : { carries: gate.carries }) };
}

const basisMissing = (label) => `${label} needs a basis: words of the text of its target's step or of a step it holds, which the person reads in the table (a gate that carries another may leave it out)`;

// textChecked: the gates whose basis must be found in the steps' text.
function checkPlan(table, turns, gates, groups, textChecked = gates) {
  const refuse = (message) => { throw new Refusal(message); };
  const byKey = new Map();
  for (const turn of turns) {
    if (byKey.has(turn.key)) refuse(`turn key ${turn.key} appears twice`);
    byKey.set(turn.key, turn);
  }
  const groupOf = new Map();
  groups.forEach((group, position) => {
    for (const key of group) {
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
      if (turn.mode === null ? row.mode !== null : row.mode === null || turn.mode !== row.mode) {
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
  const itemOf = new Map(table.items.map((row) => [row.item, row]));
  for (const row of table.items) {
    if (row.when === undefined) continue;
    const earlier = itemOf.get(row.when);
    const label = `step ${row.item} waits on step ${row.when}`;
    if (row.turns.length === 0 || row.mode === null) refuse(`${label}, but it runs no turn: only a step that runs a delegated turn can be conditional`);
    if (earlier.turns.length === 0) refuse(`${label}, which runs no turn`);
    if (earlier.mode === null) refuse(`${label}, which is a parent step: a parent step declares no follow-up`);
    for (const key of row.turns) {
      if (!byKey.get(key).inputs.some((input) => earlier.turns.includes(input))) refuse(`${label}, but turn ${key} takes no input from it`);
    }
    for (const gate of gates) {
      if (row.turns.includes(gate.target)) refuse(`step ${row.item} is conditional, so no human gate can wait on its approval: turn ${gate.target} is the target of a gate`);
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
    for (const key of gate.holds) {
      if (!byKey.has(key)) refuse(`a gate holds turn ${key}, which the plan does not define`);
      if (groupOf.get(key) <= groupOf.get(gate.target)) refuse(`the gate on turn ${gate.target} holds turn ${key}, which runs in the same or an earlier group`);
    }
  }
  checkGateBasis(table, textChecked, refuse);
}

const squeezed = (text) => String(text).replace(/\s+/g, " ").trim();

// The user's words a plan may quote for (split: approval): the document its
// steps come from, request.md, and what a person answered in the run it
// continues and the runs of that run's chain.
function userWords(table, run, prior) {
  const read = (file) => {
    try {
      return fs.readFileSync(file, "utf8");
    } catch {
      return "";
    }
  };
  const texts = [read(isObject(table.source.from) ? table.source.from.file : table.source.file), read(path.join(run, REQUEST_FILE))];
  if (prior !== null) {
    const chain = (prior.plan.continues ?? null) === null ? [] : prior.plan.continues.chain;
    for (const st of [...chain.map((dir) => loadRun(dir)), prior]) {
      for (const entry of answersOf(st)) {
        if (entry.by === "human") texts.push(entry.kind === "decision" ? entry.answer : entry.evidence);
      }
    }
  }
  return texts.filter((text) => typeof text === "string").map(squeezed).join("\n");
}

// The steps that wait for a person's approval, (split: approval), each with
// the first of the user's words its split-reason quotes. A quote the user's
// words do not hold goes back to the step-design child.
function approvalWaits(table, run, prior) {
  const waits = new Map();
  const marked = table.items.filter((row) => isObject(row.split) && row.split.reason === "approval");
  if (marked.length === 0) return waits;
  const words = userWords(table, run, prior);
  for (const row of marked) {
    const quotes = quotesOf(row.split.text);
    if (quotes.length === 0) continue;
    const label = isObject(table.source.from) ? `steps.md step ${row.item}` : `split-reasons.md entry ${row.item}`;
    const missing = quotes.find((quote) => !words.includes(squeezed(quote)));
    if (missing !== undefined) {
      throw new UsageError(`${label} quotes "${missing}" for (split: approval), which none of the user's words holds (the document, request.md, a person's answer of a run this plan continues): quote the words that ask for the approval; when only a deliverable or a decision request proposes it, take the approval wait out of the steps`);
    }
    waits.set(row.item, quotes[0]);
  }
  return waits;
}

// The gates the plan records, each with its basis, and those whose basis the
// steps' text must hold. A gate that carries one of the run this plan
// continues keeps that gate's basis. In steps a step-design child wrote
// (written), a gate stands on the user's words a step it holds quotes for
// (split: approval), and every such step is held by a gate. Otherwise the
// input's basis stands.
function settledGates(table, gates, waits, prior, written) {
  const rowOf = (key) => table.items.find((row) => row.turns.includes(key));
  const textChecked = [];
  const settled = gates.map((gate, index) => {
    const { basis, ...rest } = gate;
    if (gate.carries !== undefined) {
      const earlier = prior === null ? undefined : prior.plan.gates.find((entry) => gateId(entry) === gate.carries);
      if (earlier === undefined) return gate;
      return earlier.basis === undefined ? rest : { ...rest, basis: earlier.basis };
    }
    if (written) {
      const held = [...new Set(gate.holds.map(rowOf).filter((row) => row !== undefined))].sort((a, b) => a.item - b.item);
      if (held.length === 0) return gate;
      const marked = held.find((row) => waits.has(row.item));
      if (marked === undefined) {
        throw new UsageError(`steps.md step ${held[0].item}: a gate holds this step, and no step that gate holds carries (split: approval): mark the step that waits for a person's approval with the user's words, or take the approval wait out of the steps`);
      }
      return { ...rest, basis: waits.get(marked.item) };
    }
    if (basis === undefined) throw new UsageError(basisMissing(`gate ${index + 1}`));
    textChecked.push(gate);
    return gate;
  });
  if (written) {
    for (const [item, quote] of waits) {
      const row = table.items.find((entry) => entry.item === item);
      if (row.turns.length === 0 || settled.some((gate) => gate.holds.some((key) => row.turns.includes(key)))) continue;
      throw new Refusal(`step ${item} waits for a person's approval ((split: approval): "${quote}"), and no gate holds turn ${row.turns.join(", ")}: add a gate that holds them, with the turn whose work is approved as its target`);
    }
  }
  return { gates: settled, textChecked };
}

function checkGateBasis(table, gates, refuse) {
  const rowOf = (key) => table.items.find((row) => row.turns.includes(key));
  for (const gate of gates) {
    if (gate.basis === undefined) continue;
    const target = gate.target === null ? undefined : rowOf(gate.target);
    const rows = [target, ...gate.holds.map(rowOf)].filter((row) => row !== undefined);
    if (rows.some((row) => squeezed(row.text).includes(squeezed(gate.basis)))) continue;
    const where = gate.target === null ? `the gate carrying ${gate.carries}` : `the gate on turn ${gate.target}`;
    const text = gate.target === null || target === undefined ? "of a step it holds" : `of step ${target.item} or of a step it holds`;
    refuse(`the basis of ${where} is not in the text ${text}: "${squeezed(gate.basis)}"`);
  }
}

function autoOf(from, number) {
  const found = from.marks.find((entry) => entry.item === number && entry.mark.startsWith("mode auto-"));
  return found === undefined ? null : found.mark;
}

function droppedMarks(plan) {
  const from = plan.source.from;
  if (!isObject(from) || !Array.isArray(from.marks)) return [];
  const named = new Set(plan.items.flatMap((item) => item.origins ?? []));
  const individualMarks = (mark) => {
    const workflow = /^\(workflow-step: (.*)\)$/.exec(mark);
    return workflow === null ? [mark] : workflow[1].split(",").map((id) => `(workflow-step: ${id.trim()})`);
  };
  const carried = new Set(plan.items.flatMap((item) => marksOfLine(item.text.split("\n", 1)[0]).flatMap(individualMarks)));
  const found = [];
  for (const { item, mark: original } of from.marks) {
    if (plan.continues !== null && !named.has(item)) continue;
    for (const mark of individualMarks(original)) {
      if (carried.has(mark)) continue;
      const last = found[found.length - 1];
      if (last !== undefined && last.item === item) last.marks.push(mark);
      else found.push({ item, marks: [mark] });
    }
  }
  const shown = found.map(({ item, marks }) => `document item ${item}: ${marks.join(", ")}`);
  const reported = new Set(found.flatMap(({ marks }) => marks));
  const steps = (plan.continues ?? null) === null || !Array.isArray(plan.continues.carried) ? [] : plan.continues.carried.flatMap((entry) => entry.steps);
  const seen = new Set();
  for (const { step, line } of steps) {
    if (seen.has(step)) continue;
    seen.add(step);
    const missing = marksOfLine(line).flatMap(individualMarks).filter((mark) => !carried.has(mark) && !reported.has(mark));
    for (const mark of missing) reported.add(mark);
    if (missing.length > 0) shown.push(`step ${step} of ${plan.continues.run}: ${missing.join(", ")}`);
  }
  return shown;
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
  const unstarted = [];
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
    try {
      checkLedgerForm(ledgerFile, found, replayed, entries);
    } catch (error) {
      if (error instanceof Refusal) { unmatched += 1; continue; }
      throw error;
    }
    if (holds(replayed, "start", found.id) && !holds(replayed, "settle", found.id)) started.push(slashed(other));
    if (!holds(replayed, "start", found.id)) unstarted.push({ run: slashed(other), id: found.id, at: typeof found.plan.at === "number" ? found.plan.at : 0 });
    if (holds(replayed, "replan", found.id) && !holds(replayed, "continue", found.id)) uncontinued.push(slashed(other));
  }
  return { started, unstarted, uncontinued, unmatched };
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

function originText(plan, key, forStart) {
  const { token, origin } = plan.launch[key];
  if (origin === "request") return `${token} from request.md`;
  if (origin === "carried") return `${token} carried from ${plan.follows ?? plan.continues.run}`;
  return origin === "task" && !forStart ? "taskflow task default" : "default";
}

const startLine = (plan) => `Start: ${plan.start} (${originText(plan, "auto", true)})`;
const replansLine = (plan) => `Re-plans: ${plan.auto} (${originText(plan, "auto", false)})`;
const deciderLine = (plan) => `Decider: ${plan.decider} (${originText(plan, "decider", false)})`;

function continuesLine(plan) {
  const { run, stopped, used, granted } = plan.continues;
  return `Continues: ${run} (${stopped ? "the run stopped; " : ""}automatic re-plans used ${used}; ${granted ? "this plan may start unapproved" : "this plan waits for the user's approval"})`;
}

function planTable(id, hash, plan, run, scan) {
  const dash = "\u2014";
  const gateOf = new Map(plan.gates.filter((gate) => gate.target !== null).map((gate) => [gate.target, gate]));
  const heldBy = new Map();
  for (const gate of plan.gates) for (const key of gate.holds) heldBy.set(key, gate.target ?? `carried:${gate.carries}`);
  const byKey = new Map(plan.turns.map((turn) => [turn.key, turn]));
  const header = ["Step", "Turn", "Mode / Role", "Part", "Inputs", "Deliverable", "Gate", "Agent", "Model", "Deadline", "Project", "Split", "Group", "Runs"];
  const runs = (item) => (item.when === null || item.when === undefined ? "always" : `only when step ${item.when} leaves work`);
  const groupNumber = new Map();
  plan.groups.forEach((group, position) => group.forEach((key) => groupNumber.set(key, position + 1)));
  const rows = [];
  for (const item of plan.items) {
    const step = `${item.item}: ${item.text.split("\n", 1)[0].trim()}`;
    if (item.turns.length === 0) {
      rows.push([step, dash, `${item.mode} / not run`, ...Array(8).fill(dash), splitCell(item.split), dash, runs(item)]);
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
        turn.project ?? "none", splitCell(item.split), groupNumber.get(key), runs(item),
      ]);
    }
  }
  const lines = [`Plan ${id} (hash ${hash})`, "", `| ${header.join(" | ")} |`, `| ${header.map(() => "---").join(" | ")} |`,
    ...rows.map((row) => `| ${row.map(cell).join(" | ")} |`), ""];
  if (plan.turns.length === 0) lines.push("No turn runs: every step is interactive, for the user to take up");
  lines.push(`Route: native subagent on ${plan.host.harness === "pi" ? "Pi" : "Claude Code"} (${plan.route.state}); default agent ${plan.host.agent}`);
  const environment = environmentLine(plan);
  if (environment !== null) lines.push(environment);
  for (const record of plan.agents) lines.push(agentLine(record));
  for (const warning of agentWarnings(plan)) lines.push(`Warning: ${warning.text}${warning.autoStops ? ": --auto cannot start this plan" : ""}`);
  for (const name of Object.keys(plan.selections)) {
    const selection = plan.selections[name];
    const asked = selection.request.replace(/\s+/g, " ").trim().slice(0, 120);
    lines.push(`Selection ${name}: ${selectionCell(selection)}; ${selection.source} request "${asked}"; ${selection.granularity}${selection.resolutionRef === null ? "" : `; resolution ${selection.resolutionRef}`}`);
    if (selection.match !== "exact") lines.push(`Warning: selection ${name} matched its request as ${selection.match}, not exact: --auto cannot start this plan`);
  }
  const dropped = droppedMarks(plan);
  if (dropped.length > 0) lines.push(`Warning: marks the document gives and no step carries (${dropped.join("; ")}): --auto cannot start this plan`);
  lines.push(startLine(plan), replansLine(plan), deciderLine(plan));
  const sourceItems = isObject(plan.source.from) ? plan.source.from.items : plan.items.length;
  const parentSteps = plan.turns.filter((turn) => turn.mode === null).length;
  lines.push(`Cost forecast: source items ${sourceItems}, plan steps ${plan.items.length}, delegations ${plan.turns.length - parentSteps}, parent steps ${parentSteps}, conditional ${plan.items.filter((item) => item.when !== null).length}, groups ${plan.groups.length}, step-design launches used ${designLaunches(run)}`);
  if (plan.ws !== null) lines.push(`Work place: ${plan.ws}`);
  const editing = plan.turns.filter((turn) => editsTree(turn.mode)).map((turn) => turn.key);
  if (editing.length > 0) {
    const seen = plan.ws === null ? { unavailable: "the plan names no work place (ws)" } : workTree(plan.ws);
    if (seen.unavailable === undefined) lines.push(`Changed files: observed in ${seen.repo}`);
    else lines.push(`Warning: the changed files of turn${editing.length > 1 ? "s" : ""} ${editing.join(", ")} cannot be observed (${seen.unavailable})`);
  }
  if (plan.continues !== null) {
    lines.push(continuesLine(plan));
    if (plan.continues.until !== null) lines.push(`Unreleased scope: --until=${plan.continues.until} (steps after ${plan.continues.until} of ${plan.continues.run}: ${plan.continues.outside.join("; ")})`);
    for (const note of plan.continues.ambiguous) lines.push(`Warning: ${note}; this plan waits for the user's approval`);
    for (const entry of plan.continues.carried) {
      lines.push(`Carries: step ${entry.item} carries on ${entry.steps.map(({ step, line }) => `step ${step} (${withoutMetadata(line).trim()})`).join(", ")} of ${plan.continues.run}`);
    }
    for (const ground of plan.continues.grounds) {
      const said = [ground.answer, ground.evidence].filter((part) => typeof part === "string" && part.trim() !== "").map((part) => part.replace(/\s+/g, " ").trim().slice(0, 200)).join("; ");
      lines.push(`Basis: step ${ground.item} rests on ${ground.token} (${ground.by}: ${said})`);
    }
  }
  lines.push(`Same todolist: ${scan.started.length === 0 ? "none" : scan.started.join(", ")}`);
  if (scan.unmatched > 0) lines.push(`Unmatched runs: ${scan.unmatched}`);
  for (const gate of plan.gates) {
    const what = gate.target === null ? `the work of gate ${gate.carries} in the run this plan continues` : `turn ${gate.target}`;
    lines.push(`Human gate: ${what} must be approved by a person before turn ${gate.holds.join(", ")}${gate.basis === undefined ? "" : `; basis: "${squeezed(gate.basis)}"`}`);
  }
  return `${lines.join("\n")}\n`;
}

function fixedPlan(table, turns, gates, groups, projects, settings, ws, host, selections, route, agents) {
  return {
    ws,
    host,
    selections,
    route,
    agents,
    start: settings.start,
    auto: settings.auto,
    decider: settings.decider,
    flags: settings.flags,
    launch: settings.launch,
    follows: settings.follows,
    at: settings.at,
    continues: null,
    groups,
    projects,
    source: table.source,
    common: table.common ?? null,
    items: table.items.map((row) => ({ item: row.item, text: row.text, mode: row.mode, turns: row.turns, split: row.split ?? null, origins: row.origins ?? null, bases: row.bases ?? null, carries: row.carries ?? null, when: row.when ?? null })),
    turns,
    gates,
  };
}

function rootOf(plan) {
  const from = plan.source.from;
  if (isObject(from)) return { file: from.file, sha256: from.sha256, task: from.taskflow === true };
  return { file: plan.source.file, sha256: plan.source.sha256, task: plan.source.kind === "taskflow-next-steps" };
}

function originsOfItem(plan, item) {
  if (isObject(plan.source.from)) return Array.isArray(item.origins) && item.origins.length > 0 ? item.origins : null;
  return [item.item];
}

function originsOf(plan, key) {
  const item = plan.items.find((row) => row.turns.includes(key));
  return item === undefined ? null : originsOfItem(plan, item);
}

function carriesOf(plan, key) {
  const item = plan.items.find((row) => row.turns.includes(key));
  return item !== undefined && Array.isArray(item.carries) && item.carries.length > 0 ? item.carries : null;
}

function basesOf(plan, key) {
  const item = plan.items.find((row) => row.turns.includes(key));
  return item !== undefined && Array.isArray(item.bases) && item.bases.length > 0 ? item.bases : null;
}

const REQUEST_TOKEN = "request";

function requestAdded(run, prior) {
  const read = (file) => {
    try {
      return fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n");
    } catch {
      return null;
    }
  };
  const now = read(path.join(run, REQUEST_FILE));
  if (now === null) return { file: slashed(path.join(run, REQUEST_FILE)), added: null };
  const before = read(path.join(prior.run, REQUEST_FILE)) ?? "";
  const extended = now.startsWith(before);
  return { file: slashed(path.join(run, REQUEST_FILE)), extended, added: (extended ? now.slice(before.length) : now).trim() };
}

function groundsOf(prior, plan, ambiguous, refuse, request) {
  const answers = new Map((prior.continued.remaining.answers ?? []).map((entry) => [entry.token, entry]));
  const modes = new Set(prior.plan.turns.map((turn) => turn.mode).filter((mode) => mode !== null));
  const grounds = [];
  for (const item of plan.items) {
    const bases = item.bases ?? [];
    const fromItems = Array.isArray(item.origins) && item.origins.length > 0;
    const weak = [];
    let changes = false;
    for (const token of bases) {
      if (token === REQUEST_TOKEN) {
        if (!prior.continued.stopped) refuse(`step ${item.item} rests on request, which only a stopped run's continuation has: the request.md of a re-planned run's continuation is the earlier one`);
        if (request.added === null || request.added === "") refuse(`step ${item.item} rests on request, but request.md holds no text beyond the one of ${slashed(prior.run)}`);
        grounds.push({ item: item.item, token, kind: "request", by: "user", answer: request.added, evidence: request.file });
        changes = true;
        continue;
      }
      const answer = answers.get(token);
      if (answer === undefined) refuse(`step ${item.item} rests on ${token}, which is no answer of the run it continues (it holds: ${answers.size === 0 ? "none" : [...answers.keys()].join(", ")})`);
      grounds.push({ item: item.item, token, kind: answer.kind, by: answer.by, answer: answer.answer, evidence: answer.evidence });
      if (answer.changes_plan) changes = true;
      else weak.push(token);
    }
    if (!fromItems && !changes && weak.length > 0) {
      ambiguous.push(`step ${item.item} rests on ${weak.join(", ")}, ${weak.length === 1 ? "an answer that does not change" : "answers that do not change"} the remaining steps, so the work it adds is not asked for`);
    }
    if (bases.length > 0 && item.turns.length > 0 && editsTree(item.mode) && !modes.has(item.mode)) {
      ambiguous.push(`step ${item.item} adds ${item.mode} work, and the run it continues planned no ${item.mode} step`);
    }
  }
  return grounds;
}

function continuedOf(prior) {
  if (prior.replanned !== null) return { ...prior.replanned.data, stopped: false };
  const decided = decide(prior);
  const remaining = stoppedRemaining(prior, decided);
  if (remaining === null) {
    const hint = decided.action === "replan" ? "run next on it first, which records the re-plan" : "it still has work to do or an answer to wait for: resume it instead";
    throw new Refusal(`${slashed(prior.run)} is neither re-planned nor stopped (next would say ${decided.action}): ${hint}`);
  }
  const used = (prior.plan.continues ?? null) === null ? 0 : prior.plan.continues.used;
  return { cause: remaining.cause, auto: { limit: prior.settings.auto, used, granted: false }, remaining, stopped: true };
}

function readContinued(input, run) {
  const named = path.resolve(input.continues);
  if (samePath(named, run)) throw new Refusal("a plan cannot continue its own run directory");
  const prior = loadRun(named);
  prior.continued = continuedOf(prior);
  return prior;
}

function checkNotContinued(prior) {
  if (holds(prior.replayed, "continue", prior.planId)) throw new Refusal(`${slashed(prior.run)} is already continued by another plan`);
}

// The (carries:) marks of a continuing plan's steps, checked against the open
// steps of the run it continues, and the document items of the steps they
// name added to their origins while the document is the one that run was
// planned from.
function carriedOf(prior, table) {
  const marked = table.items.filter((row) => Array.isArray(row.carries));
  if (marked.length === 0) return;
  const open = [...new Set(prior.continued.remaining.open.map((entry) => entry.item))].sort((a, b) => a - b);
  for (const row of marked) {
    const wrong = row.carries.find((number) => !open.includes(number));
    if (wrong !== undefined) {
      throw new UsageError(`steps.md step ${row.item} carries step ${wrong}, which is no open step of the run it continues (its open steps: ${open.length === 0 ? "none" : open.join(", ")})`);
    }
  }
  const from = table.source.from;
  if (!isObject(from) || from.sha256 !== rootOf(prior.plan).sha256) return;
  for (const row of marked) {
    const inherited = row.carries.flatMap((number) => originsOfItem(prior.plan, prior.plan.items.find((entry) => entry.item === number)) ?? []);
    const union = [...new Set([...(row.origins ?? []), ...inherited])].sort((a, b) => a - b);
    if (union.length > 0) row.origins = union;
  }
}

function checkContinuation(prior, plan, run) {
  const refuse = (message) => { throw new Refusal(message); };
  const priorRoot = rootOf(prior.plan);
  const root = isObject(plan.source.from) ? plan.source.from : null;
  if (root === null || !samePath(root.file, priorRoot.file) || (root.taskflow === true) !== priorRoot.task) {
    refuse(`a continuing plan is steps.md written from the ${priorRoot.task ? "task file" : "document"} of the run it continues, ${slashed(priorRoot.file)}`);
  }
  const changed = root.sha256 !== priorRoot.sha256;
  const record = prior.continued;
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
    for (const held of old.holds) {
      const heldOrigins = originsOf(prior.plan, held);
      const heldItem = prior.plan.items.find((row) => row.turns.includes(held)).item;
      const carrying = (key) => (carriesOf(plan, key) ?? []).includes(heldItem);
      if (heldOrigins === null && !plan.turns.some((turn) => carrying(turn.key))) { ambiguous.push(`turn ${held}, which gate ${old.id} held, names no document item and no step of this plan carries it, so its work cannot be matched to this plan's turns`); continue; }
      const matches = plan.turns.filter((turn) => carrying(turn.key) || (heldOrigins !== null && (originsOf(plan, turn.key) ?? []).some((number) => heldOrigins.includes(number))));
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
  for (const entry of unfinished(prior)) {
    ambiguous.push(`attempt ${entry.attempt}${entry.call_id === null ? "" : ` (call ${entry.call_id})`} of the run it continues may still be running: ${entry.why}`);
  }
  const grounds = groundsOf(prior, plan, ambiguous, refuse, requestAdded(run, prior));
  const carried = [];
  for (const item of plan.items) {
    if (!Array.isArray(item.carries)) continue;
    const named = item.carries.map((number) => prior.plan.items.find((row) => row.item === number));
    carried.push({ item: item.item, steps: named.map((row) => ({ step: row.item, line: row.text.split("\n", 1)[0].trim() })) });
    if (item.turns.length > 0 && !named.some((row) => row.mode === item.mode)) {
      ambiguous.push(`step ${item.item} is ${item.mode} work and carries step ${item.carries.join(", ")} of the run it continues, which ${item.carries.length === 1 ? "is" : "are"} ${[...new Set(named.map((row) => row.mode ?? "parent"))].join(", ")} work`);
    }
  }
  for (const turn of plan.turns) {
    if (originsOf(plan, turn.key) !== null || basesOf(plan, turn.key) !== null || carriesOf(plan, turn.key) !== null) continue;
    ambiguous.push(`turn ${turn.key} names no document item and no answer of the run it continues, so the work it adds is not grounded${open.length > 0 && !changed ? " and it cannot be matched against the unresolved gates" : ""}`);
  }
  const until = untilOf(prior);
  const outside = until === null ? [] : prior.plan.items.filter((row) => row.item > until).map((row) => `${row.item}: ${withoutMetadata(row.text).split("\n", 1)[0].trim()}`);
  return {
    run: slashed(prior.run), plan: prior.planId,
    chain: [...((prior.plan.continues ?? null) === null ? [] : prior.plan.continues.chain), slashed(prior.run)],
    used: record.auto.used + (record.auto.granted ? 1 : 0), granted: record.auto.granted,
    stopped: record.stopped, until, outside,
    gates: open, ambiguous, grounds, carried,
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
  if (input.auto !== undefined || input.decider !== undefined) throw new UsageError("auto and decider are no init fields: pass the launch's tokens in flags");
  onlyFields(input, INPUT_FIELDS, "input");
  if (!Array.isArray(input.turns)) throw new UsageError("the init input needs a turns array");
  if (input.gates !== undefined && !Array.isArray(input.gates)) throw new UsageError("gates must be an array");
  if (input.groups !== undefined && (!Array.isArray(input.groups) || input.groups.some((group) => !Array.isArray(group) || group.some((key) => typeof key !== "string")))) {
    throw new UsageError("groups must be an array of arrays of turn keys");
  }
  if (input.ws !== undefined && !nonempty(input.ws)) throw new UsageError("ws must be a workspace path");
  if (input.continues !== undefined && !nonempty(input.continues)) throw new UsageError("continues must be the run directory the plan continues");
  if (input.follows !== undefined && !nonempty(input.follows)) throw new UsageError("follows must be the run directory the plan follows");
  if (input.follows !== undefined && input.continues !== undefined) throw new UsageError("follows and continues cannot be given together");
  if (input.flags !== undefined && (!Array.isArray(input.flags) || input.flags.some((token) => typeof token !== "string"))) {
    throw new UsageError("flags must be an array of the launch's tokens, each as the launch text has it");
  }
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

function flagFailure(error) {
  if (error instanceof FlagProblem) return new Refusal(error.message);
  if (error instanceof TokenProblem) return new UsageError(error.message);
  return error;
}

function launchTokens(run, input) {
  const tokens = input.flags ?? [];
  try {
    launchFlags(tokens, [], false);
  } catch (error) {
    throw flagFailure(error);
  }
  if (tokens.length === 0) return tokens;
  let request;
  try {
    request = fs.readFileSync(path.join(run, REQUEST_FILE), "utf8");
  } catch {
    throw new UsageError(`flags name tokens of the launch, so ${REQUEST_FILE} must hold the launch text in the run directory`);
  }
  for (const token of tokens) {
    if (!hasToken(request, token)) throw new UsageError(`${token} is not in ${REQUEST_FILE}: pass only the tokens the launch text holds, word for word`);
  }
  return tokens;
}

function checkTodolist(run, input) {
  const source = input.source;
  if (!isObject(source) || source.kind !== "document" || typeof source.file !== "string" || !samePath(source.file, path.join(run, TODOLIST_FILE))) return;
  const read = (file) => fs.readFileSync(file, "utf8").replace(/\r\n/g, "\n");
  let request;
  try {
    request = read(path.join(run, REQUEST_FILE));
  } catch {
    throw new UsageError(`${TODOLIST_FILE} is a stretch of the user's launch text, so ${REQUEST_FILE} must be in the run directory`);
  }
  let body;
  try {
    body = read(source.file).trim();
  } catch {
    return;
  }
  if (!request.includes(body)) throw new UsageError(`${TODOLIST_FILE} is not a stretch of ${REQUEST_FILE}: save the user's launch text after its leading tokens as it stands, never a todolist you wrote`);
}

function readFollowed(input, run) {
  const named = path.resolve(input.follows);
  if (samePath(named, run)) throw new Refusal("a plan cannot follow its own run directory");
  return loadRun(named);
}

function launchOf(own, prior, followed, table, run) {
  const carried = prior !== null ? prior.settings.flags : followed !== null ? followed.settings.flags : [];
  const read = (body) => {
    try {
      return body();
    } catch (error) {
      throw flagFailure(error);
    }
  };
  const isTask = taskFileOf(table.source) !== null;
  let mine = own;
  let given = null;
  const notes = [];
  if (prior !== null) {
    given = read(() => launchFlags(own, [], false));
    if (given.scope.tokens.length > 0) throw new UsageError("a plan that continues a run takes no start token at init: the user gives --until or --release-gates when approving");
    mine = [];
    const request = prior.continued.stopped ? requestAdded(run, prior) : null;
    if (request !== null && request.added !== null && request.extended && request.added !== "") {
      const said = read(() => planTokensSaid(request.added));
      mine = said.tokens;
      for (const token of said.outside) notes.push(`${outsideMessage(`the continuation request in ${REQUEST_FILE}`, token)}: it was not applied (the user sets it by writing it first, or mentions it in backticks)`);
    }
  }
  const found = read(() => launchFlags(mine, carried, isTask));
  if (given !== null && given.flags.length > 0) {
    const withGiven = read(() => launchFlags(given.flags, found.flags, isTask));
    if (withGiven.start !== found.start || withGiven.auto !== found.auto || withGiven.decider !== found.decider) {
      throw new UsageError(`a plan that continues a run takes its settings from that run and from the leading tokens of the continuation request (${found.flags.join(" ") || "none"}), and flags would give ${withGiven.flags.join(" ")}: leave the plan tokens out of flags`);
    }
  }
  return {
    notes,
    scope: prior !== null ? { until: null, release: null, tokens: [] } : found.scope,
    settings: {
      start: found.start, auto: found.auto, decider: found.decider, flags: found.flags,
      launch: { auto: { token: found.tokens.auto, origin: found.origin.auto }, decider: { token: found.tokens.decider, origin: found.origin.decider } },
      follows: followed === null ? null : slashed(followed.run),
      at: Date.now(),
    },
  };
}

function opInit(args) {
  const { flags, positional } = parseArguments(args, ["run", "input"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = runDirOf(flags);
  const input = readInput(requireFlag(flags, "input"));
  const own = launchTokens(run, input);
  checkTodolist(run, input);
  const { host, defaultDeadline } = normalizeHost(input.host);
  const selections = normalizeSelections(input.selections, host.harness);
  const route = normalizeRoute(input.route);
  const records = normalizeAgents(input.agents);
  const turns = bindTurns(defaultDeadline, input.turns.map(normalizeTurn));
  checkEnvironment(host, selections, turns);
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
  if (input.continues !== undefined) sources.continuing = true;
  const sourcesFile = path.join(run, `${input.plan}-sources-input.json`);
  if (typeof input.plan !== "string" || !/^[A-Za-z0-9_][A-Za-z0-9._-]*$/.test(input.plan)) throw new UsageError("plan must be a plain name");
  fs.writeFileSync(sourcesFile, JSON.stringify(sources));
  const table = initialTable(sourcesFile);
  const prior = input.continues === undefined ? null : readContinued(input, run);
  if (prior !== null) carriedOf(prior, table);
  const written = isObject(table.source.from) && input.userEdited !== true;
  const settled = settledGates(table, gates, approvalWaits(table, run, prior), prior, written);
  const groups = input.groups ?? turns.map((turn) => [turn.key]);
  checkPlan(table, turns, settled.gates, groups, settled.textChecked);
  const delegated = new Set(turns.filter((turn) => turn.mode !== null).map((turn) => turn.key));
  for (const row of table.items) if (row.turns.some((key) => delegated.has(key))) checkBody(withoutMetadata(row.text), `item ${row.item}`);
  for (const turn of turns) if (delegated.has(turn.key)) checkBody(turn.part, `turn ${turn.key} part`);
  if (delegated.size > 0) checkBody(table.common, "common");
  let ws = null;
  if (input.ws !== undefined) {
    ws = slashed(path.resolve(input.ws));
  }
  const projects = {};
  for (const name of new Set(turns.map((turn) => turn.project).filter((project) => project !== null))) {
    if (input.ws === undefined) throw new UsageError(`turn names project ${name}, so the init input needs ws`);
    const resolved = resolveProject(path.resolve(input.ws), name);
    if (resolved.failure !== undefined) throw new Refusal(resolved.failure);
    projects[name] = { dir: resolved.dir, index: resolved.index, rules: resolved.rules };
  }
  if (prior !== null) checkNotContinued(prior);
  const followed = input.follows === undefined ? null : readFollowed(input, run);
  const { notes, scope, settings } = launchOf(own, prior, followed, table, run);
  const plan = fixedPlan(table, turns, settled.gates, groups, projects, settings, ws, host, selections, route, agents);
  if (prior !== null) {
    plan.continues = checkContinuation(prior, plan, run);
    plan.continues.ambiguous.push(...notes);
  } else {
    if (gates.some((gate) => gate.carries !== undefined)) throw new UsageError("a gate carries another gate only in a plan that continues a run");
  }
  const hash = planHash(plan);
  const scan = scanRuns(run, todolistKey(table.source), prior === null ? [] : plan.continues.chain);
  if (prior === null && scan.uncontinued.length > 0) {
    throw new Refusal(`this todolist has a run that re-planned and not continued: ${scan.uncontinued.join(", ")}; continue that run instead`);
  }
  const shownTable = planTable(input.plan, hash, plan, run, scan);
  const unwritable = publishProblem(sourcesFile, table);
  if (unwritable !== null) throw new Refusal(unwritable);
  if (prior !== null) {
    const continued = claim(prior.ledgerFile, { kind: "continue", keys: [prior.planId], data: { at: Date.now(), run: slashed(run), plan: input.plan } });
    if (!continued.won) throw new Refusal(`${slashed(prior.run)} is already continued by another plan`);
  }
  publish(sourcesFile, table);
  fs.writeFileSync(path.join(run, `${input.plan}-table.md`), shownTable);
  appendRecord(ledgerFile, { record: "plan", id: input.plan, hash, plan, approvalRef: input.approvalRef, shown: { same: scan.started, unmatched: scan.unmatched }, startTokens: scope.tokens });
  process.stdout.write(`OK init plan=${input.plan} hash=${hash} items=${table.items.length} turns=${turns.length} gates=${gates.length}\n${shownTable}`);
  return 0;
}

const APPROVE_VALUED = ["run", "plan", "hash", "kind"];
const APPROVAL_FILE = "approval.md";

// The user's words a user-plan approval rests on, as the parent wrote them to
// <run dir>/approval.md: UTF-8 without a BOM, line breaks as LF, trimmed.
function approvalWords(run) {
  const file = path.join(run, APPROVAL_FILE);
  let text;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(fs.readFileSync(file));
  } catch {
    throw new UsageError(`${slashed(file)} cannot be read: write the user's instruction to it, word for word, before approve`);
  }
  const words = text.replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n").trim();
  if (words === "") throw new UsageError(`${slashed(file)} is empty: write the user's instruction to it, word for word, before approve`);
  return words;
}

function takeScopeArgs(args) {
  const rest = [];
  const tokens = [];
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (arg.startsWith("--") && APPROVE_VALUED.includes(arg.slice(2))) {
      rest.push(arg);
      if (index + 1 < args.length) rest.push(args[index + 1]);
      index += 1;
    } else if (arg === "--release-gates" || arg.startsWith("--release-gates=") || arg.startsWith("--until=")) tokens.push(arg);
    else if (arg === "--until") {
      if (index + 1 >= args.length) throw new UsageError("--until needs a step number");
      index += 1;
      tokens.push(`--until=${args[index]}`);
    } else rest.push(arg);
  }
  return { rest, tokens };
}

function acknowledgedBy(chain) {
  const same = new Set();
  for (const dir of chain) {
    try {
      const entries = readRecords(path.join(dir, LEDGER));
      const row = entries.map((entry) => entry.record).find((record) => record.record === "plan");
      const begun = row === undefined ? undefined : replay(entries).holders.get(`start\u0000${row.id}`);
      if (begun !== undefined && begun.data !== undefined && begun.data.approval === "user-plan" && isObject(row.shown) && Array.isArray(row.shown.same)) {
        for (const other of row.shown.same) same.add(other);
      }
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
    }
  }
  return same;
}

function checkRange(plan, until) {
  const refuse = (message) => { throw new Refusal(message); };
  const stepOf = new Map();
  for (const row of plan.items) for (const key of row.turns) stepOf.set(key, row.item);
  if (!plan.items.some((row) => row.item === until)) refuse(`the plan has no step ${until}`);
  if (![...stepOf.values()].some((step) => step > until)) refuse(`no step after step ${until} runs a turn: omit --until`);
  for (const turn of plan.turns) {
    if (stepOf.get(turn.key) > until) continue;
    for (const input of turn.inputs) {
      if (stepOf.get(input) > until) refuse(`turn ${turn.key} (step ${stepOf.get(turn.key)}) takes input ${input} from step ${stepOf.get(input)}, which --until ${until} leaves out`);
    }
  }
  for (const gate of plan.gates) {
    if (gate.target === null || stepOf.get(gate.target) <= until) continue;
    const held = gate.holds.find((key) => stepOf.get(key) <= until);
    if (held !== undefined) refuse(`the gate on turn ${gate.target} holds turn ${held} of step ${stepOf.get(held)}, but its target is in step ${stepOf.get(gate.target)}, which --until ${until} leaves out`);
  }
}

function releasedBy(plan, token, release) {
  if (release === null) return [];
  if (release === "all") return plan.gates.map(gateId);
  const targets = new Set(plan.gates.map((gate) => gate.target).filter((target) => target !== null));
  const unknown = release.find((key) => !targets.has(key));
  if (unknown !== undefined) throw new Refusal(`${token} names turn ${unknown}, which is the target of no gate`);
  return plan.gates.filter((gate) => release.includes(gate.target)).map(gateId);
}

function planProblem(plan) {
  if (!isObject(plan)) return "it is no object";
  if (plan.start !== "presented" && plan.start !== "automatic") return "it records no start mode";
  if (!Number.isSafeInteger(plan.auto) || plan.auto < 0) return "it records no re-plan limit";
  if (plan.decider !== "human" && plan.decider !== "llm") return "it records no decider";
  if (!Array.isArray(plan.flags) || plan.flags.some((token) => typeof token !== "string")) return "its flags are no list of tokens";
  if (!isObject(plan.source)) return "it records no source";
  if (!isObject(plan.host) || !Object.keys(HARNESS_NAMES).includes(plan.host.harness)) return "it records no host";
  for (const name of ["items", "turns", "gates", "groups"]) {
    if (!Array.isArray(plan[name])) return `it records no ${name}`;
  }
  const next = plan.continues ?? null;
  if (next === null) return null;
  const lists = ["chain", "gates", "ambiguous", "grounds", "outside", "carried"];
  if (!isObject(next) || typeof next.run !== "string" || typeof next.stopped !== "boolean" || typeof next.granted !== "boolean" || !Number.isSafeInteger(next.used) || (next.until !== null && !Number.isSafeInteger(next.until)) || lists.some((name) => !Array.isArray(next[name]))) {
    return "its continuation record is incomplete";
  }
  return null;
}

function opApprove(args) {
  if (args.some((arg) => arg === "--evidence" || arg.startsWith("--evidence="))) {
    throw new UsageError(`approve takes no --evidence: for --kind user-plan write the user's instruction to <run dir>/${APPROVAL_FILE}; the other kinds take the evidence from the run's own records`);
  }
  const { rest, tokens } = takeScopeArgs(args);
  const { flags, positional } = parseArguments(rest, APPROVE_VALUED);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = runDirOf(flags);
  const planId = requireFlag(flags, "plan");
  const hash = requireFlag(flags, "hash");
  const kind = requireFlag(flags, "kind");
  if (!KINDS.includes(kind)) throw new UsageError(`--kind must be ${KINDS.slice(0, -1).join(", ")} or ${KINDS[KINDS.length - 1]}`);
  let scope;
  try {
    scope = startScope(tokens);
  } catch (error) {
    if (error instanceof FlagProblem || error instanceof TokenProblem) throw new UsageError(error.message);
    throw error;
  }
  const ledgerFile = path.join(run, LEDGER);
  const entries = readRecords(ledgerFile);
  const found = entries.map((entry) => entry.record).find((row) => row.record === "plan" && row.id === planId);
  if (found === undefined) throw new Refusal(`the ledger holds no plan ${planId}: run init first`);
  if (planHash(found.plan) !== found.hash) throw new Refusal(`the stored plan ${planId} no longer matches its own hash: it was altered after init`);
  const unreadable = planProblem(found.plan);
  if (unreadable !== null) throw new Refusal(`plan ${planId} cannot be approved, because ${unreadable}: run init again and present the new plan`);
  let launchedScope;
  try {
    launchedScope = startScope(Array.isArray(found.startTokens) ? found.startTokens : []);
  } catch (error) {
    if (error instanceof FlagProblem || error instanceof TokenProblem) throw new Refusal(`plan ${planId} records launch tokens that do not read (${error.message}): run init again and present the new plan`);
    throw error;
  }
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
  const plan = found.plan;
  const continues = plan.continues ?? null;
  const replayed = replay(entries);
  const begun = replayed.holders.get(`start\u0000${planId}`);
  if (begun !== undefined) {
    const theirs = begun.data === undefined ? null : begun.data.session ?? null;
    const mine = currentSession().session;
    if (theirs !== null && mine !== null && theirs !== mine) {
      throw new Refusal(`needs-human: plan ${planId} was started by another session (${theirs}): name its run directory in a new start to take it over`);
    }
    throw new Refusal(`needs-human: plan ${planId} was already started`);
  }
  const here = currentSession();
  if (here.session !== null) {
    const boundTo = effectiveHarness({ plan, replayed });
    if (here.harness !== boundTo) {
      throw new Refusal(`needs-human: plan ${planId} is bound to ${HARNESS_NAMES[boundTo]} and this session runs on ${HARNESS_NAMES[here.harness]}: name the run directory in a new start, which runs resume and moves the run`);
    }
  }
  const automatic = kind !== "user-plan";
  const refuse = (message) => { throw new Refusal(message); };
  const present = `present plan ${planId} and wait for the user's approval`;
  if (kind === "auto-invocation" && continues === null && plan.start !== "automatic") {
    refuse(`plan ${planId} was not launched with --auto: present its table and wait for the user's approval`);
  }
  if (kind === "continue-request" && (continues === null || !continues.stopped)) {
    refuse(`--kind continue-request starts only a plan that continues a stopped run: ${present}`);
  }
  if (automatic) {
    const effective = effectivePlan(plan, replayed.binding ?? null);
    const inexact = inexactSelections(effective);
    if (inexact.length > 0) {
      refuse(`needs-human: ${inexact.map((name) => `selection ${name} matched its request as ${effective.selections[name].match}`).join("; ")}: only an exact match may start unapproved: ${present}`);
    }
    const agentStops = agentWarnings(effective).filter((warning) => warning.autoStops);
    if (agentStops.length > 0) refuse(`needs-human: ${agentStops.map((warning) => warning.text).join("; ")}: ${present}`);
    const dropped = droppedMarks(plan);
    if (dropped.length > 0) refuse(`needs-human: no step carries these marks of the document: ${dropped.join("; ")}: ${present}`);
    if (continues !== null) {
      if (kind === "auto-invocation" && continues.stopped) {
        refuse(`plan ${planId} continues the stopped run ${continues.run}, which --kind auto-invocation never starts: use --kind continue-request on the user's request, or ${present}`);
      }
      if (continues.until !== null) refuse(`the run ${continues.run} has an unreleased scope (--until=${continues.until}): ${present}`);
      if (kind === "auto-invocation" && !continues.granted) refuse(`the re-plan of ${continues.run} was not granted an automatic start: present this plan and wait for the user's approval`);
      if (continues.ambiguous.length > 0) refuse(`plan ${planId} cannot be matched to ${continues.run}: ${continues.ambiguous.join("; ")}: present it and wait for the user's approval`);
    }
  }
  let evidence;
  if (kind === "user-plan") evidence = approvalWords(run);
  else if (kind === "continue-request") {
    const added = requestAdded(run, { run: continues.run });
    if (added.added === null) throw new UsageError(`${added.file} cannot be read: write the request with the user's continuation request appended to the earlier one`);
    if (!added.extended) throw new UsageError(`${REQUEST_FILE} does not extend the request of ${continues.run}, so what the user's continuation request appended cannot be told: copy that request.md and append the user's words to it`);
    if (added.added === "") throw new UsageError(`${REQUEST_FILE} appends nothing to the request of ${continues.run}: append the user's continuation request to it, word for word`);
    evidence = added.added;
  } else evidence = continues === null ? startLine(plan) : continuesLine(plan);
  let settingsSaid = [];
  if (kind === "user-plan") {
    let read;
    try {
      read = planTokensSaid(evidence);
    } catch (error) {
      throw flagFailure(error);
    }
    if (read.outside.length > 0) throw new Refusal(`needs-human: ${outsideMessage(APPROVAL_FILE, read.outside[0])}, so it is not known whether the user sets it or mentions it; plan ${planId} was not started. Ask the user: a setting is written before the path and the text, a mention in backticks`);
    settingsSaid = read.tokens;
  }
  let settings;
  try {
    settings = launchFlags(settingsSaid, plan.flags, taskFileOf(plan.source) !== null);
  } catch (error) {
    throw flagFailure(error);
  }
  const scan = scanRuns(run, todolistKey(plan.source), continues === null ? [] : continues.chain);
  if (automatic) {
    const acknowledged = continues === null ? new Set() : acknowledgedBy(continues.chain);
    const strangers = scan.started.filter((other) => !acknowledged.has(other));
    if (strangers.length > 0) refuse(`needs-human: this todolist already has a started run: ${strangers.join(", ")}`);
    const newer = scan.unstarted.filter((entry) => entry.at > plan.at);
    if (newer.length > 0) refuse(`needs-human: a newer plan of this todolist waits unstarted in ${newer.map((entry) => entry.run).join(", ")}: plan ${planId} is superseded and starts only on a person's approval`);
  }
  const shown = new Set(isObject(found.shown) && Array.isArray(found.shown.same) ? found.shown.same : []);
  const late = scan.started.find((other) => !shown.has(other));
  if (late !== undefined) throw new Refusal(`needs-human: ${late} started this todolist after plan ${planId} was presented`);
  const launched = launchedScope.tokens;
  const callerRelease = tokens.find((token) => token.startsWith("--release-gates"));
  const launchedRelease = launched.find((token) => token.startsWith("--release-gates"));
  let until = scope.until;
  if (launchedScope.until !== null) {
    if (until !== null && until !== launchedScope.until) throw new UsageError(`--until ${until} contradicts --until=${launchedScope.until} in the launch's tokens`);
    until = launchedScope.until;
  }
  const said = untilSaid(evidence);
  if (said.length > 0 && until === null) {
    throw new UsageError(`the evidence names --until=${said[0]}, but neither the launch's tokens nor the command give --until: pass --until ${said[0]}`);
  }
  for (const value of said) {
    if (value !== until) throw new UsageError(`--until ${until} contradicts --until=${value} in the evidence`);
  }
  if (until !== null) checkRange(plan, until);
  if (callerRelease !== undefined && launchedRelease !== undefined && callerRelease !== launchedRelease) {
    throw new UsageError(`${callerRelease} contradicts ${launchedRelease} in the launch's tokens`);
  }
  if (callerRelease !== undefined && launchedRelease === undefined && !hasToken(evidence, callerRelease)) {
    throw new UsageError(`${callerRelease} is in neither the launch's tokens nor the evidence${kind === "user-plan" ? ` (${APPROVAL_FILE})` : ""}: the user gives it as that token, and a wish in other words is not read`);
  }
  const releaseToken = callerRelease ?? launchedRelease;
  const released = [...new Set(releasedBy(plan, releaseToken, scope.release ?? launchedScope.release))];
  const session = currentSession().session;
  const data = { approval: kind, evidence, hash, session, at: Date.now(), until, released, flags: settingsSaid };
  const result = claim(ledgerFile, { kind: "start", keys: [planId], data });
  if (!result.won) throw new Refusal(`needs-human: another start of plan ${planId} was recorded first`);
  process.stdout.write(`OK approve plan=${planId} hash=${hash} kind=${kind} until=${until === null ? "none" : until} released=${released.length === 0 ? "none" : released.join(",")} session=${session ?? "unobserved"}\n${settingsSaid.length === 0 ? "" : `${settingsLine(settings, APPROVAL_FILE, continues === null ? null : continues.used)}\n`}`);
  return 0;
}

module.exports = { opInit, opApprove, checkPlan, fixedPlan, originsOfItem, rootOf, taskFileOf, todolistKey, droppedMarks, scanRuns, continuedOf, startLine, continuesLine };
