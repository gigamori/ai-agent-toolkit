#!/usr/bin/env node
// taskflow_pj.js -- resolve taskflow project names to the files a child reads.
//
//   node taskflow_pj.js --ws <ws> <name> [<name>...]
//
// Exit 0: one JSON line per name on stdout, {"name","dir","index","rules"},
// absolute slash-separated paths, rules null when the project has no rules.md.
// Exit 1: nothing on stdout; stderr gets one `taskflow_pj: <reason> <name>`
// line per failing name, reason no-root | invalid-name | no-project, after
// every name has been checked. Exit 2: argument error.
//
// The root rule is that of plugins/taskflow/hooks/touched_capture.py
// `_find_state_root`: the nearest ancestor of --ws, itself included, that
// holds a `_projects/_state` directory. Uses the Node standard library only.
"use strict";

const fs = require("fs");
const path = require("path");

const NAME_RE = /^[\p{L}\p{N}_-]+$/u;
const RESERVED = "none";

function usage(message) {
  process.stderr.write(`taskflow_pj: ${message}\n`);
  process.stderr.write("usage: node taskflow_pj.js --ws <ws> <name> [<name>...]\n");
  process.exitCode = 2;
}

function isDir(p) {
  try {
    return fs.statSync(p).isDirectory();
  } catch {
    return false;
  }
}

function isFile(p) {
  try {
    return fs.statSync(p).isFile();
  } catch {
    return false;
  }
}

function findStateRoot(start) {
  let d = path.resolve(start);
  for (;;) {
    if (isDir(path.join(d, "_projects", "_state"))) return d;
    const parent = path.dirname(d);
    if (parent === d) return "";
    d = parent;
  }
}

function slashed(p) {
  return p.split(path.sep).join("/");
}

function parseArgs(argv) {
  let ws = null;
  const names = [];
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--ws") {
      if (ws !== null) return { error: "--ws given twice" };
      if (i + 1 >= argv.length) return { error: "--ws needs a value" };
      ws = argv[++i];
      if (ws === "") return { error: "--ws needs a non-empty value" };
    } else {
      names.push(argv[i]);
    }
  }
  if (ws === null) return { error: "--ws is required" };
  if (names.length === 0) return { error: "at least one name is required" };
  return { ws, names };
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  if (args.error) {
    usage(args.error);
    return;
  }

  const root = findStateRoot(args.ws);
  const found = [];
  const failures = [];

  for (const name of args.names) {
    if (name === RESERVED || !NAME_RE.test(name)) {
      failures.push(`taskflow_pj: invalid-name ${name}`);
      continue;
    }
    if (root === "") {
      failures.push(`taskflow_pj: no-root ${name}`);
      continue;
    }
    const dir = path.join(root, "_projects", name);
    const index = path.join(dir, "index.md");
    const rules = path.join(dir, "rules.md");
    const hasIndex = isFile(index);
    if (!hasIndex) {
      failures.push(`taskflow_pj: no-project ${name}`);
      continue;
    }
    found.push(JSON.stringify({
      name,
      dir: slashed(dir),
      index: slashed(index),
      rules: isFile(rules) ? slashed(rules) : null,
    }));
  }

  if (failures.length > 0) {
    process.stderr.write(failures.join("\n") + "\n");
    process.exitCode = 1;
    return;
  }
  process.stdout.write(found.join("\n") + "\n");
}

main();
