"use strict";

const { Refusal, UsageError } = require("./gate_util");

const THINKING_STATES = ["fixed", "host-inherited", "undisclosed"];
const CC_MODELS = ["sonnet", "opus", "haiku", "fable"];
const WRITE_TOOLS = ["write", "edit", "multiedit", "notebookedit", "bash", "powershell"];
const GENERAL = "general-purpose";
const EFFORTS = ["basic", "pro", "ultra"];
const SOURCES = ["runtime", "environment", "skill"];
const SETTING_STATES = ["configured", "absent", "unset", "invalid", "unobservable", "ambiguous", "unresolved"];
const UNRESOLVED = "unresolved";

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const nonempty = (value) => typeof value === "string" && value.trim() !== "";

function onlyFields(object, allowed, label) {
  for (const name of Object.keys(object)) {
    if (!allowed.includes(name)) throw new UsageError(`${label} has an unknown field "${name}"`);
  }
}

function normalizeEnvironment(harness, environment) {
  if (harness !== "pi") {
    if (environment !== undefined && environment !== null) throw new UsageError("Claude Code publishes no environment setting: host.environment is for Pi only");
    return null;
  }
  if (!isObject(environment)) throw new UsageError("host.environment is needed on Pi: the settings of the observe answer, as returned");
  if (!EFFORTS.every((effort) => isObject(environment[effort]))) throw new UsageError("host.environment needs basic, pro and ultra, each an object with a state");
  const found = {};
  for (const effort of EFFORTS) {
    const entry = environment[effort];
    if (!SETTING_STATES.includes(entry.state)) throw new UsageError(`host.environment ${effort} state must be configured, absent, unset, invalid, unobservable, ambiguous or unresolved`);
    if (entry.state === "configured" && !isObject(entry.candidates) && !Array.isArray(entry.candidates)) throw new UsageError(`host.environment ${effort} is configured but gives no candidates`);
    found[effort] = entry;
  }
  return found;
}

function normalizeHost(host) {
  if (host.harness !== "pi" && host.harness !== "cc") throw new UsageError("host.harness must be pi or cc");
  return { host: { harness: host.harness, agent: host.agent, environment: normalizeEnvironment(host.harness, host.environment) }, defaultDeadline: host.deadline ?? null };
}

function normalizeThinking(thinking, label) {
  if (!isObject(thinking)) throw new UsageError(`${label} needs thinking: {state, value?}`);
  onlyFields(thinking, ["state", "value"], `${label} thinking`);
  if (!THINKING_STATES.includes(thinking.state)) throw new UsageError(`${label} thinking.state must be ${THINKING_STATES.join(", ")}`);
  if (thinking.state === "fixed") return { state: "fixed", value: thinking.value };
  return { state: thinking.state };
}

// A rebind selection the new host cannot resolve: it carries the request and
// the host's answer, and no model.
function unresolvedSelection(label, selection) {
  if (selection.model !== undefined && selection.model !== null) throw new UsageError(`${label} is ${UNRESOLVED}, so its model is null: grounds carries the host's answer`);
  if (!nonempty(selection.grounds)) throw new UsageError(`${label} is ${UNRESOLVED} and needs grounds: the host's answer, as given`);
  const thinking = selection.thinking === undefined || selection.thinking === null ? null : normalizeThinking(selection.thinking, label);
  return {
    source: selection.source, effort: selection.effort ?? null, request: selection.request, match: UNRESOLVED, granularity: selection.granularity ?? null,
    model: null, thinking, resolutionRef: null, grounds: selection.grounds,
  };
}

function normalizeSelection(name, selection, harness, options) {
  const label = `selection ${name}`;
  if (!isObject(selection)) throw new UsageError(`${label} must be an object`);
  if (!SOURCES.includes(selection.source)) throw new UsageError(`${label} source must be runtime, environment or skill`);
  if (selection.source === "runtime") {
    if (selection.effort !== undefined && selection.effort !== null && !EFFORTS.includes(selection.effort)) throw new UsageError(`${label} effort must be basic, pro or ultra`);
  } else if (!EFFORTS.includes(selection.effort)) {
    throw new UsageError(`${label} needs effort basic, pro or ultra: the effort whose ${selection.source} setting it binds`);
  }
  if (options.unresolved === true && selection.match === UNRESOLVED) return unresolvedSelection(label, selection);
  const thinking = normalizeThinking(selection.thinking, label);
  if (harness === "cc") {
    const how = options.unresolved === true ? `; a request this host cannot resolve is written with match ${UNRESOLVED}, model null and the host's answer as grounds` : "";
    if (!CC_MODELS.includes(selection.model)) throw new UsageError(`${label} model must be ${CC_MODELS.join(", ")} on Claude Code${how}`);
    if (thinking.state !== "undisclosed") throw new Refusal(`${label} asks for thinking ${thinking.state}: a Claude Code call publishes no per-call thinking, so the plan cannot be approved`);
  }
  return {
    source: selection.source, effort: selection.effort ?? null, request: selection.request, match: selection.match, granularity: selection.granularity,
    model: selection.model, thinking, resolutionRef: harness === "pi" ? selection.resolutionRef : null, grounds: selection.grounds,
  };
}

function normalizeSelections(selections, harness, options = {}) {
  if (selections === undefined) return {};
  if (!isObject(selections)) throw new UsageError("selections must be an object of named selections");
  const found = {};
  for (const name of Object.keys(selections).sort()) {
    found[name] = normalizeSelection(name, selections[name], harness, options);
  }
  return found;
}

function bindTurns(defaultDeadline, turns) {
  return turns.map((turn) => {
    if (turn.mode === null) return turn;
    const deadline = turn.deadline ?? defaultDeadline;
    if (deadline === null) throw new UsageError(`turn ${turn.key} needs a deadline, or host.deadline for every turn`);
    return { ...turn, deadline };
  });
}

function checkEnvironment(host, selections, turns) {
  for (const turn of turns) {
    if (turn.mode === null) continue;
    const name = turn.selection;
    const selection = selections[name];
    if (selection === undefined) throw new UsageError(`turn ${turn.key} names selection ${name}, which the init input does not define`);
    if (selection.source === "runtime") continue;
    const { effort } = selection;
    if (turn.effort !== effort) throw new UsageError(`turn ${turn.key} runs selection ${name}, bound to effort ${effort}, but its effort is ${turn.effort ?? "not set"}`);
    const here = host.environment === null ? "absent" : host.environment[effort].state;
    if (selection.source === "environment") {
      if (here !== "configured") throw new Refusal(`selection ${name} binds the environment setting for ${effort}, whose state is ${here}: only a configured setting is the environment source; bind the skill profile where it is absent or unset`);
    } else if (here === "configured") {
      throw new Refusal(`selection ${name} is the skill's profile for ${effort}, but the environment configures ${effort}: the environment wins; resolve {effort} and bind it as source environment`);
    } else if (here !== "absent" && here !== "unset") {
      throw new Refusal(`blocked: the environment setting for ${effort} is ${here}: it is never replaced by a lower source; the user fixes the setting`);
    }
  }
}

function candidateText(entry) {
  const list = Array.isArray(entry.candidates) ? entry.candidates : entry.candidates.candidates;
  if (!Array.isArray(list) || list.length === 0) return "candidates not readable";
  return list.map((candidate) => `${nonempty(candidate.provider) ? `${candidate.provider}/` : ""}${candidate.model} thinking ${candidate.thinking}`).join(", ");
}

function environmentLine(plan) {
  if (plan.host.environment === null) return null;
  const parts = EFFORTS.map((effort) => {
    const entry = plan.host.environment[effort];
    return entry.state === "configured" ? `${effort} configured (${candidateText(entry)})` : `${effort} ${entry.state}`;
  });
  return `Environment: ${parts.join("; ")}`;
}

function normalizeRoute(route) {
  if (route.state === "unavailable") throw new Refusal(`blocked: the native subagent route is unavailable: ${route.grounds}`);
  return { state: "available", constraints: route.constraints ?? null, grounds: route.grounds };
}

function textList(value) {
  if (value === undefined || value === null) return null;
  return value;
}

const agentLabel = (name, scope) => `agent ${name}${scope === null ? "" : ` (scope ${scope})`}`;
const agentKey = (name, scope) => `${name}\u0000${scope ?? ""}`;

function normalizeAgent(record, index) {
  const label = `agents[${index}]`;
  if (!isObject(record)) throw new UsageError(`${label} must be an object`);
  const named = `${label} (${record.name})`;
  const scope = record.scope ?? null;
  const found = {
    name: record.name, scope, effective_scope: record.effective_scope ?? null, project_trusted: record.project_trusted ?? null, source: record.source ?? null,
    file: record.file ?? null, tools: textList(record.tools), disallowedTools: textList(record.disallowedTools),
    model: textList(record.model), description: null, state: record.state, grounds: record.grounds,
  };
  if (found.effective_scope !== null && !nonempty(found.effective_scope)) throw new UsageError(`${named} effective_scope must be text or null`);
  if (found.project_trusted !== null && typeof found.project_trusted !== "boolean") throw new UsageError(`${named} project_trusted must be true, false or null`);
  if (found.file !== null && !nonempty(found.file)) throw new UsageError(`${named} file must be text or null`);
  return found;
}

function normalizeAgents(agents) {
  if (agents === undefined) return [];
  return agents.map((record, index) => normalizeAgent(record, index));
}

const toolName = (entry) => entry.replace(/\(.*$/, "").trim().toLowerCase();

function canWrite(record) {
  if (record.tools === null) return true;
  return record.tools.some((entry) => entry.trim() === "*" || WRITE_TOOLS.includes(toolName(entry)));
}

function withheldAgent(record) {
  if ((record.disallowedTools ?? []).includes("Agent")) return true;
  return record.tools !== null && !record.tools.some((entry) => ["Agent", "Task", "*"].includes(entry.trim()));
}

function usedAgents(host, turns) {
  const used = new Map([[agentKey(host.agent, null), { name: host.agent, scope: null, turns: [] }]]);
  for (const turn of turns) {
    if (turn.mode === null) continue;
    const name = turn.agent ?? host.agent;
    const scope = turn.agentScope;
    const key = agentKey(name, scope);
    if (!used.has(key)) used.set(key, { name, scope, turns: [] });
    used.get(key).turns.push(turn.key);
  }
  return used;
}

function checkAgents(host, agents, turns) {
  const used = usedAgents(host, turns);
  const held = new Map();
  for (const record of agents) {
    const key = agentKey(record.name, record.scope);
    held.set(key, record);
  }
  for (const [key, want] of used) {
    if (held.has(key)) continue;
    const label = agentLabel(want.name, want.scope);
    if (host.harness === "cc" && want.name === GENERAL) throw new Refusal(`${label} can start a subagent: the built-in shows no Agent withheld, so the plan cannot be approved; name an agent that withholds Agent`);
    if (host.harness === "pi" && want.name === GENERAL && want.scope === null) continue;
    throw new UsageError(`the init input has no record for ${label}, which the plan uses: read it from the host before the plan is made`);
  }
  for (const [key, want] of used) {
    const label = agentLabel(want.name, want.scope);
    const record = held.get(key);
    if (record === undefined) continue;
    if (record.state === "not-found") throw new Refusal(`${label} was not found: the plan cannot be approved; the user's answer (another agent, or the default) changes the plan and is written into a new run directory`);
    if (record.state === "found" && !canWrite(record)) throw new Refusal(`${label} cannot write the deliverable: its tools hold no write tool and no shell`);
    if (host.harness === "cc" && !withheldAgent(record)) throw new Refusal(`${label} can start a subagent: its record does not show Agent withheld, so the plan cannot be approved`);
  }
  return [...held.values()].sort((a, b) => (a.name === b.name ? (a.scope ?? "").localeCompare(b.scope ?? "") : a.name.localeCompare(b.name)));
}

function agentWarnings(plan) {
  const found = [];
  for (const record of plan.agents) {
    const label = agentLabel(record.name, record.scope);
    if (record.scope !== null && record.effective_scope !== null && record.effective_scope !== record.scope) {
      found.push({ text: `${label} resolved in scope ${record.effective_scope}, not the scope ${record.scope} that was asked for`, autoStops: false, scope: true });
    }
    if (record.state === "tools-unknown") found.push({ text: `${label} has unknown tools, so whether it can write its deliverable is not checked`, autoStops: false });
    if (record.model !== null) {
      for (const turn of plan.turns) {
        if (turn.mode === null || (turn.agent ?? plan.host.agent) !== record.name || turn.agentScope !== record.scope) continue;
        const resolved = plan.selections[turn.selection].model;
        if (!record.model.includes(resolved)) found.push({ text: `${label} declares model ${record.model.join(", ")}, but turn ${turn.key} runs ${resolved}; the call carries the approved binding`, autoStops: true });
      }
    }
  }
  return found;
}

function agentLine(record) {
  const tools = record.state === "tools-unknown" ? "tools unknown" : record.tools === null ? "all tools" : `tools ${record.tools.join(", ")}`;
  const where = record.source === null ? "listed" : record.source;
  return `Agent ${record.name}${record.scope === null ? "" : ` (scope ${record.scope})`}: ${record.state}, ${where}, ${tools}${record.disallowedTools === null ? "" : `, without ${record.disallowedTools.join(", ")}`}`;
}

function callFields(plan, turn, description) {
  const selection = plan.selections[turn.selection];
  const agent = turn.agent ?? plan.host.agent;
  if (plan.host.harness === "pi") {
    return { harness: "pi", agent, agentScope: turn.agentScope ?? undefined, expectedResolution: selection.resolutionRef, timeout: turn.deadline };
  }
  return { harness: "cc", agent, description, model: selection.model };
}

function insertedFields(plan, origin, diagnosis, description) {
  const selection = plan.selections[origin.selection];
  const agent = diagnosis ? plan.host.agent : origin.agent ?? plan.host.agent;
  const scope = diagnosis ? undefined : origin.agentScope ?? undefined;
  if (plan.host.harness === "pi") return { harness: "pi", agent, agentScope: scope, expectedResolution: selection.resolutionRef, timeout: origin.deadline };
  return { harness: "cc", agent, description, model: selection.model };
}

function thinkingText(thinking) {
  return thinking.state === "fixed" ? thinking.value : thinking.state;
}

function selectionCell(selection) {
  return `${selection.model} (${selection.match}; thinking ${thinkingText(selection.thinking)})`;
}

function inexactSelections(plan) {
  return Object.keys(plan.selections).filter((name) => plan.selections[name].match !== "exact");
}

// `options.unresolved` (rebind only) accepts a selection the host cannot
// resolve, for the caller to refuse by name.
function normalizeBinding(input, turns, options = {}) {
  if (!isObject(input) || !isObject(input.host)) throw new UsageError("the binding input needs a host object");
  if (!isObject(input.route)) throw new UsageError("the binding input needs the route, as the observe answer returned it");
  const { host, defaultDeadline } = normalizeHost(input.host);
  const selections = normalizeSelections(input.selections, host.harness, options);
  const route = normalizeRoute(input.route);
  const records = normalizeAgents(input.agents);
  checkEnvironment(host, selections, turns);
  const agents = checkAgents(host, records, turns);
  return { host, defaultDeadline, selections, route, agents };
}

function requestOf(selection) {
  return selection.source === "runtime" ? { model: true, text: String(selection.request ?? "") } : { model: false, text: String(selection.effort) };
}

const requestText = (request) => (request.model ? `the model request "${request.text}"` : `effort ${request.text}`);
const requestLabel = (selection) => requestText(requestOf(selection));

// null when `next` asks for what `previous` asked for: the same model sentence
// for a model named outright, the same effort for a selection bound to an
// environment setting or to the skill's profile. The model that resolves may
// differ; the request may not.
function requestMismatch(previous, next) {
  const was = requestOf(previous);
  const now = requestOf(next);
  if (was.model === now.model && was.text === now.text) return null;
  return `it asked for ${requestText(was)}, and the new host's answer is for ${requestText(now)}`;
}

module.exports = {
  agentLine, agentWarnings, bindTurns, callFields, checkAgents, checkEnvironment, environmentLine, inexactSelections, insertedFields, normalizeAgents, normalizeBinding, normalizeHost, normalizeRoute, normalizeSelections,
  requestLabel, requestMismatch, selectionCell, thinkingText, UNRESOLVED,
};
