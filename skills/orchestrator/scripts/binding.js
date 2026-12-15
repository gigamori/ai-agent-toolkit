"use strict";

const { Refusal, UsageError } = require("./gate_util");

const HARNESSES = ["pi", "cc"];
const HOST_FIELDS = ["harness", "agent", "deadline"];
const SELECTION_FIELDS = ["source", "request", "match", "granularity", "model", "thinking", "resolutionRef", "grounds"];
const SOURCES = ["runtime", "environment", "skill"];
const MATCHES = ["exact", "alias", "prefix", "series", "nl-interpret"];
const GRANULARITIES = ["provider-model", "harness-ref"];
const THINKING_STATES = ["fixed", "host-inherited", "undisclosed"];
const LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"];
const CC_MODELS = ["sonnet", "opus", "haiku", "fable"];
const MAX_DEADLINE = 2147483;
const NAME = /^[A-Za-z0-9_][A-Za-z0-9._-]*$/;
const ROUTE_FIELDS = ["state", "constraints", "grounds"];
const ROUTE_STATES = ["available", "unavailable"];
const AGENT_FIELDS = ["name", "scope", "state", "effective_scope", "project_trusted", "source", "file", "tools", "disallowedTools", "model", "grounds"];
const AGENT_STATES = ["found", "not-found", "tools-unknown"];
const AGENT_SOURCES = ["user", "project", "built-in", "plugin"];
const SCOPES = ["user", "project", "both"];
const WRITE_TOOLS = ["write", "edit", "multiedit", "notebookedit", "bash", "powershell"];
const GENERAL = "general-purpose";

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const nonempty = (value) => typeof value === "string" && value.trim() !== "";
const isDeadline = (value) => Number.isInteger(value) && value >= 1 && value <= MAX_DEADLINE;

function onlyFields(object, allowed, label) {
  for (const name of Object.keys(object)) {
    if (!allowed.includes(name)) throw new UsageError(`${label} has an unknown field "${name}"`);
  }
}

function normalizeHost(host) {
  if (!isObject(host)) throw new UsageError("the init input needs a host object: {harness, agent, deadline?}");
  onlyFields(host, HOST_FIELDS, "host");
  if (!HARNESSES.includes(host.harness)) throw new UsageError(`host.harness must be ${HARNESSES.join(" or ")}`);
  if (!nonempty(host.agent)) throw new UsageError("host.agent must name the run's default agent");
  if (host.deadline !== undefined && !isDeadline(host.deadline)) throw new UsageError(`host.deadline must be a whole number of seconds from 1 to ${MAX_DEADLINE}`);
  return { host: { harness: host.harness, agent: host.agent }, defaultDeadline: host.deadline ?? null };
}

function normalizeThinking(thinking, label) {
  if (!isObject(thinking)) throw new UsageError(`${label} needs thinking: {state, value?}`);
  onlyFields(thinking, ["state", "value"], `${label} thinking`);
  if (!THINKING_STATES.includes(thinking.state)) throw new UsageError(`${label} thinking.state must be ${THINKING_STATES.join(", ")}`);
  if (thinking.state === "fixed") {
    if (!LEVELS.includes(thinking.value)) throw new UsageError(`${label} thinking.value must be one of ${LEVELS.join(", ")} when the state is fixed`);
    return { state: "fixed", value: thinking.value };
  }
  if (thinking.value !== undefined) throw new UsageError(`${label} thinking.value is for a fixed state only`);
  return { state: thinking.state };
}

function normalizeSelection(name, selection, harness) {
  const label = `selection ${name}`;
  if (!isObject(selection)) throw new UsageError(`${label} must be an object`);
  onlyFields(selection, SELECTION_FIELDS, label);
  if (!SOURCES.includes(selection.source)) throw new UsageError(`${label} source must be ${SOURCES.join(", ")}`);
  if (!MATCHES.includes(selection.match)) throw new UsageError(`${label} match must be ${MATCHES.join(", ")}`);
  if (!GRANULARITIES.includes(selection.granularity)) throw new UsageError(`${label} granularity must be ${GRANULARITIES.join(", ")}`);
  for (const field of ["request", "model", "grounds"]) {
    if (!nonempty(selection[field])) throw new UsageError(`${label} needs a non-empty ${field}`);
  }
  const thinking = normalizeThinking(selection.thinking, label);
  if (harness === "cc") {
    if (!CC_MODELS.includes(selection.model)) throw new UsageError(`${label} model must be ${CC_MODELS.join(", ")} on Claude Code`);
    if (selection.resolutionRef !== undefined) throw new UsageError(`${label} has a resolutionRef, which Claude Code does not have`);
    if (thinking.state !== "undisclosed") throw new Refusal(`${label} asks for thinking ${thinking.state}: a Claude Code call publishes no per-call thinking, so the plan cannot be approved`);
  } else if (!nonempty(selection.resolutionRef)) {
    throw new UsageError(`${label} needs the resolutionRef the host returned`);
  }
  return {
    source: selection.source, request: selection.request, match: selection.match, granularity: selection.granularity,
    model: selection.model, thinking, resolutionRef: harness === "pi" ? selection.resolutionRef : null, grounds: selection.grounds,
  };
}

function normalizeSelections(selections, harness) {
  if (selections === undefined) return {};
  if (!isObject(selections)) throw new UsageError("selections must be an object of named selections");
  const found = {};
  for (const name of Object.keys(selections).sort()) {
    if (!NAME.test(name)) throw new UsageError(`selection name ${JSON.stringify(name)} must be a plain name`);
    found[name] = normalizeSelection(name, selections[name], harness);
  }
  return found;
}

function bindTurns(host, defaultDeadline, selections, turns) {
  const used = new Set();
  const bound = turns.map((turn) => {
    if (turn.mode === null) {
      if (turn.selection !== null || turn.deadline !== null) throw new UsageError(`turn ${turn.key} is a parent step: it has no selection and no deadline`);
      return turn;
    }
    if (turn.selection === null) throw new UsageError(`turn ${turn.key} needs a selection`);
    if (!Object.hasOwn(selections, turn.selection)) throw new UsageError(`turn ${turn.key} names selection ${turn.selection}, which the init input does not define`);
    used.add(turn.selection);
    const deadline = turn.deadline ?? defaultDeadline;
    if (deadline === null) throw new UsageError(`turn ${turn.key} needs a deadline, or host.deadline for every turn`);
    if (host.harness === "cc" && turn.agentScope !== null) throw new Refusal(`turn ${turn.key} names agent scope ${turn.agentScope}: Claude Code has no agent scopes`);
    return { ...turn, deadline };
  });
  for (const name of Object.keys(selections)) {
    if (!used.has(name)) throw new UsageError(`selection ${name} is used by no turn`);
  }
  return bound;
}

function normalizeRoute(route) {
  if (!isObject(route)) throw new UsageError("the init input needs a route object: {state, constraints?, grounds}");
  onlyFields(route, ROUTE_FIELDS, "route");
  if (!ROUTE_STATES.includes(route.state)) throw new UsageError(`route.state must be ${ROUTE_STATES.join(" or ")}`);
  if (!nonempty(route.grounds)) throw new UsageError("route needs a non-empty grounds: what the host published");
  if (route.constraints !== undefined && route.constraints !== null && !nonempty(route.constraints)) throw new UsageError("route.constraints must be text or null");
  if (route.state === "unavailable") throw new Refusal(`blocked: the native subagent route is unavailable: ${route.grounds}`);
  return { state: "available", constraints: route.constraints ?? null, grounds: route.grounds };
}

function textList(value, label) {
  if (value === undefined || value === null) return null;
  if (!Array.isArray(value) || value.some((entry) => !nonempty(entry))) throw new UsageError(`${label} must be a list of names, or null`);
  return value;
}

const agentLabel = (name, scope) => `agent ${name}${scope === null ? "" : ` (scope ${scope})`}`;
const agentKey = (name, scope) => `${name}\u0000${scope ?? ""}`;

function normalizeAgent(record, index, harness) {
  const label = `agents[${index}]`;
  if (!isObject(record)) throw new UsageError(`${label} must be an object`);
  onlyFields(record, AGENT_FIELDS, label);
  if (!nonempty(record.name)) throw new UsageError(`${label} needs the agent's name`);
  const named = `${label} (${record.name})`;
  if (!AGENT_STATES.includes(record.state)) throw new UsageError(`${named} state must be ${AGENT_STATES.join(", ")}`);
  if (!nonempty(record.grounds)) throw new UsageError(`${named} needs a non-empty grounds: the evidence it was written from`);
  const scope = record.scope ?? null;
  if (scope !== null && !SCOPES.includes(scope)) throw new UsageError(`${named} scope must be ${SCOPES.join(", ")}, or null`);
  if (harness === "cc" && scope !== null) throw new UsageError(`${named} has a scope: Claude Code has no agent scopes`);
  const found = {
    name: record.name, scope, effective_scope: record.effective_scope ?? null, project_trusted: record.project_trusted ?? null, source: record.source ?? null,
    file: record.file ?? null, tools: textList(record.tools, `${named} tools`), disallowedTools: textList(record.disallowedTools, `${named} disallowedTools`),
    model: textList(record.model, `${named} model`), description: null, state: record.state, grounds: record.grounds,
  };
  if (found.effective_scope !== null && !nonempty(found.effective_scope)) throw new UsageError(`${named} effective_scope must be text or null`);
  if (found.project_trusted !== null && typeof found.project_trusted !== "boolean") throw new UsageError(`${named} project_trusted must be true, false or null`);
  if (found.source !== null && !AGENT_SOURCES.includes(found.source)) throw new UsageError(`${named} source must be ${AGENT_SOURCES.join(", ")}, or null`);
  if (found.file !== null && !nonempty(found.file)) throw new UsageError(`${named} file must be text or null`);
  const shown = ["effective_scope", "project_trusted", "source", "file", "tools", "disallowedTools", "model"];
  if (record.state === "not-found") {
    const given = shown.find((field) => found[field] !== null);
    if (given !== undefined) throw new UsageError(`${named} is not-found, so ${given} must be null`);
  } else if (record.state === "tools-unknown") {
    if (harness === "cc") throw new UsageError(`${named} is tools-unknown: Claude Code lists its agents' tools, so the state is found or not-found`);
    if (found.tools !== null || found.disallowedTools !== null) throw new UsageError(`${named} is tools-unknown, so tools and disallowedTools must be null`);
    if (found.source === null) throw new UsageError(`${named} needs the source the host published`);
  } else if (harness === "cc") {
    const given = ["effective_scope", "project_trusted", "source", "file", "model"].find((field) => found[field] !== null);
    if (given !== undefined) throw new UsageError(`${named} has ${given}: the Claude Code listing shows none, so it must be null`);
  } else if (found.source === null) {
    throw new UsageError(`${named} needs the source the host published`);
  }
  return found;
}

function normalizeAgents(agents, harness) {
  if (agents === undefined) return [];
  if (!Array.isArray(agents)) throw new UsageError("agents must be a list of the agent records the host published");
  return agents.map((record, index) => normalizeAgent(record, index, harness));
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
    if (held.has(key)) throw new UsageError(`${agentLabel(record.name, record.scope)} has two records`);
    held.set(key, record);
  }
  for (const [key, want] of used) {
    if (held.has(key)) continue;
    const label = agentLabel(want.name, want.scope);
    if (host.harness === "cc" && want.name === GENERAL) throw new Refusal(`${label} can start a subagent: the built-in shows no Agent withheld, so the plan cannot be approved; name an agent that withholds Agent`);
    if (host.harness === "pi" && want.name === GENERAL && want.scope === null) continue;
    throw new UsageError(`the init input has no record for ${label}, which the plan uses: read it from the host before the plan is made`);
  }
  for (const [key, record] of held) {
    if (!used.has(key)) throw new UsageError(`${agentLabel(record.name, record.scope)} has a record, but the plan uses no such agent`);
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
      found.push({ text: `${label} resolved in scope ${record.effective_scope}, not the scope ${record.scope} that was asked for`, autoStops: false });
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

function resolutionLines(planId, plan) {
  return Object.keys(plan.selections).sort().map((name) => {
    const selection = plan.selections[name];
    return {
      record: "resolution", key: `${planId}-${name}`, plan: planId, selection: name,
      turns: plan.turns.filter((turn) => turn.selection === name).map((turn) => turn.key),
      source: selection.source, request: selection.request, match: selection.match, granularity: selection.granularity,
      resolved_model: selection.model, thinking: selection.thinking, resolution_ref: selection.resolutionRef, grounds: selection.grounds,
    };
  });
}

const renderResolutions = (planId, plan) => resolutionLines(planId, plan).map((line) => `${JSON.stringify(line)}\n`).join("");

function policyLines(planId, plan) {
  const route = { record: "route-policy", key: `${planId}-route`, route: "native-subagent", state: plan.route.state, constraints: plan.route.constraints, grounds: plan.route.grounds };
  const agents = plan.agents.map((agent) => ({
    record: "agent", key: `${planId}-agent-${agent.name}${agent.scope === null ? "" : `-${agent.scope}`}`, name: agent.name, scope: agent.scope,
    effective_scope: agent.effective_scope, project_trusted: agent.project_trusted, source: agent.source, file: agent.file, tools: agent.tools,
    disallowedTools: agent.disallowedTools, model: agent.model, description: agent.description, state: agent.state, grounds: agent.grounds,
  }));
  return [route, ...agents];
}

const renderPolicy = (planId, plan) => policyLines(planId, plan).map((line) => `${JSON.stringify(line)}\n`).join("");

module.exports = {
  agentLine, agentWarnings, bindTurns, callFields, checkAgents, inexactSelections, insertedFields, normalizeAgents, normalizeHost, normalizeRoute, normalizeSelections,
  renderPolicy, renderResolutions, resolutionLines, selectionCell, thinkingText,
};
