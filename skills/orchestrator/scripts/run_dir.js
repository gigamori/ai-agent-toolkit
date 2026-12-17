// run_dir.js -- reserves a run directory.
//
//   node run_dir.js new --run-dir <absolute ws>/tmp/runs/<YYYY-MM-DD>_<slug>
//
// Reserves the named directory, or the first free numbered sibling (-2, -3, …),
// with an exclusive mkdir. Prints the reserved absolute path on one line.
// Does not create parents or reuse an existing entry.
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
const MAX_SUFFIX = 1000;

function opNew(args) {
  const { flags, positional } = parseArguments(args, ["run-dir"]);
  if (positional.length > 0) throw new UsageError("unexpected positional argument");
  if (args.length > 2) throw new UsageError("give --run-dir exactly once");
  const destination = requireFlag(flags, "run-dir");
  const driveRelative = process.platform === "win32" && path.parse(destination).root.length === 1 && !/^\/[A-Za-z]\//.test(destination);
  if (!path.isAbsolute(destination) || driveRelative) {
    throw new UsageError("--run-dir must be an absolute path");
  }
  if (/[\r\n\0]/.test(destination) || /(?:^|[/\\])\.{1,2}(?:[/\\]|$)/.test(destination)) {
    throw new UsageError("--run-dir must be a concrete path without dot segments or line breaks");
  }
  const candidate = util.absolutePath(destination);
  const runs = path.dirname(candidate);
  const tmp = path.dirname(runs);
  if (path.basename(tmp) !== "tmp" || path.basename(runs) !== "runs") {
    throw new UsageError("--run-dir must be a direct child of <ws>/tmp/runs");
  }
  const base = path.basename(candidate);
  const match = /^(\d{4}-\d{2}-\d{2})_[A-Za-z0-9_][A-Za-z0-9._-]*$/.exec(base);
  if (!match || base.endsWith(".")) throw new UsageError("run name must have the form YYYY-MM-DD_<slug>");
  if (new Date(`${match[1]}T00:00:00Z`).toJSON()?.slice(0, 10) !== match[1]) {
    throw new UsageError("run name must start with a valid calendar date");
  }
  if (![tmp, runs].every((dir) => fs.lstatSync(dir, { throwIfNoEntry: false })?.isDirectory())) {
    throw new Refusal(`<ws>/tmp/runs must be prepared before reserving a run: ${runs}`);
  }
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
  throw new Refusal(`no free name among ${base} and its numbered variants through -${MAX_SUFFIX}`);
}

const USAGE = [
  `usage: node ${SCRIPT}.js new --run-dir <absolute ws>/tmp/runs/<YYYY-MM-DD>_<slug>`,
];

runCli(SCRIPT, USAGE, function main(args) {
  const operation = args[0];
  if (operation === "new") return opNew(args.slice(1));
});
