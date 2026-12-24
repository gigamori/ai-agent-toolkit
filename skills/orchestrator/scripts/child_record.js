// child_record.js -- reads what a delegated turn left in its own record and
// writes its last reply into a small file in the run directory, so that the
// orchestrator never reads the record itself. A module only.
//
// The record is a Pi child session file (the `childSessionPath` that the
// subagent tool's wait / status results carry), or, on Claude Code, the
// transcript of this session's agent delegated under `description`, found the
// way cc_transcripts.js finds it.
//
// The last reply is the one the host itself reports as the child's output:
// the first text block of the last assistant message that has a text block
// (Pi: getFinalOutput of the subagent tool), or the last text block of the
// last message id that has one (Claude Code: what the Agent tool returns).
// A Claude Code child that ends by calling its `SubagentHandback` tool has that
// call's `message` as its reply: it counts as a text block and as a clean end.
// writeRecord writes it byte for byte after a fixed marker line, up to the end
// of the file, with nothing added. `reply:` says whether that message ended cleanly
// (`complete`), did not (`cut`), or the host's reply is empty or no assistant
// message has a text block (`none`, and the body reads `(no reply)`). A Claude
// Code message that carries no stop_reason at all is read as `complete`: the
// record is read only for a child the host returned as completed.
//
// Given a deliverable, writeRecord copies its `## Decision request` section
// (to the next heading of level 1 or 2 outside code fences) verbatim above the
// marker. A deliverable that does not exist or does not read gives
// `decision-request: none`, never a refusal. The output file is created, never
// overwritten.
//
// Exports the readers of a record: piReply / ccReply (the last reply, as
// above), piTools / ccTools (the names of the tools the host gave the child:
// on Pi the `toolsAdded` of every system message, on Claude Code the
// `shape.tools` of every api-request-shape entry; null when the record holds
// none), piCommands / ccCommands, piUsage / ccUsage, ccPrompt (the first
// user message of a Claude Code record: the prompt the child received) and
// piPrompt (the same for a Pi record, with the host's `Task: ` wrapper, and a
// handoff that precedes it, taken off); toolActivity (whether the child read
// the task file, and the paths its file tools wrote); and writeRecord.
//
// Node's standard library only.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");

const { Refusal, jsonLines } = util;

const MARKER = "--- last reply (verbatim, to the end of this file) ---";
const NO_REPLY = "(no reply)";
const PI_CLEAN_STOP = "stop";
const CC_CLEAN_STOP = "end_turn";
const CC_HANDBACK = "SubagentHandback";
const PI_SHELL = "bash";
const CC_SHELL = "Bash";
const PI_SHELLS = ["bash", "powershell"];
const CC_SHELLS = ["Bash", "PowerShell"];
const PI_READ = "read";
const CC_READ = "Read";
const PI_WRITES = ["edit", "write"];
const CC_WRITES = ["Edit", "Write", "MultiEdit", "NotebookEdit"];
const PI_TASK_PREFIX = "Task: ";
const PI_HANDOFF_JOIN = "\n\nTask: ";
const PI_EXIT = /Command exited with code (\d+)\s*$/;
const CC_EXIT = /^Exit code (\d+)/;
const DECISION_HEADING = /^## Decision request[ \t]*$/;
const SECTION_END = /^#{1,2}[ \t]/;
const FENCE = /^ {0,3}(`{3,}|~{3,})/;

function textOf(block) {
  return block && typeof block === "object" && block.type === "text" && typeof block.text === "string"
    ? block.text
    : null;
}

// The entries on the branch that ends at the last entry carrying an id, in
// order from the root. A chain that breaks falls back to file order.
function handbackOf(block) {
  return block && typeof block === "object" && block.type === "tool_use" && block.name === CC_HANDBACK
    && block.input && typeof block.input.message === "string" ? block.input.message : null;
}

function piBranch(entries) {
  const byId = new Map();
  let leaf = null;
  for (const { entry } of entries) {
    if (typeof entry.id === "string") {
      byId.set(entry.id, entry);
      leaf = entry;
    }
  }
  if (leaf === null) return entries.map(({ entry }) => entry);
  const branch = [];
  const seen = new Set();
  for (let at = leaf; at && !seen.has(at.id); at = byId.get(at.parentId)) {
    seen.add(at.id);
    branch.push(at);
    if (at.parentId == null) return branch.reverse();
  }
  return entries.map(({ entry }) => entry);
}

function piReply(file) {
  const entries = jsonLines(file);
  const branch = piBranch(entries);
  for (let index = branch.length - 1; index >= 0; index -= 1) {
    const entry = branch[index];
    const message = entry.type === "message" ? entry.message : null;
    if (!message || message.role !== "assistant" || !Array.isArray(message.content)) continue;
    const text = message.content.map(textOf).find((value) => value !== null);
    if (text === undefined) continue;
    return {
      text,
      empty: text.trim() === "",
      entry: typeof entry.id === "string" ? entry.id : "-",
      stopReason: typeof message.stopReason === "string" ? message.stopReason : "-",
      clean: message.stopReason === PI_CLEAN_STOP,
    };
  }
  return null;
}

function ccReply(file) {
  const groups = [];
  for (const { entry } of jsonLines(file)) {
    const message = entry.message;
    if (entry.type !== "assistant" || !message || message.role !== "assistant") continue;
    const id = typeof message.id === "string" ? message.id : null;
    let group = groups.length > 0 ? groups[groups.length - 1] : null;
    if (group === null || id === null || group.id !== id) {
      group = { id, last: null, stopReason: null, handed: false };
      groups.push(group);
    }
    for (const block of Array.isArray(message.content) ? message.content : []) {
      const text = textOf(block) ?? handbackOf(block);
      if (text !== null) {
        group.last = text;
        group.handed = textOf(block) === null;
      }
    }
    if (typeof message.stop_reason === "string") group.stopReason = message.stop_reason;
  }
  for (let index = groups.length - 1; index >= 0; index -= 1) {
    const group = groups[index];
    if (group.last === null) continue;
    return {
      text: group.last,
      empty: group.last.trim() === "",
      entry: group.id || "-",
      stopReason: group.stopReason || "-",
      clean: group.handed || group.stopReason === null || group.stopReason === CC_CLEAN_STOP,
    };
  }
  return null;
}

function ccPrompt(file) {
  for (const { entry } of jsonLines(file)) {
    const message = entry.message;
    if (entry.type !== "user" || !message || message.role !== "user") continue;
    if (typeof message.content === "string") return message.content;
    const texts = (Array.isArray(message.content) ? message.content : []).map(textOf).filter((text) => text !== null);
    if (texts.length > 0) return texts.join("\n");
  }
  return null;
}

function piPrompt(file) {
  for (const entry of piBranch(jsonLines(file))) {
    const message = entry.type === "message" ? entry.message : null;
    if (!message || message.role !== "user") continue;
    const text = typeof message.content === "string"
      ? message.content
      : (Array.isArray(message.content) ? message.content : []).map(textOf).filter((value) => value !== null).join("\n");
    if (text === "") continue;
    if (text.startsWith(PI_TASK_PREFIX)) return text.slice(PI_TASK_PREFIX.length);
    const at = text.indexOf(PI_HANDOFF_JOIN);
    return at < 0 ? text : text.slice(at + PI_HANDOFF_JOIN.length);
  }
  return null;
}

function toolNames(holders) {
  const names = new Set();
  let found = false;
  for (const tools of holders) {
    if (!Array.isArray(tools)) continue;
    found = true;
    for (const tool of tools) names.add(tool && typeof tool === "object" && typeof tool.name === "string" ? tool.name : "(unnamed)");
  }
  return found ? [...names] : null;
}

function piTools(file) {
  return toolNames(jsonLines(file).map(({ entry }) => (entry.type === "message" && entry.message && entry.message.role === "system"
    ? entry.message.toolsAdded : undefined)));
}

function ccTools(file) {
  return toolNames(jsonLines(file).map(({ entry }) => (entry.type === "api-request-shape" && entry.shape ? entry.shape.tools : undefined)));
}

function resultText(content) {
  if (typeof content === "string") return content;
  if (!Array.isArray(content)) return "";
  return content.map(textOf).filter((text) => text !== null).join("\n");
}

function commandRows(calls, results, exitOf) {
  return calls.map(({ id, command }) => {
    const result = results.get(id);
    if (result === undefined || typeof result.error !== "boolean") return { command, outcome: "unknown", exit: null };
    if (!result.error) return { command, outcome: "ok", exit: null };
    const found = exitOf.exec(result.text);
    return { command, outcome: "failed", exit: found === null ? null : Number(found[1]) };
  });
}

function piCommands(file) {
  const calls = [];
  const results = new Map();
  for (const entry of piBranch(jsonLines(file))) {
    const message = entry.type === "message" ? entry.message : null;
    if (!message) continue;
    if (message.role === "assistant" && Array.isArray(message.content)) {
      for (const block of message.content) {
        if (block && block.type === "toolCall" && block.name === PI_SHELL && typeof block.id === "string" && block.arguments && typeof block.arguments.command === "string") {
          calls.push({ id: block.id, command: block.arguments.command });
        }
      }
    } else if (message.role === "toolResult" && message.toolName === PI_SHELL && typeof message.toolCallId === "string") {
      results.set(message.toolCallId, { error: message.isError, text: resultText(message.content) });
    }
  }
  return commandRows(calls, results, PI_EXIT);
}

function ccCommands(file) {
  const calls = [];
  const results = new Map();
  for (const { entry } of jsonLines(file)) {
    if (entry.type !== "assistant" && entry.type !== "user") continue;
    const content = entry.message && entry.message.content;
    if (!Array.isArray(content)) continue;
    for (const block of content) {
      if (!block || typeof block !== "object") continue;
      if (block.type === "tool_use" && block.name === CC_SHELL && typeof block.id === "string" && block.input && typeof block.input.command === "string") {
        calls.push({ id: block.id, command: block.input.command });
      } else if (block.type === "tool_result" && typeof block.tool_use_id === "string") {
        results.set(block.tool_use_id, { error: block.is_error, text: resultText(block.content) });
      }
    }
  }
  return commandRows(calls, results, CC_EXIT);
}

const slash = (given) => given.replace(/\\/g, "/").replace(/\/{2,}/g, "/");
const fold = (given) => (process.platform === "win32" ? given.toLowerCase() : given);

function pathForms(file, cwd) {
  const absolute = util.absolutePath(file);
  const forms = new Set([slash(absolute)]);
  const drive = /^([A-Za-z]):\/(.*)$/.exec(slash(absolute));
  if (drive) forms.add(`/${drive[1].toLowerCase()}/${drive[2]}`);
  if (typeof cwd === "string" && cwd !== "") {
    const relative = slash(path.relative(util.absolutePath(cwd), absolute));
    if (relative !== "" && !relative.startsWith("../") && !path.isAbsolute(relative)) forms.add(relative);
  }
  return [...forms].map(fold);
}

function sameFile(given, file, cwd) {
  if (typeof given !== "string" || given === "") return false;
  const base = typeof cwd === "string" && cwd !== "" ? util.absolutePath(cwd) : process.cwd();
  return util.samePath(path.isAbsolute(given) || /^\/[A-Za-z](?:\/|$)/.test(given) ? given : path.resolve(base, given), file);
}

function activityOf(calls, results, harness, file, cwd) {
  const shells = harness === "pi" ? PI_SHELLS : CC_SHELLS;
  const reads = harness === "pi" ? PI_READ : CC_READ;
  const writes = harness === "pi" ? PI_WRITES : CC_WRITES;
  const forms = typeof file === "string" && file !== "" ? pathForms(file, cwd) : [];
  let read = false;
  const files = [];
  for (const call of calls) {
    const failed = results.get(call.id) === true;
    if (call.name === reads && forms.length > 0 && !failed && sameFile(call.path, file, cwd)) read = true;
    if (shells.includes(call.name) && forms.length > 0 && typeof call.command === "string") {
      const text = fold(slash(call.command));
      if (forms.some((form) => text.includes(form))) read = true;
    }
    if (writes.includes(call.name) && !failed && typeof call.path === "string" && call.path !== "") {
      const shown = slash(call.path);
      if (!files.includes(shown)) files.push(shown);
    }
  }
  return { read: forms.length === 0 ? "unknown" : read ? "read" : "missing", files };
}

function piActivity(file, taskFile) {
  const calls = [];
  const results = new Map();
  let usable = false;
  let cwd = null;
  for (const { entry } of jsonLines(file)) if (entry.type === "session" && typeof entry.cwd === "string") cwd = entry.cwd;
  for (const entry of piBranch(jsonLines(file))) {
    const message = entry.type === "message" ? entry.message : null;
    if (!message) continue;
    if (message.role === "assistant" || message.role === "user") usable = true;
    if (message.role === "assistant" && Array.isArray(message.content)) {
      for (const block of message.content) {
        if (!block || block.type !== "toolCall" || typeof block.name !== "string" || typeof block.id !== "string") continue;
        const given = block.arguments && typeof block.arguments === "object" ? block.arguments : {};
        calls.push({ id: block.id, name: block.name, path: given.path, command: given.command });
      }
    } else if (message.role === "toolResult" && typeof message.toolCallId === "string") {
      results.set(message.toolCallId, message.isError === true);
    }
  }
  return usable ? activityOf(calls, results, "pi", taskFile, cwd) : null;
}

function ccActivity(file, taskFile) {
  const calls = [];
  const results = new Map();
  const seen = new Set();
  let usable = false;
  let cwd = null;
  for (const { entry } of jsonLines(file)) {
    if (cwd === null && typeof entry.cwd === "string") cwd = entry.cwd;
    if (entry.type !== "assistant" && entry.type !== "user") continue;
    usable = true;
    const content = entry.message && entry.message.content;
    if (!Array.isArray(content)) continue;
    for (const block of content) {
      if (!block || typeof block !== "object") continue;
      if (block.type === "tool_use" && typeof block.name === "string" && typeof block.id === "string" && !seen.has(block.id)) {
        seen.add(block.id);
        const given = block.input && typeof block.input === "object" ? block.input : {};
        calls.push({ id: block.id, name: block.name, path: given.file_path ?? given.notebook_path, command: given.command });
      } else if (block.type === "tool_result" && typeof block.tool_use_id === "string") {
        results.set(block.tool_use_id, block.is_error === true);
      }
    }
  }
  return usable ? activityOf(calls, results, "cc", taskFile, cwd) : null;
}

function toolActivity(file, harness, taskFile) {
  try {
    if (typeof file !== "string" || file === "" || (harness !== "pi" && harness !== "cc")) return { read: "unknown", files: [] };
    const found = harness === "pi" ? piActivity(file, taskFile) : ccActivity(file, taskFile);
    return found === null ? { read: "unknown", files: [] } : found;
  } catch {
    return { read: "unknown", files: [] };
  }
}

const counted = (rows, key) => rows.reduce((total, row) => total + (Number.isFinite(row[key]) ? row[key] : 0), 0);

function piUsage(file) {
  const found = [];
  for (const entry of piBranch(jsonLines(file))) {
    const message = entry.type === "message" ? entry.message : null;
    if (message && message.role === "assistant" && message.usage && typeof message.usage === "object") found.push(message.usage);
  }
  if (found.length === 0) return null;
  const fees = found.map((usage) => (usage.cost && Number.isFinite(usage.cost.total) ? usage.cost.total : null)).filter((fee) => fee !== null);
  return {
    messages: found.length, partial: 0,
    input: counted(found, "input"), output: counted(found, "output"), cache_read: counted(found, "cacheRead"), cache_write: counted(found, "cacheWrite"),
    cost_usd: fees.length === 0 ? null : fees.reduce((total, fee) => total + fee, 0),
  };
}

function ccUsage(file) {
  const messages = new Map();
  for (const { entry } of jsonLines(file)) {
    const message = entry.message;
    if (entry.type !== "assistant" || !message || !message.usage || typeof message.usage !== "object") continue;
    const id = typeof message.id === "string" ? message.id : `line-${messages.size}`;
    const held = messages.get(id) ?? { usage: message.usage, final: null, output: 0 };
    held.usage = message.usage;
    held.output = Math.max(held.output, Number.isFinite(message.usage.output_tokens) ? message.usage.output_tokens : 0);
    if (typeof message.stop_reason === "string") held.final = message.usage;
    messages.set(id, held);
  }
  if (messages.size === 0) return null;
  const list = [...messages.values()];
  return {
    messages: list.length, partial: list.filter((held) => held.final === null).length,
    input: counted(list.map((held) => held.usage), "input_tokens"),
    output: list.reduce((total, held) => total + (held.final !== null && Number.isFinite(held.final.output_tokens) ? held.final.output_tokens : held.output), 0),
    cache_read: counted(list.map((held) => held.usage), "cache_read_input_tokens"),
    cache_write: counted(list.map((held) => held.usage), "cache_creation_input_tokens"),
    cost_usd: null,
  };
}

function decisionRequest(file) {
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (err) {
    throw new Refusal(`cannot read ${file} (${(err && err.code) || "IO"})`);
  }
  const lines = text.split("\n");
  let fence = null;
  let start = -1;
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index].replace(/\r$/, "");
    const open = FENCE.exec(line);
    if (fence !== null) {
      if (open && open[1][0] === fence[0] && open[1].length >= fence.length && line.trim() === open[1]) fence = null;
      continue;
    }
    if (open) {
      fence = open[1];
      continue;
    }
    if (start < 0) {
      if (DECISION_HEADING.test(line)) start = index;
    } else if (SECTION_END.test(line)) {
      return lines.slice(start, index).join("\n").replace(/\s+$/, "");
    }
  }
  return start < 0 ? null : lines.slice(start).join("\n").replace(/\s+$/, "");
}

function writeRecord({ out, source, reply, deliverable }) {
  let request = "-";
  let section = null;
  if (deliverable !== undefined) {
    try {
      section = decisionRequest(deliverable);
    } catch (error) {
      if (!(error instanceof Refusal)) throw error;
    }
    request = section === null ? "none" : "copied";
  }

  const noReply = reply === null || reply.empty;
  const state = noReply ? "none" : reply.clean ? "complete" : "cut";
  const head = [
    `source: ${source.split(path.sep).join("/")}`,
    `entry: ${reply === null ? "-" : reply.entry}`,
    `stop-reason: ${reply === null ? "-" : reply.stopReason}`,
    `reply: ${state}`,
  ];
  if (deliverable !== undefined) {
    head.push(`decision-request: ${request === "copied" ? `copied from ${deliverable.split(path.sep).join("/")}` : "none"}`);
  }
  const parts = [head.join("\n")];
  if (section !== null) parts.push(section);
  const body = `${parts.join("\n\n")}\n\n${MARKER}\n${noReply ? NO_REPLY : reply.text}`;

  fs.writeFileSync(out, body, { encoding: "utf8", flag: "wx" });
  return { state, request };
}

module.exports = { piReply, ccReply, ccPrompt, piPrompt, toolActivity, piTools, ccTools, piCommands, ccCommands, piUsage, ccUsage, writeRecord };
