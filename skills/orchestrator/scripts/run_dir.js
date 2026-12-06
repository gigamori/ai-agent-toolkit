// run_dir.js -- reserves a run directory.
//
//   node run_dir.js new --ws <workspace> --slug <slug> [--date YYYY-MM-DD]
//
// Creates <ws>/tmp/runs/<date>_<slug>, or the first of <date>_<slug>-2,
// <date>_<slug>-3, ... that does not exist yet, with a create that fails when
// the directory is already there, and prints its absolute path on one line.
// An existing directory is never reused or written to. Any other error
// creates nothing at the chosen name and is a refusal.
//
// Exit 0 prints the path. Exit 1 refused. Exit 64 usage. Exit 70 internal.
//
// Node's standard library only.

"use strict";

const fs = require("fs");
const path = require("path");

const util = require("./gate_util");

const { Refusal, UsageError, parseArguments, requireFlag, runCli } = util;

const SCRIPT = "run_dir";
const SLUG_RE = /^[A-Za-z0-9_][A-Za-z0-9._-]*$/;
const DATE_RE = /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/;
const MAX_SUFFIX = 1000;

function today() {
  const now = new Date();
  const pad = (value) => String(value).padStart(2, "0");
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

function opNew(args) {
  const { flags, positional } = parseArguments(args, ["ws", "slug", "date"]);
  if (positional.length > 0) throw new UsageError(`unexpected argument: ${positional[0]}`);
  const ws = util.absolutePath(requireFlag(flags, "ws"));
  const slug = requireFlag(flags, "slug");
  if (!SLUG_RE.test(slug)) throw new UsageError(`invalid slug: ${slug}`);
  const date = flags.date === undefined ? today() : flags.date;
  if (!DATE_RE.test(date)) throw new UsageError(`--date must be YYYY-MM-DD: ${date}`);
  let stat;
  try {
    stat = fs.statSync(ws);
  } catch {
    stat = null;
  }
  if (stat === null || !stat.isDirectory()) throw new Refusal(`${ws} is not a directory`);
  const runs = path.join(ws, "tmp", "runs");
  try {
    fs.mkdirSync(runs, { recursive: true });
  } catch (err) {
    throw new Refusal(`cannot create ${runs} (${(err && err.code) || "IO"})`);
  }
  const base = `${date}_${slug}`;
  for (let suffix = 1; suffix <= MAX_SUFFIX; suffix += 1) {
    const name = suffix === 1 ? base : `${base}-${suffix}`;
    const target = path.join(runs, name);
    try {
      fs.mkdirSync(target);
    } catch (err) {
      if (err && err.code === "EEXIST") continue;
      throw new Refusal(`cannot create ${target} (${(err && err.code) || "IO"})`);
    }
    process.stdout.write(`${target.split(path.sep).join("/")}\n`);
    return 0;
  }
  throw new Refusal(`no free name among ${base} and its first ${MAX_SUFFIX} suffixes`);
}

const USAGE = [
  `usage: node ${SCRIPT}.js new --ws <workspace> --slug <slug> [--date YYYY-MM-DD]`,
];

runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  if (operation === "new") return opNew(args.slice(1));
  throw new UsageError(`unknown operation: ${operation}`);
});
