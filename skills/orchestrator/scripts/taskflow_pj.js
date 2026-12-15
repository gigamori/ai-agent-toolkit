#!/usr/bin/env node
// taskflow_pj.js -- resolve taskflow project names to the files a child reads,
// and name the task a session is working on.
//
//   node taskflow_pj.js --ws <ws> <name> [<name>...]
//   node taskflow_pj.js --ws <ws> --next-steps <sid> <name>
//
// Exit 0: one JSON line per name on stdout, {"name","dir","index","rules"},
// absolute slash-separated paths, rules null when the project has no rules.md.
// Exit 1: nothing on stdout; stderr gets one `taskflow_pj: <reason> <name>`
// line per failing name, reason no-root | invalid-name | no-project, after
// every name has been checked. Exit 2: argument error.
//
// --next-steps: <sid> is 12 lowercase hex digits and is followed by exactly one
// name; the flag appears once and no other name is allowed. Candidates are the
// *.md files directly under _projects/<name>/tasks/{0_todo,1_in_progress,2_done}.
// A task is linked when its @log region holds a `- <time> [s:<sid>]:` line; the
// task whose newest such line is the latest instant is chosen. A time counts
// only as YYYY-MM-DDTHH:MM:SS with Z or an offset; any other token is untimed
// and ranks older than every timed one. Exit 0: one JSON line
// {"name","task","linked_at","sha256","items","prior_runs"}. Exit 1 adds the
// reasons no-linked-task | tied-linked-tasks | linked-task-not-in-progress |
// no-next-steps | empty-next-steps. After the reason line, a tie lists the tied
// task files and linked-task-not-in-progress names the task and its folder,
// each on an indented line.
//
// A @log marker is a line holding only <!-- @log:begin --> or <!-- @log:end -->
// (plugins/taskflow/hooks/log_region.py); the same text quoted inside a sentence
// or a log entry is not one. The @log region is every begin..end pair, read as
// one text in file order; with no pair it runs from the first begin line to the
// first notes marker or EOF (plugins/taskflow/scripts/generate_kanban.py
// extract_sessions). The section is the first match of NEXT_STEPS_SECTION_RE in
// plugins/taskflow/scripts/audit_progress.py, on text with newlines made LF; its
// capture group is hashed. Each item is its first line without the list marker
// plus its continuation lines, joined with LF, trailing blank lines removed.
// prior_runs are the <ws>/tmp/runs/*/index.md directories whose taskflow-task
// line names this task file and sha256.
//
// The root rule is that of plugins/taskflow/hooks/touched_capture.py
// `_find_state_root`: the nearest ancestor of --ws, itself included, that
// holds a `_projects/_state` directory. Uses the Node standard library only.
"use strict";

const crypto = require("crypto");
const fs = require("fs");
const path = require("path");

const NAME_RE = /^[\p{L}\p{N}_-]+$/u;
const RESERVED = "none";
const SID_RE = /^[0-9a-f]{12}$/;
const STATES = ["0_todo", "1_in_progress", "2_done"];
const ACTIVE_STATE = "1_in_progress";
const TIMED_RE = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:Z|[+-]\d{2}:\d{2})$/;
const BEGIN_LINE_SOURCE = "^<!--\\s*@log:begin\\s*-->[ \\t\\r]*$";
const END_LINE_SOURCE = "^<!--\\s*@log:end\\s*-->[ \\t\\r]*$";
const NEXT_STEPS_RE = new RegExp(`^##\\s+Next Steps\\s*$([\\s\\S]*?)(?=^##\\s+|${BEGIN_LINE_SOURCE}|(?![\\s\\S]))`, "m");
const LOG_STOP_RE = /<!-- @notes:begin -->|<!-- auto-managed by taskflow note-link[^>]*-->|<!-- @notes:end -->/;
const ITEM_RE = /^(?:[-*+]|\d+[.)]) /;

function usage(message) {
  process.stderr.write(`taskflow_pj: ${message}\n`);
  process.stderr.write("usage: node taskflow_pj.js --ws <ws> <name> [<name>...]\n");
  process.stderr.write("       node taskflow_pj.js --ws <ws> --next-steps <sid> <name>\n");
  process.exitCode = 2;
}

function refuse(lines) {
  process.stderr.write(lines.join("\n") + "\n");
  process.exitCode = 1;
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

function readText(p) {
  return fs.readFileSync(p, "utf8").replace(/\r\n?/g, "\n");
}

function logBodies(text) {
  const tokens = [];
  for (const m of text.matchAll(new RegExp(BEGIN_LINE_SOURCE, "gm"))) {
    tokens.push({ at: m.index, end: m.index + m[0].length, isBegin: true });
  }
  for (const m of text.matchAll(new RegExp(END_LINE_SOURCE, "gm"))) {
    tokens.push({ at: m.index, end: m.index + m[0].length, isBegin: false });
  }
  tokens.sort((a, b) => a.at - b.at);
  const bodies = [];
  let opened = null;
  for (const t of tokens) {
    if (t.isBegin) {
      if (opened === null) opened = t;
    } else if (opened !== null) {
      bodies.push(text.slice(opened.end, t.at));
      opened = null;
    }
  }
  return bodies;
}

function logRegion(text) {
  const bodies = logBodies(text);
  if (bodies.length > 0) return bodies.join("\n");
  const begin = new RegExp(BEGIN_LINE_SOURCE, "m").exec(text);
  if (!begin) return "";
  const region = text.slice(begin.index + begin[0].length);
  const stop = LOG_STOP_RE.exec(region);
  return stop ? region.slice(0, stop.index) : region;
}

function linksOf(region, sid) {
  const re = new RegExp(`^-\\s+(\\S+)\\s+\\[s:${sid}\\]:`);
  const links = [];
  for (const line of region.split("\n")) {
    const m = re.exec(line);
    if (m) links.push({ text: m[1], ms: TIMED_RE.test(m[1]) ? Date.parse(m[1]) : NaN });
  }
  return links;
}

function rank(link) {
  return Number.isNaN(link.ms) ? -Infinity : link.ms;
}

function isLater(a, b) {
  return rank(a) > rank(b);
}

function newestLink(links) {
  let best = null;
  for (const link of links) {
    if (best === null || isLater(link, best)) best = link;
  }
  return best;
}

function candidates(projectDir, sid) {
  const out = [];
  for (const state of STATES) {
    const dir = path.join(projectDir, "tasks", state);
    let files;
    try {
      files = fs.readdirSync(dir).sort();
    } catch {
      continue;
    }
    for (const file of files) {
      const full = path.join(dir, file);
      if (!file.endsWith(".md") || !isFile(full)) continue;
      let text;
      try {
        text = readText(full);
      } catch {
        continue;
      }
      const link = newestLink(linksOf(logRegion(text), sid));
      if (link !== null) out.push({ state, full, text, link });
    }
  }
  return out;
}

function latest(cands) {
  let top = [];
  for (const c of cands) {
    if (top.length === 0 || isLater(c.link, top[0].link)) top = [c];
    else if (!isLater(top[0].link, c.link)) top.push(c);
  }
  return top;
}

function parseItems(body) {
  const items = [];
  let current = null;
  for (const line of body.split("\n")) {
    if (ITEM_RE.test(line)) {
      current = [line.replace(ITEM_RE, "")];
      items.push(current);
    } else if (current !== null) {
      current.push(line);
    }
  }
  return items.map((lines) => {
    while (lines.length > 1 && lines[lines.length - 1].trim() === "") lines.pop();
    return lines.join("\n");
  });
}

function stepsOf(text) {
  const section = NEXT_STEPS_RE.exec(text);
  if (!section) return { reason: "no-next-steps" };
  const items = parseItems(section[1]);
  if (items.length === 0) return { reason: "empty-next-steps" };
  const sha256 = crypto.createHash("sha256").update(section[1], "utf8").digest("hex");
  return { items, sha256 };
}

function norm(p) {
  return p.replace(/\\/g, "/").toLowerCase();
}

function priorRuns(ws, task) {
  const runsDir = path.join(path.resolve(ws), "tmp", "runs");
  let names;
  try {
    names = fs.readdirSync(runsDir);
  } catch {
    return [];
  }
  const want = norm(task);
  const out = [];
  for (const name of names) {
    const runDir = path.join(runsDir, name);
    let text;
    try {
      text = fs.readFileSync(path.join(runDir, "index.md"), "utf8");
    } catch {
      continue;
    }
    const hit = text.split(/\r?\n/).some((line) => {
      const m = /^(?:[-*] )?taskflow-task: (.*)$/.exec(line);
      if (!m) return false;
      const fields = {};
      for (const part of m[1].split(/;\s*(?=(?:file|section|items|sha256):)/)) {
        const kv = /^(file|sha256):\s*(.*?)\s*$/.exec(part);
        if (kv) fields[kv[1]] = kv[2];
      }
      return fields.file !== undefined && norm(fields.file) === want;
    });
    if (hit) out.push(slashed(runDir));
  }
  return out.sort();
}

function nextSteps(root, ws, sid, name) {
  const top = latest(candidates(path.join(root, "_projects", name), sid));
  if (top.length === 0) return refuse([`taskflow_pj: no-linked-task ${name}`]);
  if (top.length > 1) {
    const paths = top.map((c) => slashed(c.full)).sort();
    return refuse([`taskflow_pj: tied-linked-tasks ${name}`, ...paths.map((p) => `  ${p}`)]);
  }
  const chosen = top[0];
  const task = slashed(chosen.full);
  if (chosen.state !== ACTIVE_STATE) {
    return refuse([`taskflow_pj: linked-task-not-in-progress ${name}`, `  ${task} is in ${chosen.state}`]);
  }
  const steps = stepsOf(chosen.text);
  if (steps.reason) return refuse([`taskflow_pj: ${steps.reason} ${name}`]);
  const { items, sha256 } = steps;
  process.stdout.write(JSON.stringify({
    name,
    task,
    linked_at: chosen.link.text,
    sha256,
    items,
    prior_runs: priorRuns(ws, task),
  }) + "\n");
}

function checkName(root, name) {
  if (name === RESERVED || !NAME_RE.test(name)) return { failure: `taskflow_pj: invalid-name ${name}` };
  if (root === "") return { failure: `taskflow_pj: no-root ${name}` };
  const dir = path.join(root, "_projects", name);
  const index = path.join(dir, "index.md");
  const rules = path.join(dir, "rules.md");
  if (!isFile(index)) return { failure: `taskflow_pj: no-project ${name}` };
  return { dir, index, rules: isFile(rules) ? rules : null };
}

function parseArgs(argv) {
  let ws = null;
  let next = null;
  const names = [];
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--ws") {
      if (ws !== null) return { error: "--ws given twice" };
      if (i + 1 >= argv.length) return { error: "--ws needs a value" };
      ws = argv[++i];
      if (ws === "") return { error: "--ws needs a non-empty value" };
    } else if (argv[i] === "--next-steps") {
      if (next !== null) return { error: "--next-steps given twice" };
      if (i + 2 >= argv.length) return { error: "--next-steps needs <sid> <name>" };
      next = { sid: argv[i + 1], name: argv[i + 2] };
      i += 2;
    } else {
      names.push(argv[i]);
    }
  }
  if (ws === null) return { error: "--ws is required" };
  if (next !== null) {
    if (names.length > 0) return { error: "--next-steps takes exactly <sid> <name> and no other name" };
    if (!SID_RE.test(next.sid)) return { error: "<sid> must be 12 lowercase hex digits" };
    return { ws, next };
  }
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

  if (args.next) {
    const checked = checkName(root, args.next.name);
    if (checked.failure) return refuse([checked.failure]);
    nextSteps(root, args.ws, args.next.sid, args.next.name);
    return;
  }

  const found = [];
  const failures = [];

  for (const name of args.names) {
    const checked = checkName(root, name);
    if (checked.failure) {
      failures.push(checked.failure);
      continue;
    }
    found.push(JSON.stringify({
      name,
      dir: slashed(checked.dir),
      index: slashed(checked.index),
      rules: checked.rules === null ? null : slashed(checked.rules),
    }));
  }

  if (failures.length > 0) {
    refuse(failures);
    return;
  }
  process.stdout.write(found.join("\n") + "\n");
}

function resolveProject(ws, name) {
  const checked = checkName(findStateRoot(ws), name);
  if (checked.failure) return { failure: checked.failure };
  return { name, dir: slashed(checked.dir), index: slashed(checked.index), rules: checked.rules === null ? null : slashed(checked.rules) };
}

module.exports = { readText, stepsOf, resolveProject };
if (require.main === module) main();
