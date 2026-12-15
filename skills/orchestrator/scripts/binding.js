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

module.exports = {
  bindTurns, callFields, inexactSelections, insertedFields, normalizeHost, normalizeSelections, renderResolutions, resolutionLines, selectionCell, thinkingText,
};
