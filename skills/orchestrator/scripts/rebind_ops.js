"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const { Refusal, UsageError, parseArguments, requireFlag } = require("./gate_util");
const { HARNESS_NAMES, appendRecord, bindingOf, currentSession, effectiveHarness, unfinished } = require("./run_state");
const { awaitingScan, decide, loadRun } = require("./exec_state");
const { UNRESOLVED, agentWarnings, normalizeBinding, requestLabel, requestMismatch, selectionCell, thinkingText } = require("./binding");

const INPUT_FILE = "rebind-input.json";
const DEFAULT_AGENTS = { pi: "general-purpose", cc: "orchestrator-turn" };

const slashed = (file) => file.split(path.sep).join("/");

function readInput(file) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8").replace(/^\uFEFF/, ""));
  } catch (error) {
    throw new UsageError(`cannot read the rebind input: ${(error && error.code) || "not valid JSON"}`);
  }
}

function openText(open) {
  return open.map((entry) => {
    const call = entry.call_id === null ? "" : ` (call ${entry.call_id})`;
    const expiry = entry.expires === undefined ? "" : `, its reservation lapses at ${new Date(entry.expires).toISOString()}`;
    return `${entry.attempt}${call}: ${entry.why}${expiry}`;
  }).join("; ");
}

const incompleteTurns = (st, decided) => st.plan.turns.filter((entry) => entry.mode !== null && !decided.completeKeys.has(entry.key));

function usedSelections(turns) {
  const used = new Map();
  for (const entry of turns) {
    if (!used.has(entry.selection)) used.set(entry.selection, []);
    used.get(entry.selection).push(entry.key);
  }
  return used;
}

// What keeps a run from moving to `target`: a launch the host refused that is
// sent again to the same host, and, on the way to Pi, work that only a Claude
// Code session can finish (the deny scan, the stop observation, the restart
// judge and the restart they allow).
function checkHoldUps(decided, target) {
  for (const frontier of decided.frontiers.values()) {
    if (frontier.state === "need" && frontier.need.type === "relaunch") {
      throw new Refusal(`the host refused the launch of attempt ${frontier.need.refused.id} and it waits to be sent again: a refused launch is sent to that host, never to another`);
    }
  }
  if (target !== "pi") return;
  const pending = [];
  for (const view of decided.views) if (awaitingScan(view)) pending.push(`${view.id} (deny-scan)`);
  for (const frontier of decided.frontiers.values()) {
    if (frontier.state === "need-stop") pending.push(`${frontier.view.id} (stop-observe)`);
    else if (frontier.state === "need-judge") pending.push(`${frontier.view.id} (restart-judge)`);
    else if (frontier.state === "need" && frontier.need.type === "restart") pending.push(`${frontier.need.aborted.id} (restart)`);
  }
  if (pending.length > 0) {
    throw new Refusal(`Claude Code attempts still need their own host: ${pending.join(", ")}; Pi has no such step, so finish them in the Claude Code session that runs this plan`);
  }
}

function checkRunContinues(decided) {
  if (decided.action === "done" || decided.action === "stop" || decided.action === "replan") {
    throw new Refusal(`the run ${decided.action === "done" ? "has ended" : decided.action === "stop" ? "has stopped" : "re-plans"}: only a run that continues is rebound`);
  }
}

// The action `resume` returns when this session runs on another host than the
// one the run is bound to: what each request of the unfinished turns was, so
// the parent can observe the same on this host, and the agents, with this
// host's default. null on the bound host, and when the session cannot be read.
function rebindAction(st, decided) {
  const here = currentSession();
  if (here.session === null) return null;
  const bound = bindingOf(st);
  if (bound.host.harness === here.harness) return null;
  checkHoldUps(decided, here.harness);
  const turns = incompleteTurns(st, decided);
  const selections = [...usedSelections(turns)].map(([name, keys]) => {
    const selection = bound.selections[name];
    return { selection: name, turns: keys, source: selection.source, request: selection.request ?? null, effort: selection.effort, thinking: thinkingText(selection.thinking), model: selection.model };
  });
  const fallback = DEFAULT_AGENTS[here.harness];
  const agents = new Map([[`${fallback}\u0000`, { name: fallback, scope: null, default: true, turns: [] }]]);
  for (const entry of turns) {
    const name = entry.agent ?? fallback;
    const scope = entry.agent === null ? null : entry.agentScope;
    const key = `${name}\u0000${scope ?? ""}`;
    if (!agents.has(key)) agents.set(key, { name, scope, turns: [] });
    agents.get(key).turns.push(entry.key);
  }
  return {
    action: "rebind", from: bound.host.harness, to: here.harness, run: slashed(st.run), input: slashed(path.join(st.run, INPUT_FILE)),
    selections, agents: [...agents.values()],
  };
}

// The default agent runs the turns that name none and every inserted turn, so
// it is the new host's own while any turn remains.
function checkDefaultAgent(input, turns) {
  if (input === null || typeof input !== "object" || input.host === null || typeof input.host !== "object") return;
  const { harness, agent } = input.host;
  if (!Object.prototype.hasOwnProperty.call(DEFAULT_AGENTS, harness) || typeof agent !== "string") return;
  const expected = DEFAULT_AGENTS[harness];
  if (agent === expected || turns.length === 0) return;
  const own = turns.filter((entry) => entry.agent === null).map((entry) => entry.key);
  const who = own.length === 0 ? "inserted turns run as the default" : `${own.length > 1 ? "turns" : "turn"} ${own.join(", ")} and inserted turns run as the default`;
  throw new Refusal(`host.agent is ${agent}, but the default agent on ${HARNESS_NAMES[harness]} is ${expected}: ${who}; write host.agent ${expected}`);
}

function checkRequests(bound, next, used, from) {
  const unresolved = [];
  let inexact = null;
  for (const [name, keys] of used) {
    const previous = bound.selections[name];
    const answer = next.selections[name];
    const mismatch = requestMismatch(previous, answer);
    if (mismatch !== null) throw new Refusal(`turn ${keys[0]}: selection ${name} cannot move: ${mismatch}`);
    if (answer.match === UNRESOLVED) {
      unresolved.push(`${keys.length > 1 ? "turns" : "turn"} ${keys.join(", ")}: selection ${name} asks for ${requestLabel(previous)}, which ${HARNESS_NAMES[next.host.harness]} cannot resolve: ${answer.grounds}`);
    } else if (answer.match !== "exact" && inexact === null) {
      inexact = `turn ${keys[0]}: selection ${name} matched its request as ${answer.match} on ${HARNESS_NAMES[next.host.harness]}: ${answer.grounds}; only an exact match moves a run`;
    }
  }
  if (unresolved.length > 0) {
    throw new Refusal(`${unresolved.join("; ")}; the run stays on ${HARNESS_NAMES[from]}: resume it in a ${HARNESS_NAMES[from]} session, or make a new plan`);
  }
  if (inexact !== null) throw new Refusal(inexact);
}

function checkAgentWarnings(next, turns) {
  const stops = agentWarnings({ host: next.host, selections: next.selections, agents: next.agents, turns }).filter((warning) => warning.autoStops || warning.scope === true);
  if (stops.length > 0) throw new Refusal(`${stops.map((warning) => warning.text).join("; ")}: a rebind has no approval to show this to, so the run stays on its host`);
}

function opRebind(args, hooks = {}) {
  const { flags, positional } = parseArguments(args, ["run", "input"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const input = readInput(requireFlag(flags, "input"));
  const st = loadRun(requireFlag(flags, "run"));
  const decided = decide(st);
  const open = unfinished(st);
  if (open.length > 0) throw new Refusal(`an attempt of this run is not known to have ended, so the run stays on its host: ${openText(open)}`);
  checkRunContinues(decided);
  const turns = incompleteTurns(st, decided);
  checkDefaultAgent(input, turns);
  const next = normalizeBinding(input, turns, { unresolved: true });
  const bound = bindingOf(st);
  const from = bound.host.harness;
  const to = next.host.harness;
  if (to === from) throw new Refusal(`this run is already bound to ${HARNESS_NAMES[from]}: a rebind moves it to the other host`);
  const here = currentSession();
  if (here.session !== null && here.harness !== to) {
    throw new Refusal(`the input is for ${HARNESS_NAMES[to]}, and this session runs on ${HARNESS_NAMES[here.harness]}: observe the host this session runs on`);
  }
  checkHoldUps(decided, to);
  const used = usedSelections(turns);
  checkRequests(bound, next, used, from);
  checkAgentWarnings(next, turns);
  const changes = [...used].map(([name, keys]) => ({ selection: name, turns: keys, from: selectionCell(bound.selections[name]), to: selectionCell(next.selections[name]) }));
  const answered = Object.fromEntries(Object.entries(next.selections).filter(([, selection]) => selection.match !== UNRESOLVED));
  const row = {
    record: "rebind", id: crypto.randomUUID(), at: Date.now(), session: here.session, from, driver: st.replayed.driver,
    host: next.host, selections: { ...bound.selections, ...answered }, route: next.route, agents: next.agents, changes,
  };
  if (hooks.beforeAppend !== undefined) hooks.beforeAppend();
  appendRecord(st.ledgerFile, row);
  const after = loadRun(st.run);
  if (after.replayed.binding === null || after.replayed.binding.id !== row.id) {
    const raced = unfinished(after);
    const why = after.replayed.reasons.get(row.id);
    throw new Refusal(`the rebind was not recorded (${why ?? "lost"}): ${raced.length > 0 ? `an attempt was reserved first: ${openText(raced)}` : "the run changed hands or hosts first"}; read the run again`);
  }
  const lines = [`OK rebind from=${from} to=${to} turns=${turns.map((entry) => entry.key).join(",") || "none"}`];
  for (const entry of turns) lines.push(`turn ${entry.key}: ${selectionCell(bound.selections[entry.selection])} -> ${selectionCell(next.selections[entry.selection])}`);
  process.stdout.write(`${lines.join("\n")}\n`);
  return 0;
}

// This session takes the run over from the session that drives it: nothing is
// unfinished, and the ledger's order then decides between sessions that try at
// once. Returns { taken, from, driver } and, when it did not take over, why:
// `lost` is "unfinished" (an attempt is not known to have ended, in `open`) or
// "driver" (another session took the run first). A session that cannot be read
// takes nothing (`unidentified`).
function drive(run, hooks = {}) {
  const here = currentSession();
  const st = loadRun(run);
  if (!st.started) throw new Refusal(`plan ${st.planId} has not been started: there is no driver to take over from`);
  const from = st.replayed.driver;
  if (here.session === null) return { taken: false, unidentified: true, from, driver: from };
  if (here.harness !== effectiveHarness(st)) {
    throw new Refusal(`this session runs on ${HARNESS_NAMES[here.harness]} and the run is bound to ${HARNESS_NAMES[effectiveHarness(st)]}: rebind the run before it is taken over`);
  }
  if (from === here.session) return { taken: false, from, driver: from };
  const open = unfinished(st);
  if (open.length > 0) return { taken: false, lost: "unfinished", open, from, driver: from };
  const row = { record: "drive", id: crypto.randomUUID(), session: here.session, harness: here.harness, from, at: Date.now() };
  if (hooks.beforeAppend !== undefined) hooks.beforeAppend();
  appendRecord(st.ledgerFile, row);
  const after = loadRun(run);
  if (after.replayed.driver === here.session) return { taken: true, from, driver: here.session };
  const reason = after.replayed.reasons.get(row.id);
  return { taken: false, lost: reason === "unfinished" ? "unfinished" : "driver", open: unfinished(after), from, driver: after.replayed.driver };
}

module.exports = { drive, opRebind, rebindAction };
