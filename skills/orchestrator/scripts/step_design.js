// step_design.js -- the step-design child of the orchestrator: the prompt and
// native call that launch it, and what its reply may become. The child decides
// the steps of a run with read tools only; it is a planning delegation, not a
// turn, and the ledger does not hold it.
//
//   node step_design.js launch --run <run dir> --harness pi|cc <document> <situation>
//        --resolved-model <model id>
//        (--expected-resolution <ref> for pi | --model sonnet|opus|haiku|fable for cc)
//        [--workflow-spec <file>] [--context <file>]... [--retry <reason>]
//   node step_design.js reply --run <run dir> (--pi-session <child session.jsonl> | [--cc-root <dir>])
//   node step_design.js copy-edited --from <earlier run>/steps.md --run <run dir>
//
//   <document>   --document <file> --heading-line <n>  |  --next-steps <task file>
//   <situation>  exactly one of: --plan (the words that started the run carry
//                --plan), --decision <file> (a plan made again after an answer
//                changed the remaining steps), --draft (a follow-up drafted
//                from the workflow; the document is <run dir>/request.md),
//                --revision (the user asked in words to change the steps),
//                --continue <file> (a plan that continues an earlier run whose
//                document changed since it was planned; the file is that run's
//                remaining.md)
//
// launch writes <run dir>/step-design-<n>.json (attempt n = 1, or 2 with
// --retry; never a third) and prints the native call arguments it holds:
// Pi `subagent` with agentScope user, contextMode inherit and nested false,
// Claude Code `Agent` in the background. The deadline is fixed. The launch
// again repeats the first launch's document, situation, decision file,
// remaining-work file and workflow spec (--context may differ), and is refused unless the first
// launch's reply was read and its child's tools passed the check.
//
// reply reads the last launch's child record. It first checks the tools the
// host gave the child (Pi: toolsAdded of the record's system messages; Claude
// Code: shape.tools of its api-request-shape entries) and takes no reply from
// a child that held anything but read tools or whose tools cannot be read:
// it writes <run dir>/step-design-<n>-reply.md as a refusal record (the
// header, a `tools: refused, <reason>` line, no reply), so the reply is not
// read again and the child is not launched again.
// On Claude Code the server-side `advisor` the host adds whatever the agent's
// allowlist says is taken as well: it consults another model and can run,
// delegate or write nothing on this machine.
// Otherwise it writes <run dir>/step-design-<n>-reply.md with the reply,
// reads the one block that ends the reply, and writes steps.md (the steps
// block) or split-reasons.md (the document-list block for a list of two or
// more lines; a document with no numbered list needs the steps block). A file
// an earlier attempt of this run wrote is replaced only while it still holds
// what that attempt gave, and every such file is checked before any is
// removed. It prints one `step-design:` line for the run index on every
// outcome after the record is read.
//
// copy-edited copies a steps.md the user edited into a new run directory.
//
// Exit 0 done. Exit 1 refused: the message says `not taken, launch again`,
// `not taken, stop needs-human` or `not taken, stop blocked` for a reply or a
// launch again, or why nothing was written. Exit 64 usage. Exit 70 internal.
//
// Node's standard library only.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");
const { piReply, ccReply, piTools, ccTools } = require("./child_record");
const { delegationTranscripts } = require("./cc_transcripts");
const { extractDocument, extractTaskflow } = require("./task_sources");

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
const TOOLS_REFUSED = "tools: refused, ";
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

function situationOf(flags) {
  const named = ["plan", "decision", "draft", "revision", "continue"].filter((name) => flags[name] !== undefined);
  if (named.length !== 1) throw new UsageError("give exactly one of --plan, --decision, --draft, --revision and --continue");
  return named[0];
}

function countOf(document) {
  const found = itemsOf(document);
  if (found.items.length === 0 && !found.bulleted) throw new Refusal("the document's section holds no text");
  return found.items.length;
}

const SITUATION_FLAGS = ["plan", "draft", "revision"];

function launches(run) {
  return fs.readdirSync(run).map((name) => LAUNCH_RE.exec(name)).filter(Boolean).map((match) => Number(match[1])).sort((a, b) => a - b);
}

// The first input the launch again does not repeat from the launch before
// it, as [name, then, now], or null when it repeats them all.
function changedInput(earlier, now) {
  const shown = (file) => (typeof file === "string" ? slash(file) : "none");
  const sameFile = (a, b) => (typeof a === "string" && typeof b === "string" ? util.samePath(a, b) : (a ?? null) === (b ?? null));
  const was = earlier.document;
  const is = now.document;
  if (was.kind !== is.kind || !sameFile(was.file, is.file)) {
    return ["document", `${was.kind} ${shown(was.file)}`, `${is.kind} ${shown(is.file)}`];
  }
  if (is.kind === "document" && was.heading_line !== is.heading_line) return ["heading line", was.heading_line, is.heading_line];
  if (earlier.situation !== now.situation) return ["situation", earlier.situation, now.situation];
  if (!sameFile(earlier.decision, now.decision)) return ["decision file", shown(earlier.decision), shown(now.decision)];
  if (!sameFile(earlier.remaining, now.remaining)) return ["remaining-work file", shown(earlier.remaining), shown(now.remaining)];
  if (!sameFile(earlier.workflow_spec, now.spec)) return ["workflow spec", shown(earlier.workflow_spec), shown(now.spec)];
  return null;
}

// What step-design-<n>-reply.md holds. exists is false when it was never
// written; refused is true when it is not a reply read after the tool check
// passed (a tool refusal record, or a file this helper does not write).
function replyRecordOf(run, attempt) {
  const file = path.join(run, `step-design-${attempt}-reply.md`);
  if (!fs.existsSync(file)) return { exists: false, refused: false, state: null, text: null };
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch {
    return { exists: true, refused: true, state: null, text: null };
  }
  const at = text.indexOf(`${MARKER}\n`);
  const head = at === -1 ? text : text.slice(0, at);
  if (at === -1 || head.split("\n").some((line) => line.startsWith(TOOLS_REFUSED))) {
    return { exists: true, refused: true, state: null, text: null };
  }
  const state = /^reply: (complete|cut|none)$/m.exec(head);
  return { exists: true, refused: false, state: state === null ? null : state[1], text: text.slice(at + MARKER.length + 1) };
}

function readMode(name) {
  return fs.readFileSync(path.join(__dirname, "..", "modes", `${name}.md`), "utf8").replace(/\r\n/g, "\n").replace(/\n$/, "");
}

function promptOf({ document, request, situation, decision, remaining, spec, contexts, retry }) {
  const fragments = require("./prompt_fragments.json");
  const fill = (text, values) => Object.entries(values).reduce((out, [key, value]) => out.replaceAll(key, () => value), text);
  const where = document.kind === "taskflow-next-steps" ? "the Next Steps section of the task file"
    : document.heading_line === 0 ? "the whole file" : `the section under the heading on line ${document.heading_line}`;
  const inputs = ["Inputs, read by path:", `- the document: ${slash(document.file)} (${where})`,
    `- the user's words that started this run: ${slash(request)}`];
  if (decision !== null) inputs.push(`- the answer: ${slash(decision)}`);
  if (remaining !== null) inputs.push(`- the remaining work of the run this plan continues: ${slash(remaining)}`);
  if (spec !== null) inputs.push(`- the workflow spec: ${slash(spec)}`);
  for (const file of contexts) inputs.push(`- also: ${slash(file)}`);
  inputs.push("You may also read the files the work is about, as far as deciding the steps needs.");
  const pieces = [readMode("_meta"), "mode: plan", readMode("plan"), readMode("_common"), fragments.stepDesignTask, fragments.stepDesignStep, inputs.join("\n")];
  if (situation === "decision") pieces.push(fill(fragments.stepDesignChange, { "<decision path>": slash(decision) }));
  if (situation === "draft") pieces.push(fragments.stepDesignDraft);
  if (situation === "continue") pieces.push(fill(fragments.stepDesignContinue, { "<remaining path>": slash(remaining) }));
  pieces.push(fill(fragments.stepDesignCriteria, { "<request path>": slash(request) }), fragments.stepDesignSteps);
  if (spec !== null) pieces.push(fill(fragments.stepDesignWorkflow, { "<workflow spec path>": slash(spec) }));
  if (retry !== null) pieces.push(fill(fragments.stepDesignRetry, { "<reason>": retry }));
  pieces.push(fragments.stepDesignReply);
  return pieces.join("\n\n");
}

function opLaunch(args) {
  const flags = parse(args, ["run", "harness", "document", "heading-line", "next-steps", "decision", "continue", "workflow-spec",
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
  const remaining = flags.continue === undefined ? null : existingFile(flags, "continue");
  const spec = flags["workflow-spec"] === undefined ? null : existingFile(flags, "workflow-spec");
  const contexts = (flags.context || []).map((value) => existingFile({ context: value }, "context"));
  const request = path.join(run, REQUEST_FILE);
  if (!isFile(request)) throw new Refusal(`${REQUEST_FILE} is missing from the run directory: copy the user's words into it first`);
  const document = documentOf(flags, run);
  const done = launches(run);
  const attempt = done.length + 1;
  if (attempt > MAX_ATTEMPTS) throw new Refusal(`not taken, stop needs-human: the step-design child of this run was launched ${done.length} times already`);
  const retry = flags.retry === undefined ? null : flags.retry;
  if (attempt === 1 && retry !== null) throw new UsageError("--retry goes with the second launch only");
  if (attempt > 1 && (retry === null || retry.trim() === "" || /[\r\n]/.test(retry))) {
    throw new UsageError("the second launch needs --retry with the one-line reason the first was not taken");
  }
  if (attempt > 1) {
    const earlier = attempt - 1;
    const earlierLaunch = util.readJson(path.join(run, `step-design-${earlier}.json`));
    if (earlierLaunch === null || earlierLaunch.record !== "step-design-launch" || earlierLaunch.document === null
      || typeof earlierLaunch.document !== "object") {
      throw new Refusal(`step-design-${earlier}.json is not a launch record`);
    }
    const changed = changedInput(earlierLaunch, { document, situation, decision, remaining, spec });
    if (changed !== null) {
      throw new UsageError(`the launch again must repeat launch ${earlier}'s document, situation, decision file, remaining-work file and workflow spec: `
        + `its ${changed[0]} differs (launch ${earlier}: ${changed[1]}; now: ${changed[2]})`);
    }
    const earlierReply = replyRecordOf(run, earlier);
    if (!earlierReply.exists) throw new Refusal(`not taken, stop blocked: the reply of launch ${earlier} was never read, so the tools its child held were never checked`);
    if (earlierReply.refused) throw new Refusal(`not taken, stop blocked: the tools of launch ${earlier}'s child did not pass the check, so the step-design child is not launched again`);
  }
  const items = countOf(document);
  const prompt = promptOf({ document, request, situation, decision, remaining, spec, contexts, retry });
  const description = `step design ${attempt} ${path.basename(run)}`;
  const call = harness === "pi"
    ? { agent: AGENT, agentScope: "user", task: prompt, contextMode: "inherit", nested: false, expectedResolution: flags["expected-resolution"], timeout: DEADLINE_SECONDS }
    : { description, prompt, subagent_type: AGENT, model: flags.model, run_in_background: true };
  const record = {
    record: "step-design-launch", attempt, harness, agent: AGENT, resolved_model: resolved, deadline: DEADLINE_SECONDS,
    document, items, situation, decision, remaining, workflow_spec: spec, contexts, call,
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
    const record = replyRecordOf(run, earlier);
    if (launch === null || !record.exists || record.refused || record.state !== "complete") continue;
    const block = blockOf(record.text);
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
    const reason = tools === null ? "the child's record shows no list of its tools" : `the child held tools other than read tools (${extra.join(", ")})`;
    try {
      fs.writeFileSync(replyFile, `source: ${slash(source)}\nreply: -\n${TOOLS_REFUSED}${reason}\n`, { encoding: "utf8", flag: "wx" });
    } catch (error) {
      throw new Refusal(`cannot create ${replyFile} (${(error && error.code) || "IO"})`);
    }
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
    if (launch.situation === "continue") refuse("a continuing plan needs the steps block, not the document list");
    if (launch.items === 0) refuse("the document has no numbered list to take as written, so the steps block is needed");
    if (launch.items <= 1 && block.body !== "") refuse("a list of one numbered line has no boundary to give a reason for");
  }
  const written = writtenOf(block, launch.items);
  const previous = earlierResults(run, attempt);
  const replaced = [];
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
    replaced.push(file);
  }
  for (const file of replaced) fs.rmSync(file);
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
  `usage: node ${SCRIPT}.js launch --run <run dir> --harness pi|cc (--document <file> --heading-line <n> | --next-steps <task file>) (--plan | --decision <file> | --draft | --revision | --continue <file>) --resolved-model <id> (--expected-resolution <ref> | --model sonnet|opus|haiku|fable) [--workflow-spec <file>] [--context <file>]... [--retry <reason>]`,
  `       node ${SCRIPT}.js reply --run <run dir> (--pi-session <child session.jsonl> | [--cc-root <dir>])`,
  `       node ${SCRIPT}.js copy-edited --from <earlier run>/steps.md --run <run dir>`,
];

runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  const rest = args.slice(1);
  if (operation === "launch") return opLaunch(rest);
  if (operation === "reply") return opReply(rest);
  if (operation === "copy-edited") return opCopyEdited(rest);
  throw new UsageError(`unknown operation: ${operation}`);
});
