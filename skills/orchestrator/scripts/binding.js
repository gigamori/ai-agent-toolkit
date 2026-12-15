"use strict";

const { Refusal, UsageError } = require("./gate_util");

const THINKING_STATES = ["fixed", "host-inherited", "undisclosed"];
const CC_MODELS = ["sonnet", "opus", "haiku", "fable"];
const WRITE_TOOLS = ["write", "edit", "multiedit", "notebookedit", "bash", "powershell"];
const GENERAL = "general-purpose";

const isObject = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
const nonempty = (value) => typeof value === "string" && value.trim() !== "";

function onlyFields(object, allowed, label) {
  for (const name of Object.keys(object)) {
    if (!allowed.includes(name)) throw new UsageError(`${label} has an unknown field "${name}"`);
  }
}

function normalizeHost(host) {
  return { host: { harness: host.harness, agent: host.agent }, defaultDeadline: host.deadline ?? null };
}

function normalizeThinking(thinking, label) {
  if (!isObject(thinking)) throw new UsageError(`${label} needs thinking: {state, value?}`);
  onlyFields(thinking, ["state", "value"], `${label} thinking`);
  if (!THINKING_STATES.includes(thinking.state)) throw new UsageError(`${label} thinking.state must be ${THINKING_STATES.join(", ")}`);
  if (thinking.state === "fixed") return { state: "fixed", value: thinking.value };
  return { state: thinking.state };
}

function normalizeSelection(name, selection, harness) {
  const label = `selection ${name}`;
  if (!isObject(selection)) throw new UsageError(`${label} must be an object`);
  const thinking = normalizeThinking(selection.thinking, label);
  if (harness === "cc") {
    if (!CC_MODELS.includes(selection.model)) throw new UsageError(`${label} model must be ${CC_MODELS.join(", ")} on Claude Code`);
    if (thinking.state !== "undisclosed") throw new Refusal(`${label} asks for thinking ${thinking.state}: a Claude Code call publishes no per-call thinking, so the plan cannot be approved`);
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
    found[name] = normalizeSelection(name, selections[name], harness);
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

module.exports = {
  agentLine, agentWarnings, bindTurns, callFields, checkAgents, inexactSelections, insertedFields, normalizeAgents, normalizeHost, normalizeRoute, normalizeSelections,
  selectionCell, thinkingText,
};
