// reader.js -- the reader child of the orchestrator: the prompt and native call
// that launch it, the check of the child's tools and of its quotes, and what
// its answer may become. The reader reads one deliverable and answers a
// question about it with quotes; it extracts, and neither accepts nor
// approves. It is not a turn, and the ledger does not hold it.
//
//   node reader.js prepare --run <run dir> --file <file> --question <file>
//   node reader.js launch  --run <run dir> --file <file> --harness pi|cc --resolved-model <model id>
//        (--expected-resolution <ref> for pi | --model sonnet|opus|haiku|fable for cc)
//        (--id <id> --kind gate|ask [--status <status>] | [--id <id>] --question <file>)
//        [--retry <reason>]
//   node reader.js skip    --run <run dir> --id <id> --reason <reason>
//   node reader.js reply   --run <run dir> --id <id> (--pi-session <child session.jsonl> | [--cc-root <dir>])
//
// Module: readerRequest(run, id, file, kind, status) is null when the file is
// missing, empty or unreadable (or an argument is not usable), else the
// request { id, file, kind, status, effort, deadline, bytes, question };
// kind is `gate` or `ask`, and an `ask` needs the status the child stopped
// with. readerResult(run, id) is null until the reader ended, then a Markdown
// string safe to put into a message: the checked answer, or why there is none.
// readerSummary(run, id) is null until then too, then one such line: for an
// answer, its counts and the path of its file, never its words; else why
// there is none. This file requires nothing of the state or operation scripts.
//
// prepare prints the request of a person's question (id user-<n>). launch
// builds the call, records it in <run dir>/read-<id>.json (the launch again,
// after a reply that was not taken, in read-<id>.retry.json; never a third)
// and prints the native call arguments: Pi `subagent` with agentScope user,
// contextMode none and nested false, Claude Code `Agent` in the background.
// A launch for a question with no --id picks the id and says it on stderr.
// The effort (always pro) and the deadline are fixed here; the model is
// resolved by the caller.
//
// reply first checks that the record is this launch's child's, then the tools
// the host gave the child (Pi: toolsAdded of the record's system messages;
// Claude Code: shape.tools of its api-request-shape entries). A child that
// held anything but read tools, or whose tools cannot be read, ends the
// reader as blocked and its answer is never used. Otherwise the answer is
// read as lines of these forms, checked against the file with its line
// breaks as LF:
//
//   Claim: <one sentence>
//   Quote <first>-<last>: <JSON string>      (one or more after each claim)
//   Not written: <item>                      (unchecked: never proof of absence)
//
// Any other line is ignored and counted. A quote is the JSON string, or the
// text after `: ` as written when it is none. The code finds where it is:
// inside the lines the child named, else at its one place in the file; a
// quote found nowhere, or at more than one place outside those lines, is
// dropped, and a claim left with no quote is dropped and counted. An answer
// with at least one item left is written as <run dir>/read-<id>-answer.md,
// with the counts at its top and in the reply record; one with none, or
// longer than the limit, asks for one more launch (exit 1), and a second
// failure ends the reader as failed. A reader that ended (answered, failed,
// skipped, blocked) is never launched again, and reply prints the same ending
// again: for a gate or an ask the one line of readerSummary, for a person's
// question the whole answer.
//
// skip ends a reader that must not run (its model did not resolve, its child
// never started) in <run dir>/read-<id>.result.json.
//
// Exit 0 done. Exit 1 refused: `not taken, launch again` for a reply, `not
// taken, stop blocked`, `not taken, stop needs-human` for a launch past the
// second, or why nothing was written. Exit 64 usage. Exit 70 internal.
//
// Node's standard library only.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");
const { toolVerdict } = require("./read_tools");

const { Refusal, UsageError, runCli } = util;

const SCRIPT = "reader";
const AGENT = "orchestrator-reader";
const DEADLINE_SECONDS = 300;
const EFFORT = "pro";
const MAX_FILE_BYTES = 4 * 1024 * 1024;
const MAX_QUESTION_CHARS = 4096;
const MAX_CLAIM_CHARS = 600;
const MAX_ITEM_CHARS = 300;
const MAX_CLAIMS = 40;
const MAX_ANSWER_CHARS = 65536;
const MAX_REASON_CHARS = 400;
const MAX_ATTEMPTS = 2;
const CC_MODELS = ["sonnet", "opus", "haiku", "fable"];
const ID_RE = /^(?:[A-Za-z0-9][A-Za-z0-9_-]{0,63}|ask-[0-9]{2,}[a-z]*#[1-9][0-9]*)$/;
const STATUS_RE = /^[a-z][a-z0-9-]{0,39}$/;
const KINDS = ["gate", "ask"];
const USER_ID_RE = /^read-user-([0-9]+)[.-]/;
const QUOTE_RE = /^Quote(?: ([1-9][0-9]{0,8})(?:-([1-9][0-9]{0,8}))?)?: (.*)$/;
const CLAIM_PREFIX = "Claim:";
const NOT_WRITTEN_PREFIX = "Not written:";
const LINE_BREAKS = /[\u0000-\u0008\u000b-\u001f\u007f]/;
const PATH_CONTROLS = /[\u0000-\u001f\u007f]/;
const DOT_SEGMENT = /(?:^|[/\\])\.{1,2}(?:[/\\]|$)/;
const RETRY_SENTENCE = "Your previous answer was not taken: <reason>. Answer again with that corrected, in the same line format.";
const UNVERIFIED_LABEL = "Not written (unverified; the reader did not find it, and the file may still say it):";
const ENDED_STATES = ["failed", "skipped", "blocked"];

const slash = (file) => file.split(path.sep).join("/");
const fragments = () => require("./prompt_fragments.json");

function recordFile(run, id, what) {
  const names = {
    launch: `read-${id}.json`,
    retry: `read-${id}.retry.json`,
    answer: `read-${id}-answer.md`,
    result: `read-${id}.result.json`,
    reply1: `read-${id}.reply-1.json`,
    reply2: `read-${id}.reply-2.json`,
  };
  return path.join(run, names[what]);
}

function parse(args, valued) {
  const flags = {};
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (!arg.startsWith("--")) throw new UsageError(`unexpected argument: ${arg}`);
    const name = arg.slice(2);
    if (!valued.includes(name)) throw new UsageError(`unknown argument: ${arg}`);
    if (index + 1 >= args.length) throw new UsageError(`${arg} needs a value`);
    index += 1;
    if (flags[name] !== undefined) throw new UsageError(`${arg} given twice`);
    flags[name] = args[index];
  }
  return flags;
}

function checkedPath(flags, name) {
  const value = flags[name];
  if (value === undefined || value === "") throw new UsageError(`--${name} is required`);
  if (!path.isAbsolute(value)) throw new UsageError(`--${name} must be an absolute path: ${value}`);
  if (PATH_CONTROLS.test(value) || DOT_SEGMENT.test(value)) {
    throw new UsageError(`--${name} must be a concrete path without dot segments or line breaks`);
  }
  return util.absolutePath(value);
}

function isDirectory(dir) {
  try {
    return fs.statSync(dir).isDirectory();
  } catch {
    return false;
  }
}

function runDirOf(flags) {
  const run = checkedPath(flags, "run");
  if (!isDirectory(run)) throw new Refusal(`no run directory at ${run}`);
  return run;
}

function idOf(flags) {
  const id = flags.id;
  if (typeof id !== "string" || !ID_RE.test(id)) {
    throw new UsageError("--id must be ask-<attempt> or 1 to 64 letters, digits, `_` or `-`, starting with a letter or digit");
  }
  return id;
}

function oneLine(value, name) {
  if (typeof value !== "string" || value.trim() === "" || value.length > MAX_REASON_CHARS || PATH_CONTROLS.test(value)) {
    throw new UsageError(`--${name} must be one non-empty line of at most ${MAX_REASON_CHARS} characters`);
  }
  return value;
}

// { file, text, bytes, sha256 }, or { problem } naming why the file is no
// text a reader can quote.
function inspectFile(file) {
  let bytes;
  try {
    if (!fs.statSync(file).isFile()) return { problem: "unreadable" };
    if (fs.statSync(file).size > MAX_FILE_BYTES) return { problem: "unreadable" };
    bytes = fs.readFileSync(file);
  } catch {
    return { problem: "unreadable" };
  }
  if (bytes.includes(0)) return { problem: "unreadable" };
  let text;
  try {
    text = new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch {
    return { problem: "unreadable" };
  }
  if (text.trim() === "") return { problem: "empty" };
  return { file: slash(file), text, bytes: bytes.length, sha256: util.sha256Of(bytes) };
}

function fileProblem(file, found) {
  return found.problem === "empty" ? "--file holds no text" : `--file names no readable text file: ${slash(file)}`;
}

function questionOf(kind, status) {
  const held = fragments();
  if (kind === "gate") return held.readerGate;
  return held.readerAsk.replaceAll("<status>", () => status);
}

function requestOf(id, found, kind, status, question) {
  return {
    id, file: found.file, kind, status, effort: EFFORT, deadline: DEADLINE_SECONDS, bytes: found.bytes, question,
  };
}

function readerRequest(run, id, file, kind, status) {
  try {
    if (typeof run !== "string" || !isDirectory(run)) return null;
    if (typeof id !== "string" || !ID_RE.test(id)) return null;
    if (typeof file !== "string" || file === "" || PATH_CONTROLS.test(file) || DOT_SEGMENT.test(file)) return null;
    if (!KINDS.includes(kind)) return null;
    if (kind === "ask" && !(typeof status === "string" && STATUS_RE.test(status))) return null;
    const found = inspectFile(path.isAbsolute(file) ? util.absolutePath(file) : path.resolve(run, file));
    if (found.problem !== undefined) return null;
    const shown = kind === "ask" ? status : null;
    return requestOf(id, found, kind, shown, questionOf(kind, shown));
  } catch {
    return null;
  }
}

// Markdown that carries no markup of its own: the answer is a model's words.
const escapeMarkdown = (text) => text.replace(/[\\`*_[\]<>|]/g, "\\$&");

function longestRun(text, mark) {
  let longest = 0;
  for (const found of text.match(new RegExp(`${mark}+`, "g")) || []) longest = Math.max(longest, found.length);
  return longest;
}

function codeSpan(text) {
  const run = longestRun(text, "`");
  const mark = "`".repeat(run + 1);
  return run === 0 ? `${mark}${text}${mark}` : `${mark} ${text} ${mark}`;
}

const sentence = (text) => (text.endsWith(".") ? text : `${text}.`);

function endedText(state, reason, file) {
  const where = typeof file === "string" && file !== "" ? ` Deliverable: ${codeSpan(file)}.` : "";
  if (state === "skipped") return `The reader was skipped: ${escapeMarkdown(sentence(reason))}${where}`;
  if (state === "blocked") return `The reader's child was not trusted and its answer was not used: ${escapeMarkdown(sentence(reason))}${where}`;
  return `The deliverable could not be read through a checked answer (the check failed twice): ${escapeMarkdown(sentence(reason))}${where}`;
}

// null while the reader has not ended, else { state, reason, text }. A record
// that cannot be read is an ending too (state `damaged`): the reader is never
// launched again over it.
function endingOf(run, id) {
  const answer = recordFile(run, id, "answer");
  if (fs.existsSync(answer)) {
    let text = "";
    try {
      text = fs.readFileSync(answer, "utf8");
    } catch {
      text = "";
    }
    if (text.trim() === "") return { state: "damaged", reason: "the answer record could not be read", text: "The reader's answer record could not be read." };
    return { state: "answered", reason: "", text };
  }
  const result = recordFile(run, id, "result");
  if (fs.existsSync(result)) {
    const held = util.readJson(result);
    if (held === null || held.record !== "reader-result" || !ENDED_STATES.includes(held.state) || typeof held.reason !== "string" || held.reason === "") {
      return { state: "damaged", reason: "the result record could not be read", text: "The reader's result record could not be read." };
    }
    return { state: held.state, reason: held.reason, text: endedText(held.state, held.reason, held.file) };
  }
  return null;
}

function readerResult(run, id) {
  try {
    if (typeof run !== "string" || typeof id !== "string" || !ID_RE.test(id)) return null;
    const ending = endingOf(run, id);
    return ending === null ? null : ending.text;
  } catch {
    return null;
  }
}

const COUNT_NAMES = ["claims", "not_written", "dropped"];

// The counts the answered reply recorded, or null (an answer written before
// replies held counts, or a record that cannot be read).
function answeredCounts(run, id) {
  for (const what of ["reply2", "reply1"]) {
    const held = util.readJson(recordFile(run, id, what));
    if (held === null || held.state !== "answered") continue;
    const counts = held.counts;
    if (counts === null || typeof counts !== "object") return null;
    return COUNT_NAMES.every((name) => Number.isInteger(counts[name]) && counts[name] >= 0) ? counts : null;
  }
  return null;
}

const counted = (n, one, many) => `${n} ${n === 1 ? one : many}`;

function summaryOf(run, id, ending) {
  if (ending.state !== "answered") return ending.text;
  const where = codeSpan(slash(recordFile(run, id, "answer")));
  const counts = answeredCounts(run, id);
  const what = counts === null
    ? "A read-only reader child extracted from the deliverable"
    : `A read-only reader child extracted from the deliverable ${counted(counts.claims, "claim", "claims")} with checked quotes and ${counted(counts.not_written, "item", "items")} it did not find, and the check dropped ${counted(counts.dropped, "claim", "claims")}`;
  return `${what}; its answer is in ${where}. It is an extract, not a judgment: nothing in it approves or accepts the work.`;
}

function readerSummary(run, id) {
  try {
    if (typeof run !== "string" || typeof id !== "string" || !ID_RE.test(id)) return null;
    const ending = endingOf(run, id);
    return ending === null ? null : summaryOf(run, id, ending);
  } catch {
    return null;
  }
}

function writeOnce(file, content) {
  try {
    fs.writeFileSync(file, content, { encoding: "utf8", flag: "wx" });
  } catch (error) {
    throw new Refusal(`cannot create ${file} (${(error && error.code) || "IO"})`);
  }
}

function writeResult(run, id, state, reason, file, attempts) {
  const held = { record: "reader-result", id, state, reason, file: file === undefined ? null : file, attempts };
  writeOnce(recordFile(run, id, "result"), `${JSON.stringify(held)}\n`);
}

function readLaunch(run, id, what) {
  const file = recordFile(run, id, what);
  if (!fs.existsSync(file)) return null;
  const held = util.readJson(file);
  if (held === null || held.record !== "reader-launch" || !["pi", "cc"].includes(held.harness) || typeof held.call !== "object" || held.call === null) {
    throw new Refusal(`${path.basename(file)} is not a launch record`);
  }
  return held;
}

function nextUserId(run) {
  let highest = 0;
  for (const name of fs.readdirSync(run)) {
    const found = USER_ID_RE.exec(name);
    if (found !== null) highest = Math.max(highest, Number(found[1]));
  }
  return `user-${highest + 1}`;
}

function questionFromFile(flags) {
  const file = checkedPath(flags, "question");
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch {
    throw new Refusal(`--question names no readable file: ${slash(file)}`);
  }
  const question = text.replace(/\r\n/g, "\n").trim();
  if (question === "") throw new Refusal("the question file holds no text");
  if (question.length > MAX_QUESTION_CHARS || question.includes("\u0000")) {
    throw new Refusal(`the question file is longer than ${MAX_QUESTION_CHARS} characters or not text`);
  }
  return question;
}

function inspected(flags) {
  const file = checkedPath(flags, "file");
  const found = inspectFile(file);
  if (found.problem !== undefined) throw new Refusal(fileProblem(file, found));
  return found;
}

function opPrepare(args) {
  const flags = parse(args, ["run", "file", "question"]);
  const run = runDirOf(flags);
  if (flags.question === undefined) throw new UsageError("--question is required");
  const found = inspected(flags);
  const question = questionFromFile(flags);
  process.stdout.write(`${JSON.stringify(requestOf(nextUserId(run), found, "question", null, question))}\n`);
  return 0;
}

function promptOf(found, question, retry) {
  const template = fragments().reader;
  const values = { "<file>": found.file, "<question>": question };
  const prompt = template.replace(/<file>|<question>/g, (placeholder) => values[placeholder]);
  if (retry === null) return prompt;
  return `${prompt}\n\n${RETRY_SENTENCE.replace("<reason>", () => retry)}`;
}

function changedInput(earlier, now) {
  if (!util.samePath(earlier.file, now.file)) return ["file", earlier.file, now.file];
  if (earlier.kind !== now.kind) return ["kind", earlier.kind, now.kind];
  if ((earlier.status ?? null) !== (now.status ?? null)) return ["status", earlier.status ?? "none", now.status ?? "none"];
  if (earlier.question !== now.question) return ["question", "its text", "another text"];
  return null;
}

function endedRefusal(id, ending) {
  return new Refusal(`not taken, stop: the reader ${id} already ended as ${ending.state}`);
}

function opLaunch(args) {
  const flags = parse(args, ["run", "id", "file", "kind", "status", "question", "harness", "resolved-model", "expected-resolution", "model", "retry"]);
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
  if (resolved === undefined || resolved.trim() === "" || PATH_CONTROLS.test(resolved)) throw new UsageError("--resolved-model must be one non-empty line");
  if (flags["expected-resolution"] !== undefined && (flags["expected-resolution"].trim() === "" || PATH_CONTROLS.test(flags["expected-resolution"]))) {
    throw new UsageError("--expected-resolution must be one non-empty line");
  }
  const given = ["kind", "question"].filter((name) => flags[name] !== undefined);
  if (given.length !== 1) throw new UsageError("give exactly one of --kind and --question");
  let kind = "question";
  let status = null;
  if (flags.kind !== undefined) {
    if (flags.id === undefined) throw new UsageError("--kind needs --id");
    if (!KINDS.includes(flags.kind)) throw new UsageError("--kind must be gate or ask");
    kind = flags.kind;
    if (kind === "ask") {
      if (flags.status === undefined) throw new UsageError("--kind ask needs --status");
      if (!STATUS_RE.test(flags.status)) throw new UsageError("--status must be lowercase letters, digits and `-`, at most 40 characters, starting with a letter");
      status = flags.status;
    } else if (flags.status !== undefined) {
      throw new UsageError("--status goes with --kind ask");
    }
  } else if (flags.status !== undefined) {
    throw new UsageError("--status goes with --kind ask");
  }
  const found = inspected(flags);
  const question = kind === "question" ? questionFromFile(flags) : questionOf(kind, status);
  const chosen = flags.id === undefined;
  const id = chosen ? nextUserId(run) : idOf(flags);
  const retry = flags.retry === undefined ? null : oneLine(flags.retry, "retry");
  const ending = endingOf(run, id);
  if (ending !== null) throw endedRefusal(id, ending);
  const first = readLaunch(run, id, "launch");
  let attempt = 1;
  if (first === null) {
    if (retry !== null) throw new UsageError("--retry goes with the second launch only");
  } else {
    if (fs.existsSync(recordFile(run, id, "retry"))) {
      throw new Refusal(`not taken, stop needs-human: the reader ${id} was launched twice already`);
    }
    attempt = 2;
    if (retry === null) throw new UsageError("the second launch needs --retry with the one-line reason the first was not taken");
    const changed = changedInput(first, { file: found.file, kind, status, question });
    if (changed !== null) {
      throw new UsageError(`the launch again must repeat launch 1's file, kind, status and question: its ${changed[0]} differs (launch 1: ${changed[1]}; now: ${changed[2]})`);
    }
    const earlier = util.readJson(recordFile(run, id, "reply1"));
    if (earlier === null) {
      throw new Refusal("not taken, stop blocked: the reply of launch 1 was never read, so the tools its child held were never checked");
    }
    if (earlier.state !== "retry") {
      throw new Refusal("not taken, stop blocked: the reply of launch 1 did not ask for another launch");
    }
  }
  const prompt = promptOf(found, question, retry);
  const description = `reader ${id} ${attempt} ${path.basename(run)}`;
  const call = harness === "pi"
    ? { agent: AGENT, agentScope: "user", task: prompt, contextMode: "none", nested: false, expectedResolution: flags["expected-resolution"], timeout: DEADLINE_SECONDS }
    : { description, prompt, subagent_type: AGENT, model: flags.model, run_in_background: true };
  const record = {
    record: "reader-launch", id, attempt, harness, agent: AGENT, resolved_model: resolved, effort: EFFORT, deadline: DEADLINE_SECONDS,
    kind, status, file: found.file, bytes: found.bytes, sha256: found.sha256, question, retry, call,
  };
  writeOnce(recordFile(run, id, attempt === 1 ? "launch" : "retry"), `${JSON.stringify(record)}\n`);
  if (chosen) process.stderr.write(`${SCRIPT}: id=${id}\n`);
  process.stdout.write(`${JSON.stringify(call)}\n`);
  return 0;
}

function opSkip(args) {
  const flags = parse(args, ["run", "id", "reason"]);
  const run = runDirOf(flags);
  const id = idOf(flags);
  const reason = oneLine(flags.reason, "reason");
  const ending = endingOf(run, id);
  if (ending !== null) throw endedRefusal(id, ending);
  const launch = readLaunch(run, id, "launch");
  writeResult(run, id, "skipped", reason, launch === null ? null : launch.file, 0);
  return printEndingOf(run, id, endingOf(run, id));
}

function lineText(text) {
  return text.endsWith("\n") ? text : `${text}\n`;
}

// A gate or an ask prints the one line a person is shown; a person's question
// prints the whole answer.
function printEndingOf(run, id, ending) {
  const head = `OK ${SCRIPT} id=${id} state=${ending.state}\n\n`;
  let kind = null;
  try {
    const launch = readLaunch(run, id, "launch");
    kind = launch === null ? null : launch.kind;
  } catch {
    kind = null;
  }
  const text = KINDS.includes(kind) ? summaryOf(run, id, ending) : ending.text;
  process.stdout.write(`${head}${lineText(text)}`);
  return 0;
}

function fileLinesOf(text) {
  const lines = text.replace(/\r\n/g, "\n").split("\n");
  if (lines.length > 0 && lines[lines.length - 1] === "") lines.pop();
  return lines;
}

function quoteTextOf(raw) {
  try {
    const parsed = JSON.parse(raw);
    if (typeof parsed === "string") return parsed;
  } catch {
    // not JSON: the text after `: ` is the quote as written
  }
  return raw.length >= 2 && raw.startsWith("\"") && raw.endsWith("\"") ? raw.slice(1, -1) : raw;
}

function occurrences(text, quote) {
  const found = [];
  for (let at = text.indexOf(quote); at >= 0 && found.length < 2; at = text.indexOf(quote, at + 1)) found.push(at);
  return found;
}

const newlinesIn = (text) => (text.match(/\n/g) || []).length;

// The lines a quote is at, or null: inside the lines the child named if it is
// there, else its one place in the whole file. The numbers come from where it
// was found, never from what the child wrote.
function locateQuote(fileLines, first, last, quote) {
  if (first >= 1 && first <= last && last <= fileLines.length) {
    const range = fileLines.slice(first - 1, last).join("\n");
    const at = range.indexOf(quote);
    if (at >= 0) {
      const start = first + newlinesIn(range.slice(0, at));
      return { first: start, last: start + newlinesIn(quote) };
    }
  }
  const whole = fileLines.join("\n");
  const found = occurrences(whole, quote);
  if (found.length !== 1) return null;
  const start = 1 + newlinesIn(whole.slice(0, found[0]));
  return { first: start, last: start + newlinesIn(quote) };
}

// { items, dropped, ignored } when at least one item stands, else { reason }.
// A line that is no Claim, Quote or Not written line, a quote with no claim
// before it and an unusable Not written line are ignored and counted; a quote
// that is not in the file is dropped; a claim left with no quote, or that is
// unusable or past the 40th, is dropped and counted. A reason names no word of
// the answer: it goes into a command line.
function checkAnswer(raw, fileText) {
  const answer = raw.replace(/\r\n/g, "\n");
  if (answer.length > MAX_ANSWER_CHARS) return { reason: `The answer is longer than ${MAX_ANSWER_CHARS} characters` };
  const fileLines = fileLinesOf(fileText);
  const items = [];
  let claim = null;
  let dropped = 0;
  let ignored = 0;
  let kept = 0;
  const close = () => {
    if (claim === null) return;
    if (claim.drop || claim.quotes.length === 0) dropped += 1;
    else {
      kept += 1;
      items.push(claim);
    }
    claim = null;
  };
  for (const rawLine of answer.split("\n")) {
    const line = rawLine.replace(/\s+$/, "");
    if (line === "") continue;
    if (line.startsWith(CLAIM_PREFIX)) {
      close();
      const text = line.slice(CLAIM_PREFIX.length).trim();
      const unusable = text === "" || text.length > MAX_CLAIM_CHARS || LINE_BREAKS.test(text);
      claim = { type: "claim", text, quotes: [], drop: unusable || kept >= MAX_CLAIMS };
      continue;
    }
    if (line.startsWith(NOT_WRITTEN_PREFIX)) {
      close();
      const text = line.slice(NOT_WRITTEN_PREFIX.length).trim();
      if (text === "" || text.length > MAX_ITEM_CHARS || LINE_BREAKS.test(text)) ignored += 1;
      else items.push({ type: "not-written", text });
      continue;
    }
    const found = QUOTE_RE.exec(line);
    if (found === null || claim === null) {
      ignored += 1;
      continue;
    }
    const quote = quoteTextOf(found[3]);
    if (quote.trim() === "" || LINE_BREAKS.test(quote.replace(/\n/g, "").replace(/\t/g, ""))) continue;
    const first = found[1] === undefined ? 0 : Number(found[1]);
    const at = locateQuote(fileLines, first, found[2] === undefined ? first : Number(found[2]), quote);
    if (at !== null) claim.quotes.push({ ...at, text: quote });
  }
  close();
  if (items.length === 0) {
    return { reason: `No claim with a quote found in the file and no Not written line remain (${dropped} claims dropped, ${ignored} lines ignored)` };
  }
  return { items, dropped, ignored };
}

function countsOf(checked) {
  return {
    claims: checked.items.filter((item) => item.type === "claim").length,
    not_written: checked.items.filter((item) => item.type === "not-written").length,
    dropped: checked.dropped,
    ignored: checked.ignored,
  };
}

function renderAnswer(file, checked) {
  const { items, dropped, ignored } = checked;
  const out = [`Reader answer for ${codeSpan(file)}. Each quote was checked against that file (lines are 1-based).`, ""];
  if (dropped > 0 || ignored > 0) {
    out.push(`The check dropped ${dropped} claims (none of their quotes is in the file, or the claim is empty, too long or past the ${MAX_CLAIMS}th) and ignored ${ignored} lines of the answer that are not in its format.`, "");
  }
  for (const item of items) {
    if (item.type === "not-written") {
      out.push(`**${UNVERIFIED_LABEL}** ${escapeMarkdown(item.text)}`, "");
      continue;
    }
    out.push(`**Claim:** ${escapeMarkdown(item.text)}`, "");
    for (const quote of item.quotes) {
      const fence = "`".repeat(Math.max(3, longestRun(quote.text, "`") + 1));
      out.push(`Quote, lines ${quote.first}-${quote.last}:`, fence, ...quote.text.split("\n"), fence, "");
    }
  }
  return out.join("\n");
}

function existingFileFlag(flags, name) {
  const file = checkedPath(flags, name);
  try {
    if (!fs.statSync(file).isFile()) throw new Error("not a file");
  } catch {
    throw new Refusal(`--${name} names no readable file: ${slash(file)}`);
  }
  return file;
}

const normalized = (text) => text.replace(/\r\n/g, "\n").trim();

function retryMessage(reason) {
  return `not taken, launch again: ${reason}; launch again with the same arguments and --retry "${reason}"`;
}

function opReply(args) {
  const flags = parse(args, ["run", "id", "pi-session", "cc-root"]);
  const run = runDirOf(flags);
  const id = idOf(flags);
  const ending = endingOf(run, id);
  if (ending !== null) {
    if (ending.state === "blocked" || ending.state === "damaged") throw new Refusal(`not taken, stop blocked: ${ending.reason}`);
    return printEndingOf(run, id, ending);
  }
  const retryLaunch = readLaunch(run, id, "retry");
  const launch = retryLaunch !== null ? retryLaunch : readLaunch(run, id, "launch");
  if (launch === null) throw new Refusal(`no reader launch is recorded for ${id}`);
  const attempt = launch.attempt;
  if (launch.harness === "pi") {
    if (flags["cc-root"] !== undefined) throw new UsageError("--cc-root goes with a Claude Code reply");
    if (flags["pi-session"] === undefined) throw new UsageError("a Pi reply needs --pi-session");
  } else if (flags["pi-session"] !== undefined) {
    throw new UsageError("--pi-session goes with a Pi reply");
  }
  const earlier = util.readJson(recordFile(run, id, attempt === 1 ? "reply1" : "reply2"));
  if (earlier !== null && attempt === 1 && earlier.state === "retry" && typeof earlier.reason === "string") {
    throw new Refusal(retryMessage(earlier.reason));
  }
  if (earlier !== null) throw new Refusal(`the reply of launch ${attempt} was already read`);
  const { piReply, ccReply, piTools, ccTools, piPrompt, ccPrompt } = require("./child_record");
  let source;
  if (launch.harness === "pi") {
    source = existingFileFlag(flags, "pi-session");
  } else {
    const root = flags["cc-root"] === undefined ? undefined : checkedPath(flags, "cc-root");
    const found = require("./cc_transcripts").delegationTranscripts(launch.call.description, root);
    if (found.transcripts.length === 0) throw new Refusal(found.reason);
    source = found.transcripts[0];
  }
  const sentPrompt = launch.harness === "pi" ? launch.call.task : launch.call.prompt;
  const childPrompt = launch.harness === "pi" ? piPrompt(source) : ccPrompt(source);
  if (childPrompt === null || !normalized(childPrompt).includes(normalized(sentPrompt))) {
    throw new Refusal(`${slash(source)} is not the record of this launch's child`);
  }
  const replyName = attempt === 1 ? "reply1" : "reply2";
  const verdict = toolVerdict(launch.harness, launch.harness === "pi" ? piTools(source) : ccTools(source));
  if (!verdict.ok) {
    writeResult(run, id, "blocked", verdict.reason, launch.file, attempt);
    writeOnce(recordFile(run, id, replyName), `${JSON.stringify({ record: "reader-reply", attempt, state: "blocked", reason: verdict.reason, source: slash(source) })}\n`);
    throw new Refusal(verdict.unreadable
      ? `not taken, stop blocked: ${verdict.reason}, so a child that may have held more than read tools is not trusted`
      : `not taken, stop blocked: ${verdict.reason}`);
  }
  const reply = launch.harness === "pi" ? piReply(source) : ccReply(source);
  const state = reply === null || reply.empty ? "none" : reply.clean ? "complete" : "cut";
  let reason = null;
  let checked = null;
  if (state !== "complete") {
    reason = state === "cut" ? "the reply is cut off" : "the reply is missing";
  } else {
    const current = inspectFile(launch.file);
    if (current.problem !== undefined) reason = "the file can no longer be read";
    else if (current.sha256 !== launch.sha256) reason = "the file changed since the launch";
    else {
      checked = checkAnswer(reply.text, current.text);
      if (checked.reason !== undefined) reason = checked.reason;
    }
  }
  const replyRecord = (finalState, extra) => `${JSON.stringify({ record: "reader-reply", attempt, state: finalState, source: slash(source), ...extra })}\n`;
  if (reason !== null) {
    if (attempt < MAX_ATTEMPTS) {
      writeOnce(recordFile(run, id, replyName), replyRecord("retry", { reason }));
      throw new Refusal(retryMessage(reason));
    }
    writeResult(run, id, "failed", reason, launch.file, attempt);
    writeOnce(recordFile(run, id, replyName), replyRecord("failed", { reason }));
    return printEndingOf(run, id, endingOf(run, id));
  }
  writeOnce(recordFile(run, id, "answer"), renderAnswer(launch.file, checked));
  writeOnce(recordFile(run, id, replyName), replyRecord("answered", { counts: countsOf(checked) }));
  return printEndingOf(run, id, endingOf(run, id));
}

const USAGE = [
  `usage: node ${SCRIPT}.js prepare --run <run dir> --file <file> --question <file>`,
  `       node ${SCRIPT}.js launch --run <run dir> --file <file> --harness pi|cc --resolved-model <id> (--expected-resolution <ref> | --model sonnet|opus|haiku|fable) (--id <id> --kind gate|ask [--status <status>] | [--id <id>] --question <file>) [--retry <reason>]`,
  `       node ${SCRIPT}.js skip --run <run dir> --id <id> --reason <reason>`,
  `       node ${SCRIPT}.js reply --run <run dir> --id <id> (--pi-session <child session.jsonl> | [--cc-root <dir>])`,
];

function main(args) {
  const operation = args[0];
  const rest = args.slice(1);
  if (operation === "prepare") return opPrepare(rest);
  if (operation === "launch") return opLaunch(rest);
  if (operation === "skip") return opSkip(rest);
  if (operation === "reply") return opReply(rest);
  throw new UsageError(`unknown operation: ${operation}`);
}

if (require.main === module) runCli(SCRIPT, USAGE, main);

module.exports = { readerRequest, readerResult, readerSummary };
