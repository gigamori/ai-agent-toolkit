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

const { Refusal, parseArguments, requireFlag, runCli } = util;

const SCRIPT = "run_dir";
const MAX_SUFFIX = 1000;

function today() {
  const now = new Date();
  const pad = (value) => String(value).padStart(2, "0");
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`;
}

function opNew(args) {
  const { flags } = parseArguments(args, ["ws", "slug", "date"]);
  const ws = util.absolutePath(requireFlag(flags, "ws"));
  const slug = requireFlag(flags, "slug");
  const date = flags.date === undefined ? today() : flags.date;
  const runs = path.join(ws, "tmp", "runs");
  fs.mkdirSync(runs, { recursive: true });
  const base = `${date}_${slug}`;
  for (let suffix = 1; suffix <= MAX_SUFFIX; suffix += 1) {
    const name = suffix === 1 ? base : `${base}-${suffix}`;
    const target = path.join(runs, name);
    try {
      fs.mkdirSync(target);
    } catch (err) {
      if (err && err.code === "EEXIST") continue;
      throw err;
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
});
