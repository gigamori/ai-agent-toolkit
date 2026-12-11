// step_design.js -- the step-design child of the orchestrator: whether to
// launch it, the prompt and native call that launch it, and what its reply may
// become. The child decides the steps of a run with read tools only; it is a
// planning delegation, not a turn, and the ledger does not hold it.
//
//   node step_design.js need --run <run dir> <document> [<situation>]
//   node step_design.js launch --run <run dir> --harness pi|cc <document> [<situation>]
//        --resolved-model <model id>
//        (--expected-resolution <ref> for pi | --model sonnet|opus|haiku|fable for cc)
//        [--workflow-spec <file>] [--context <file>]... [--retry <reason>]
//   node step_design.js reply --run <run dir> (--pi-session <child session.jsonl> | [--cc-root <dir>])
//   node step_design.js copy-edited --from <earlier run>/steps.md --run <run dir>
//
//   <document>   --document <file> --heading-line <n>  |  --next-steps <task file>
//   <situation>  --decision <file> (a plan made again after an answer changed
//                the remaining steps), --draft (a follow-up drafted from the
//                workflow; the document is <run dir>/request.md), --revision
//                (the user asked in words to change the steps)
//
// need prints `OK step-design need=<required|optional> reason=<why> lines=<n>`.
// The child is required for two or more non-blank lines, for a document an
// earlier run delivered (its directory holds an index.md whose attempt record
// names the file), and in each situation; one line is optional.
//
// launch writes <run dir>/step-design-<n>.json (attempt n = 1, or 2 with
// --retry; never a third) and prints the native call arguments it holds:
// Pi `subagent` with contextMode inherit and nested false, Claude Code
// `Agent` in the background. The deadline is fixed.
//
// reply reads the last launch's child record. It first checks the tools the
// host gave the child (Pi: toolsAdded of the record's system messages; Claude
// Code: shape.tools of its api-request-shape entries) and takes no reply from
// a child that held anything but read tools or whose tools cannot be read.
// On Claude Code the server-side `advisor` the host adds whatever the agent's
// allowlist says is taken as well: it consults another model and can run,
// delegate or write nothing on this machine.
// Then it writes <run dir>/step-design-<n>-reply.md, reads the one block that
// ends the reply, and writes steps.md (the steps block) or split-reasons.md
// (the document-list block for a list of two or more lines). A file an earlier
// attempt of this run wrote is replaced only while it still holds what that
// attempt gave. It prints one `step-design:` line for the run index on every
// outcome after the record is read.
//
// copy-edited copies a steps.md the user edited into a new run directory.
//
// Exit 0 done. Exit 1 refused: the message says `not taken, launch again`,
// `not taken, stop needs-human` or `not taken, stop blocked` for a reply, or
// why nothing was written. Exit 64 usage. Exit 70 internal.
//
// Node's standard library only.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");
const { piReply, ccReply, piTools, ccTools } = require("./child_record");
const { delegationTranscripts } = require("./cc_transcripts");
const { extractDocument, extractTaskflow } = require("./task_sources");
const { readLedger } = require("./delegation_plan");

const { Refusal, UsageError, runCli } = util;

const SCRIPT = "step_design";
const AGENT = "orchestrator-step-design";
const DEADLINE_SECONDS = 1200;
const MAX_ATTEMPTS = 2;
const CC_MODELS = ["sonnet", "opus", "haiku", "fable"];
const READ_TOOLS = { pi: ["read", "grep", "find"], cc: ["Read", "Grep", "Glob", "advisor"] };
const REQUEST_FILE = "request.md";
const STEPS_FILE = "steps.md";
const SPLIT_REASONS_FILE = "split-reasons.md";
const MARKER = "--- reply (verbatim, to the end of this file) ---";
const NO_REPLY = "(no reply)";
const BLOCKS = {
  steps: ["-----BEGIN STEPS-----", "-----END STEPS-----"],
  document: ["-----BEGIN DOCUMENT LIST-----", "-----END DOCUMENT LIST-----"],
};
const LAUNCH_RE = /^step-design-([0-9]+)\.json$/;

const slash = (file) => file.split(path.sep).join("/");

function parse(args, valued, booleans, repeated = []) {
  const flags = {};
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (!arg.startsWith("--")) throw new UsageError(`unexpected argument: ${arg}`);
    const name = arg.slice(2);
    if (booleans.includes(name)) {
      if (flags[name]) throw new UsageError(`${arg} given twice`);
      flags[name] = true;
      continue;
    }
    if (!valued.includes(name) && !repeated.includes(name)) throw new UsageError(`unknown argument: ${arg}`);
    if (index + 1 >= args.length) throw new UsageError(`${arg} needs a value`);
    index += 1;
    if (repeated.includes(name)) {
      flags[name] = [...(flags[name] || []), args[index]];
    } else {
      if (flags[name] !== undefined) throw new UsageError(`${arg} given twice`);
      flags[name] = args[index];
    }
  }
  return flags;
}

function absoluteFlag(flags, name) {
  const value = flags[name];
  if (value === undefined) throw new UsageError(`--${name} is required`);
  if (!path.isAbsolute(value)) throw new UsageError(`--${name} must be an absolute path: ${value}`);
  return util.absolutePath(value);
}

function isFile(file) {
  try {
    return fs.statSync(file).isFile();
  } catch {
    return false;
  }
}

function runDirOf(flags) {
  const run = absoluteFlag(flags, "run");
  let directory = false;
  try {
    directory = fs.statSync(run).isDirectory();
  } catch {
    directory = false;
  }
  if (!directory) throw new Refusal(`no run directory at ${run}`);
  return run;
}

function existingFile(flags, name) {
  const file = absoluteFlag(flags, name);
  if (!isFile(file)) throw new Refusal(`--${name} names no readable file: ${file}`);
  return file;
}

function documentOf(flags, run) {
  const given = ["document", "next-steps"].filter((name) => flags[name] !== undefined);
  if (given.length !== 1) throw new UsageError("give exactly one of --document and --next-steps");
  if (flags.draft) {
    if (flags.document === undefined) throw new UsageError("--draft takes the run's request.md as --document");
    if (!util.samePath(absoluteFlag(flags, "document"), path.join(run, REQUEST_FILE))) {
      throw new UsageError(`--draft takes the run's ${REQUEST_FILE} as --document`);
    }
  }
  if (flags.document !== undefined) {
    if (flags["heading-line"] === undefined || !/^[0-9]+$/.test(flags["heading-line"])) {
      throw new UsageError("--document needs --heading-line <0 or the 1-based heading line>");
    }
    return { kind: "document", file: existingFile(flags, "document"), heading_line: Number(flags["heading-line"]) };
  }
  if (flags["heading-line"] !== undefined) throw new UsageError("--heading-line goes with --document");
  return { kind: "taskflow-next-steps", file: existingFile(flags, "next-steps") };
}

function itemsOf(document) {
  return document.kind === "document" ? extractDocument(document.file, document.heading_line) : extractTaskflow(document.file);
}

// Whether a run delivered the document: its directory holds a run index whose
// attempt records name a file of the same name.
function deliveredEarlier(document) {
  if (document.kind !== "document") return false;
  const index = path.join(path.dirname(document.file), "index.md");
  if (!isFile(index)) return false;
  try {
    const ledger = readLedger(index);
    ledger.index();
    const name = path.basename(document.file).toLowerCase();
    return ledger.attempts.some(({ entry }) => typeof entry.file === "string" && entry.file.split(/[\\/]/).pop().toLowerCase() === name);
  } catch {
    return false;
  }
}

function situationOf(flags) {
  const named = ["decision", "draft", "revision"].filter((name) => flags[name] !== undefined);
  if (named.length > 1) throw new UsageError("give at most one of --decision, --draft and --revision");
  return named[0] || null;
}

function needOf(document, situation) {
  const found = itemsOf(document);
  const lines = found.items.flatMap((text) => text.split("\n")).filter((line) => line.trim() !== "").length;
  if (found.items.length === 0 && !found.bulleted) throw new Refusal("the document's section holds no text");
  const reasons = { decision: "plan-change", draft: "draft", revision: "revision" };
  if (situation !== null) return { need: "required", reason: reasons[situation], lines, count: found.items.length };
  if (deliveredEarlier(document)) return { need: "required", reason: "delivered-earlier", lines, count: found.items.length };
  if (found.bulleted || lines >= 2) return { need: "required", reason: "lines", lines, count: found.items.length };
  return { need: "optional", reason: "one-line", lines, count: found.items.length };
}

const SITUATION_FLAGS = ["draft", "revision"];

function opNeed(args) {
  const flags = parse(args, ["run", "document", "heading-line", "next-steps", "decision"], SITUATION_FLAGS);
  const run = runDirOf(flags);
  const situation = situationOf(flags);
  if (flags.decision !== undefined) existingFile(flags, "decision");
  const document = documentOf(flags, run);
  const need = needOf(document, situation);
  process.stdout.write(`OK step-design need=${need.need} reason=${need.reason} lines=${need.lines}\n`);
  return 0;
}

function launches(run) {
  return fs.readdirSync(run).map((name) => LAUNCH_RE.exec(name)).filter(Boolean).map((match) => Number(match[1])).sort((a, b) => a - b);
}

function readMode(name) {
  return fs.readFileSync(path.join(__dirname, "..", "modes", `${name}.md`), "utf8").replace(/\r\n/g, "\n").replace(/\n$/, "");
}

function promptOf({ document, request, situation, decision, earlier, spec, contexts, retry }) {
  const fragments = require("./prompt_fragments.json");
  const fill = (text, values) => Object.entries(values).reduce((out, [key, value]) => out.replaceAll(key, () => value), text);
  const where = document.kind === "taskflow-next-steps" ? "the Next Steps section of the task file"
    : document.heading_line === 0 ? "the whole file" : `the section under the heading on line ${document.heading_line}`;
  const inputs = ["Inputs, read by path:", `- the document: ${slash(document.file)} (${where})`,
    `- the user's words that started this run: ${slash(request)}`];
  if (decision !== null) inputs.push(`- the answer: ${slash(decision)}`);
  if (spec !== null) inputs.push(`- the workflow spec: ${slash(spec)}`);
  for (const file of contexts) inputs.push(`- also: ${slash(file)}`);
  inputs.push("You may also read the files the work is about, as far as deciding the steps needs.");
  const pieces = [readMode("_meta"), "mode: plan", readMode("plan"), readMode("_common"), fragments.stepDesignTask, fragments.stepDesignStep, inputs.join("\n")];
  if (situation === "decision") pieces.push(fill(fragments.stepDesignChange, { "<decision path>": slash(decision) }));
  if (situation === "draft") pieces.push(fragments.stepDesignDraft);
  if (situation !== "decision" && situation !== "draft" && earlier) pieces.push(fragments.stepDesignEarlier);
  pieces.push(fill(fragments.stepDesignCriteria, { "<request path>": slash(request) }), fragments.stepDesignSteps);
  if (spec !== null) pieces.push(fill(fragments.stepDesignWorkflow, { "<workflow spec path>": slash(spec) }));
  if (retry !== null) pieces.push(fill(fragments.stepDesignRetry, { "<reason>": retry }));
  pieces.push(fragments.stepDesignReply);
  return pieces.join("\n\n");
}

function opLaunch(args) {
  const flags = parse(args, ["run", "harness", "document", "heading-line", "next-steps", "decision", "workflow-spec",
    "resolved-model", "expected-resolution", "model", "retry"], SITUATION_FLAGS, ["context"]);
  const run = runDirOf(flags);
  const harness = flags.harness;
  if (harness !== "pi" && harness !== "cc") throw new UsageError("--harness must be pi or cc");
  if (harness === "pi" && (flags["expected-resolution"] === undefined || flags.model !== undefined)) {
    throw new UsageError("a Pi launch takes --expected-resolution and no --model");
  }
  if (harness === "cc" && (!CC_MODELS.includes(flags.model) || flags["expected-resolution"] !== undefined)) {
    throw new UsageError(`a Claude Code launch takes --model ${CC_MODELS.join("|")} and no --expected-resolution`);
  }
  const resolved = flags["resolved-model"];
  if (resolved === undefined || resolved.trim() === "" || /[\r\n]/.test(resolved)) throw new UsageError("--resolved-model must be one non-empty line");
  if (flags["expected-resolution"] !== undefined && (flags["expected-resolution"].trim() === "" || /[\r\n]/.test(flags["expected-resolution"]))) {
    throw new UsageError("--expected-resolution must be one non-empty line");
  }
  const situation = situationOf(flags);
  if (situation === "draft" && flags["workflow-spec"] === undefined) throw new UsageError("--draft needs --workflow-spec");
  const decision = flags.decision === undefined ? null : existingFile(flags, "decision");
  const spec = flags["workflow-spec"] === undefined ? null : existingFile(flags, "workflow-spec");
  const contexts = (flags.context || []).map((value) => existingFile({ context: value }, "context"));
  const request = path.join(run, REQUEST_FILE);
  if (!isFile(request)) throw new Refusal(`${REQUEST_FILE} is missing from the run directory: copy the user's words into it first`);
  const document = documentOf(flags, run);
  const done = launches(run);
  const attempt = done.length + 1;
  if (attempt > MAX_ATTEMPTS) throw new Refusal(`the step-design child of this run was launched ${done.length} times already: stop needs-human`);
  const retry = flags.retry === undefined ? null : flags.retry;
  if (attempt === 1 && retry !== null) throw new UsageError("--retry goes with the second launch only");
  if (attempt > 1 && (retry === null || retry.trim() === "" || /[\r\n]/.test(retry))) {
    throw new UsageError("the second launch needs --retry with the one-line reason the first was not taken");
  }
  const need = needOf(document, situation);
  const earlier = deliveredEarlier(document);
  const prompt = promptOf({ document, request, situation, decision, earlier, spec, contexts, retry });
  const description = `step design ${attempt} ${path.basename(run)}`;
  const call = harness === "pi"
    ? { agent: AGENT, task: prompt, contextMode: "inherit", nested: false, expectedResolution: flags["expected-resolution"], timeout: DEADLINE_SECONDS }
    : { description, prompt, subagent_type: AGENT, model: flags.model, run_in_background: true };
  const record = {
    record: "step-design-launch", attempt, harness, agent: AGENT, resolved_model: resolved, deadline: DEADLINE_SECONDS,
    document, items: need.count, situation, decision, earlier, workflow_spec: spec, contexts, call,
  };
  const target = path.join(run, `step-design-${attempt}.json`);
  try {
    fs.writeFileSync(target, `${JSON.stringify(record)}\n`, { encoding: "utf8", flag: "wx" });
  } catch (error) {
    throw new Refusal(`cannot create ${target} (${(error && error.code) || "IO"})`);
  }
  process.stdout.write(`${JSON.stringify(call)}\n`);
  return 0;
}

// The one block that ends a reply: { kind, body } or a reason it has none.
function blockOf(text) {
  const lines = text.replace(/\r\n/g, "\n").split("\n");
  const marks = [];
  lines.forEach((line, index) => {
    for (const [kind, [begin, end]] of Object.entries(BLOCKS)) {
      if (line.trim() === begin) marks.push({ kind, side: "begin", index });
      if (line.trim() === end) marks.push({ kind, side: "end", index });
    }
  });
  if (marks.length === 0) return { reason: "the reply ends with no steps block and no document-list block" };
  if (marks.length !== 2) return { reason: `the reply holds ${marks.length} block marker lines where one block has two` };
  const [begin, end] = marks;
  if (begin.side !== "begin" || end.side !== "end" || begin.kind !== end.kind) {
    return { reason: "the reply's block markers do not open and close one block" };
  }
  const body = lines.slice(begin.index + 1, end.index);
  while (body.length > 0 && body[0].trim() === "") body.shift();
  while (body.length > 0 && body[body.length - 1].trim() === "") body.pop();
  return { kind: begin.kind, body: body.join("\n") };
}

// The file a taken block becomes: steps.md for the steps block, and for the
// document-list block split-reasons.md when the list has a boundary.
function writtenOf(block, items) {
  if (block.kind === "steps") return { file: STEPS_FILE, content: `${block.body}\n` };
  if (items > 1) return { file: SPLIT_REASONS_FILE, content: block.body === "" ? "" : `${block.body}\n` };
  return { file: null, content: null };
}

function earlierResults(run, attempt) {
  const results = new Map();
  for (let earlier = 1; earlier < attempt; earlier += 1) {
    const launch = util.readJson(path.join(run, `step-design-${earlier}.json`));
    let text;
    try {
      text = fs.readFileSync(path.join(run, `step-design-${earlier}-reply.md`), "utf8");
    } catch {
      continue;
    }
    const at = text.indexOf(`${MARKER}\n`);
    if (launch === null || at === -1 || !/^reply: complete$/m.test(text.slice(0, at))) continue;
    const block = blockOf(text.slice(at + MARKER.length + 1));
    if (block.reason !== undefined) continue;
    const result = writtenOf(block, launch.items);
    if (result.file !== null) results.set(result.file, result.content);
  }
  return results;
}

function opReply(args) {
  const flags = parse(args, ["run", "pi-session", "cc-root"], []);
  const run = runDirOf(flags);
  const done = launches(run);
  if (done.length === 0) throw new Refusal("no step-design launch is recorded in the run directory");
  const attempt = done[done.length - 1];
  const launch = util.readJson(path.join(run, `step-design-${attempt}.json`));
  if (launch === null || launch.record !== "step-design-launch" || !["pi", "cc"].includes(launch.harness)) {
    throw new Refusal(`step-design-${attempt}.json is not a launch record`);
  }
  const replyFile = path.join(run, `step-design-${attempt}-reply.md`);
  if (fs.existsSync(replyFile)) throw new Refusal(`the reply of launch ${attempt} was already read into ${replyFile}`);
  let source;
  if (launch.harness === "pi") {
    if (flags["cc-root"] !== undefined) throw new UsageError("--cc-root goes with a Claude Code launch");
    source = existingFile(flags, "pi-session");
  } else {
    if (flags["pi-session"] !== undefined) throw new UsageError("--pi-session goes with a Pi launch");
    const root = flags["cc-root"] === undefined ? undefined : absoluteFlag(flags, "cc-root");
    const found = delegationTranscripts(launch.call.description, root);
    if (found.transcripts.length === 0) throw new Refusal(found.reason);
    source = found.transcripts[0];
  }
  const line = (reply, result) => `step-design: attempt ${attempt}; record: ${slash(source)}; reply: ${reply}; result: ${result}; model: ${launch.resolved_model}; deadline: ${launch.deadline}\n`;
  const tools = launch.harness === "pi" ? piTools(source) : ccTools(source);
  const allowed = READ_TOOLS[launch.harness];
  const extra = tools === null ? null : tools.filter((name) => !allowed.includes(name));
  if (tools === null || extra.length > 0) {
    process.stdout.write(line("-", "tools"));
    throw new Refusal(tools === null
      ? "not taken, stop blocked: the child's record shows no list of its tools, so a child that may have held more than read tools is not trusted"
      : `not taken, stop blocked: the child held tools other than read tools (${extra.join(", ")})`);
  }
  const reply = launch.harness === "pi" ? piReply(source) : ccReply(source);
  const state = reply === null || reply.empty ? "none" : reply.clean ? "complete" : "cut";
  const body = `source: ${slash(source)}\nreply: ${state}\n\n${MARKER}\n${state === "none" ? NO_REPLY : reply.text}`;
  try {
    fs.writeFileSync(replyFile, body, { encoding: "utf8", flag: "wx" });
  } catch (error) {
    throw new Refusal(`cannot create ${replyFile} (${(error && error.code) || "IO"})`);
  }
  const again = attempt < MAX_ATTEMPTS ? "not taken, launch again" : "not taken, stop needs-human";
  const refuse = (reason) => {
    process.stdout.write(line(state, "refused"));
    throw new Refusal(`${again}: ${reason}`);
  };
  if (state !== "complete") refuse(`the reply is ${state === "cut" ? "cut off" : "missing"}`);
  const block = blockOf(reply.text);
  if (block.reason !== undefined) refuse(block.reason);
  if (block.kind === "steps" && block.body === "") refuse("the steps block is empty");
  if (block.kind === "document") {
    if (launch.situation === "decision") refuse("a plan made again needs the steps block, not the document list");
    if (launch.situation === "draft") refuse("a drafted follow-up needs the steps block, not the document list");
    if (launch.earlier) refuse("the document is a deliverable of an earlier run, so the steps block is needed");
    if (launch.items <= 1 && block.body !== "") refuse("a list of one numbered line has no boundary to give a reason for");
  }
  const written = writtenOf(block, launch.items);
  const previous = earlierResults(run, attempt);
  for (const name of [STEPS_FILE, SPLIT_REASONS_FILE]) {
    const file = path.join(run, name);
    if (!fs.existsSync(file)) continue;
    let held;
    try {
      held = fs.readFileSync(file, "utf8");
    } catch {
      held = null;
    }
    if (held === null || previous.get(name) !== held) {
      process.stdout.write(line(state, "refused"));
      throw new Refusal(`not taken, stop blocked: ${name} in the run directory is not what an earlier launch of this run gave, so it is not replaced`);
    }
    fs.rmSync(file);
  }
  if (written.file !== null) {
    const target = path.join(run, written.file);
    try {
      fs.writeFileSync(target, written.content, { encoding: "utf8", flag: "wx" });
    } catch (error) {
      throw new Refusal(`cannot create ${target} (${(error && error.code) || "IO"})`);
    }
  }
  const kind = block.kind === "steps" ? "steps" : "document";
  process.stdout.write(`OK step-design attempt=${attempt} result=${kind} file=${written.file === null ? "-" : slash(path.join(run, written.file))}\n`);
  process.stdout.write(line(state, kind));
  return 0;
}

function opCopyEdited(args) {
  const flags = parse(args, ["from", "run"], []);
  const from = existingFile(flags, "from");
  if (path.basename(from).toLowerCase() !== STEPS_FILE) throw new UsageError(`--from must name a ${STEPS_FILE}`);
  const run = runDirOf(flags);
  if (util.samePath(path.dirname(from), run)) throw new UsageError("--run must be a new run directory, not the one --from is in");
  const target = path.join(run, STEPS_FILE);
  try {
    fs.writeFileSync(target, fs.readFileSync(from), { flag: "wx" });
  } catch (error) {
    throw new Refusal(`cannot create ${target} (${(error && error.code) || "IO"})`);
  }
  process.stdout.write(`OK step-design copied=${slash(target)}\n`);
  return 0;
}

const USAGE = [
  `usage: node ${SCRIPT}.js need --run <run dir> (--document <file> --heading-line <n> | --next-steps <task file>) [--decision <file> | --draft | --revision]`,
  `       node ${SCRIPT}.js launch --run <run dir> --harness pi|cc <same document and situation> --resolved-model <id> (--expected-resolution <ref> | --model sonnet|opus|haiku|fable) [--workflow-spec <file>] [--context <file>]... [--retry <reason>]`,
  `       node ${SCRIPT}.js reply --run <run dir> (--pi-session <child session.jsonl> | [--cc-root <dir>])`,
  `       node ${SCRIPT}.js copy-edited --from <earlier run>/steps.md --run <run dir>`,
];

runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  const rest = args.slice(1);
  if (operation === "need") return opNeed(rest);
  if (operation === "launch") return opLaunch(rest);
  if (operation === "reply") return opReply(rest);
  if (operation === "copy-edited") return opCopyEdited(rest);
  throw new UsageError(`unknown operation: ${operation}`);
});
