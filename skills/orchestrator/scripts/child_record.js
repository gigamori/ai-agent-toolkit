// child_record.js -- pulls what a delegated turn left in its own record into a
// small file in the run directory, so that the orchestrator never reads the
// record itself.
//
//   node child_record.js extract --out <file.md>
//        (--pi-session <session.jsonl> | --cc-desc <description> [--cc-root <dir>])
//        [--deliverable <file.md>] [--label <text>]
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
// It is written byte for byte after a fixed marker line, up to the end of the
// file, with nothing added. `reply:` says whether that message ended cleanly
// (`complete`), did not (`cut`), or the host's reply is empty or no assistant
// message has a text block (`none`, and the body reads `(no reply)`). A Claude
// Code message that carries no stop_reason at all is read as `complete`: the
// extraction runs only for a child the host returned as completed.
//
// With --deliverable the `## Decision request` section of that file (to the
// next heading of level 1 or 2 outside code fences) is copied verbatim above
// the marker.
//
// Prints one line, `OK child-record file=<out> source=<record> reply=<state>
// decision-request=<copied|none|->`, and never any of the record's content.
// With --label (one line of text, no newline) it prints a second line,
// `child-record: <label>; file: <out>; reply: <state>`, that the caller copies
// as it is into the run index and into a stop report.
// The output file is created, never overwritten.
//
// Exit 0 written. Exit 1 refused (no record, unreadable, output exists).
// Exit 64 usage. Exit 70 internal.
//
// Required as a module it runs nothing and gives the readers of a record:
// piReply / ccReply (the last reply, as above) and piTools / ccTools (the
// names of the tools the host gave the child: on Pi the `toolsAdded` of every
// system message, on Claude Code the `shape.tools` of every api-request-shape
// entry; null when the record holds none), and writeRecord, which writes the
// file `extract` writes from a reply already read.
//
// Node's standard library only.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");
const { delegationTranscripts } = require("./cc_transcripts");

const { Refusal, UsageError, jsonLines, parseArguments, requireFlag, runCli } = util;

const SCRIPT = "child_record";
const MARKER = "--- last reply (verbatim, to the end of this file) ---";
const NO_REPLY = "(no reply)";
const PI_CLEAN_STOP = "stop";
const CC_CLEAN_STOP = "end_turn";
const PI_SHELL = "bash";
const CC_SHELL = "Bash";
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
      group = { id, last: null, stopReason: null };
      groups.push(group);
    }
    for (const block of Array.isArray(message.content) ? message.content : []) {
      const text = textOf(block);
      if (text !== null) group.last = text;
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
      clean: group.stopReason === null || group.stopReason === CC_CLEAN_STOP,
    };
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

function readable(file) {
  try {
    return fs.statSync(file).isFile();
  } catch {
    return false;
  }
}

function opExtract(args) {
  const { flags, positional } = parseArguments(args, ["out", "pi-session", "cc-desc", "cc-root", "deliverable", "label"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const outGiven = requireFlag(flags, "out");
  if (!path.isAbsolute(outGiven)) throw new UsageError(`--out must be an absolute path: ${outGiven}`);
  if (!outGiven.endsWith(".md")) throw new UsageError(`--out must end in .md: ${outGiven}`);
  const out = util.absolutePath(outGiven);
  const pi = flags["pi-session"];
  const cc = flags["cc-desc"];
  if ((pi === undefined) === (cc === undefined)) throw new UsageError("give exactly one of --pi-session and --cc-desc");
  if (flags["cc-root"] !== undefined && cc === undefined) throw new UsageError("--cc-root goes with --cc-desc");
  const label = flags.label;
  if (label !== undefined && (label.trim() === "" || /[\r\n]/.test(label))) throw new UsageError("--label must be one non-empty line");

  let source;
  if (pi !== undefined) {
    source = util.absolutePath(pi);
    if (!readable(source)) throw new Refusal(`no readable child session at ${source}`);
  } else {
    const root = flags["cc-root"] === undefined ? undefined : util.absolutePath(flags["cc-root"]);
    const found = delegationTranscripts(cc, root);
    if (found.transcripts.length === 0) throw new Refusal(found.reason);
    source = found.transcripts[0];
  }
  const reply = pi !== undefined ? piReply(source) : ccReply(source);
  const deliverable = flags.deliverable === undefined ? undefined : util.absolutePath(flags.deliverable);
  const { state, request } = writeRecord({ out, source, reply, deliverable });
  process.stdout.write(`OK child-record file=${out.split(path.sep).join("/")} source=${source.split(path.sep).join("/")} reply=${state} decision-request=${request}\n`);
  if (label !== undefined) process.stdout.write(`child-record: ${label}; file: ${out.split(path.sep).join("/")}; reply: ${state}\n`);
  return 0;
}

function writeRecord({ out, source, reply, deliverable }) {
  let request = "-";
  let section = null;
  if (deliverable !== undefined) {
    section = decisionRequest(deliverable);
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

  try {
    fs.writeFileSync(out, body, { encoding: "utf8", flag: "wx" });
  } catch (err) {
    throw new Refusal(`cannot create ${out} (${(err && err.code) || "IO"})`);
  }
  return { state, request };
}

const USAGE = [
  `usage: node ${SCRIPT}.js extract --out <file.md> (--pi-session <session.jsonl> | --cc-desc <description> [--cc-root <dir>]) [--deliverable <file.md>] [--label <text>]`,
];

module.exports = { piReply, ccReply, piTools, ccTools, piCommands, ccCommands, piUsage, ccUsage, writeRecord };

if (require.main === module) {
  runCli(SCRIPT, USAGE, function main(args) {
    const operation = args[0];
    if (operation === "extract") return opExtract(args.slice(1));
    throw new UsageError(`unknown operation: ${operation}`);
  });
}
