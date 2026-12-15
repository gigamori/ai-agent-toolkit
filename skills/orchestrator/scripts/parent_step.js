// parent_step.js -- records what the parent session changed on the target
// itself, between `begin` and `end`. It records and never refuses the work.
//
//   node parent_step.js begin --run <run dir> --input <run dir>/<request.json>
//   node parent_step.js end --run <run dir>
//
// The request is {repo, designation, words, declare}: the git work tree the
// work touches, one of context|explicit-mode|explicit-nl, the user's words
// verbatim (null for context), and the absolute paths of files the parent
// says it writes outside what git shows. `begin` saves the work tree's state
// in <run dir>/.parent-step.json; `end` compares it with the state now and
// appends one line to <run dir>/direct-actions.jsonl. When the parent wraps
// its work in it: SKILL.md, Session invariant. A planned parent step is not
// recorded here: the run's ledger records it (delegation_plan.js record).
//
// What git shows: tracked files and untracked files no ignore rule hides,
// compared by git blob id, and HEAD. A declared path is compared by sha256.
// A write under an ignore rule that was not declared is not seen.
//
// Exit 0 prints one OK line. Exit 1 refused. Exit 64 usage: the command line
// or the request is wrong and nothing was recorded. Exit 70 internal.
//
// Needs node and git.

"use strict";

const fs = require("fs");
const path = require("path");
const { spawnSync } = require("child_process");

const util = require("./gate_util");

const { Refusal, UsageError, parseArguments, requireFlag, runCli } = util;

const SCRIPT = "parent_step";
const PENDING = ".parent-step.json";
const LOG = "direct-actions.jsonl";

const isObject = (v) => v !== null && typeof v === "object" && !Array.isArray(v);
const isText = (v) => typeof v === "string" && v.trim() !== "";

function timestamp() {
  const now = new Date();
  const pad = (value) => String(Math.trunc(Math.abs(value))).padStart(2, "0");
  const offset = -now.getTimezoneOffset();
  const sign = offset >= 0 ? "+" : "-";
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}T${pad(now.getHours())}:${pad(now.getMinutes())}:${pad(now.getSeconds())}`
    + `${sign}${pad(offset / 60)}:${pad(offset % 60)}`;
}

function git(cwd, args, input) {
  const done = spawnSync("git", args, { cwd, encoding: "utf8", input, shell: false, maxBuffer: 256 * 1024 * 1024 });
  if (done.error) throw new Refusal(`cannot run git (${done.error.code || done.error.message})`);
  return done;
}

function gitOut(cwd, args, input) {
  const done = git(cwd, args, input);
  if (done.status !== 0) throw new Refusal(`git ${args[0]} failed: ${done.stderr.trim().split("\n")[0]}`);
  return done.stdout;
}

const zList = (text) => text.split("\0").filter((name) => name !== "");

function headOf(top) {
  const done = git(top, ["rev-parse", "--verify", "-q", "HEAD"]);
  if (done.status !== 0) throw new Refusal(`${top} has no commit: a parent step needs a HEAD to compare with`);
  return done.stdout.trim();
}

// The paths git shows as changed against `base`, and the untracked files no
// ignore rule hides.
function visiblePaths(top, base) {
  return new Set([
    ...zList(gitOut(top, ["diff", "--name-only", "--no-renames", "-z", base, "--"])),
    ...zList(gitOut(top, ["ls-files", "--others", "--exclude-standard", "-z"])),
  ]);
}

// The blob id each path's file would get in git now, or null where no file is.
function blobsNow(top, paths) {
  const result = {};
  const present = [];
  for (const name of paths) {
    let regular = false;
    try {
      regular = fs.lstatSync(path.join(top, name)).isFile();
    } catch {
      regular = false;
    }
    if (regular) present.push(name);
    else result[name] = null;
  }
  if (present.length > 0) {
    const ids = gitOut(top, ["hash-object", "--stdin-paths"], present.join("\n") + "\n").trim().split("\n");
    if (ids.length !== present.length) throw new Refusal("git hash-object returned a different number of ids");
    present.forEach((name, i) => { result[name] = ids[i]; });
  }
  return result;
}

// The blob id of each path in commit `head`, or null where the commit has none.
function blobsAt(top, head, paths) {
  const result = {};
  if (paths.length === 0) return result;
  const lines = gitOut(top, ["cat-file", "--batch-check=%(objectname) %(objecttype)"], paths.map((name) => `${head}:${name}`).join("\n") + "\n")
    .trim().split("\n");
  if (lines.length !== paths.length) throw new Refusal("git cat-file returned a different number of lines");
  paths.forEach((name, i) => {
    const match = /^([0-9a-f]+) blob$/.exec(lines[i]);
    result[name] = match ? match[1] : null;
  });
  return result;
}

function filesChanged(top, state) {
  const paths = [...new Set([...visiblePaths(top, state.head), ...Object.keys(state.files)])].sort();
  const now = blobsNow(top, paths);
  const known = paths.filter((name) => Object.hasOwn(state.files, name));
  const atHead = blobsAt(top, state.head, paths.filter((name) => !Object.hasOwn(state.files, name)));
  const before = { ...atHead, ...Object.fromEntries(known.map((name) => [name, state.files[name]])) };
  return paths.filter((name) => before[name] !== now[name]).map((name) => ({ path: name, before: before[name], after: now[name] }));
}

function fileHash(file) {
  try {
    return fs.lstatSync(file).isFile() ? util.sha256Of(fs.readFileSync(file)) : null;
  } catch {
    return null;
  }
}

function runDir(flags) {
  const run = util.absolutePath(requireFlag(flags, "run"));
  let directory = false;
  try {
    directory = fs.statSync(run).isDirectory();
  } catch {
    directory = false;
  }
  if (!directory) throw new Refusal(`${run} is not a directory`);
  return run;
}

function readRequest(file) {
  const input = util.absolutePath(file);
  let request;
  try {
    request = JSON.parse(fs.readFileSync(input, "utf8").replace(/^\uFEFF/, ""));
  } catch (err) {
    throw new UsageError(`cannot read the request (${err && err.code ? err.code : "not valid JSON"})`);
  }
  if (!isObject(request)) throw new UsageError("the request is not a JSON object");
  if (!isText(request.repo) || !path.isAbsolute(request.repo)) throw new UsageError("repo must be an absolute path");
  const declared = [...new Set(request.declare.map((p) => util.absolutePath(p)))];
  return { ...request, declare: declared };
}

function opBegin(args) {
  const { flags, positional } = parseArguments(args, ["run", "input"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = runDir(flags);
  const request = readRequest(requireFlag(flags, "input"));
  const pending = path.join(run, PENDING);
  const repo = util.absolutePath(request.repo);
  let directory = false;
  try {
    directory = fs.statSync(repo).isDirectory();
  } catch {
    directory = false;
  }
  if (!directory) throw new Refusal(`${repo} is not a directory`);
  const top = path.resolve(gitOut(repo, ["rev-parse", "--show-toplevel"]).trim()).split(path.sep).join("/");
  const head = headOf(top);
  const paths = [...visiblePaths(top, head)].sort();
  const state = {
    began: timestamp(), designation: request.designation, words: request.words, repo: top, head,
    files: blobsNow(top, paths), declared: Object.fromEntries(request.declare.map((file) => [file, fileHash(file)])),
  };
  try {
    fs.writeFileSync(pending, JSON.stringify(state) + "\n", { flag: "wx" });
  } catch (err) {
    throw new Refusal(`cannot write ${PENDING} (${(err && err.code) || "IO"})`);
  }
  process.stdout.write(`OK parent-step begin repo=${top} head=${head}\n`);
  return 0;
}

function opEnd(args) {
  const { flags, positional } = parseArguments(args, ["run"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const run = runDir(flags);
  const pending = path.join(run, PENDING);
  const state = util.readJson(pending);
  const top = state.repo;
  const headAfter = headOf(top);
  const files = filesChanged(top, state);
  const declared = Object.entries(state.declared).map(([file, hash]) => ({ path: file, before: hash, after: fileHash(file) }));
  const line = {
    record: "direct-action", began: state.began, ended: timestamp(), designation: state.designation, words: state.words,
    repo: top, head_before: state.head, head_after: headAfter, files, declared,
  };
  const log = path.join(run, LOG);
  let existing = Buffer.alloc(0);
  try {
    existing = fs.readFileSync(log);
  } catch (err) {
    if (!(err && err.code === "ENOENT")) throw new Refusal(`cannot read ${LOG} (${(err && err.code) || "IO"})`);
  }
  const number = util.lineCount(existing) + 1;
  const lead = existing.length > 0 && existing[existing.length - 1] !== 0x0a ? "\n" : "";
  try {
    fs.appendFileSync(log, lead + JSON.stringify(line) + "\n");
    fs.rmSync(pending);
  } catch (err) {
    throw new Refusal(`cannot record the parent step (${(err && err.code) || "IO"})`);
  }
  const changed = declared.filter((row) => row.before !== row.after).length;
  process.stdout.write(`OK parent-step end line=${number} files=${files.length} declared-changed=${changed} head=${headAfter === state.head ? "same" : "moved"}\n`);
  return 0;
}

const USAGE = [
  `usage: node ${SCRIPT}.js begin --run <run dir> --input <run dir>/<request.json>`,
  `       node ${SCRIPT}.js end --run <run dir>`,
];

module.exports = { gitOut, headOf, visiblePaths, blobsNow, filesChanged };

if (require.main === module) {
  runCli(SCRIPT, USAGE, function main(args) {
    const operation = args[0];
    if (operation === "begin") return opBegin(args.slice(1));
    if (operation === "end") return opEnd(args.slice(1));
    throw new UsageError(`unknown operation: ${operation}`);
  });
}
