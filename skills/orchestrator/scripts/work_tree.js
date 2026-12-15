"use strict";

const fs = require("fs");
const path = require("path");

const { Refusal, foldPath } = require("./gate_util");
const { blobsNow, filesChanged, gitOut, headOf, visiblePaths } = require("./parent_step");

const FILE_LIMIT = 200;

const slashed = (p) => p.split(path.sep).join("/");

function workTree(ws) {
  try {
    const top = path.resolve(gitOut(ws, ["rev-parse", "--show-toplevel"]).trim());
    return { repo: slashed(top), head: headOf(top) };
  } catch (error) {
    if (error instanceof Refusal) return { unavailable: error.message };
    throw error;
  }
}

function snapshotTree(ws) {
  const found = workTree(ws);
  if (found.unavailable !== undefined) return found;
  try {
    const paths = [...visiblePaths(found.repo, found.head)].sort();
    return { repo: found.repo, head: found.head, files: blobsNow(found.repo, paths) };
  } catch (error) {
    if (error instanceof Refusal) return { unavailable: error.message };
    throw error;
  }
}

function readSnapshot(file) {
  try {
    const snapshot = JSON.parse(fs.readFileSync(file, "utf8"));
    if (snapshot !== null && typeof snapshot.repo === "string" && typeof snapshot.head === "string" && snapshot.files !== null && typeof snapshot.files === "object") return snapshot;
  } catch {
    return null;
  }
  return null;
}

function changedSince(file, run) {
  const snapshot = readSnapshot(file);
  if (snapshot === null) return { unavailable: `the work tree snapshot ${slashed(file)} does not read` };
  try {
    const top = snapshot.repo;
    const headAfter = headOf(top);
    const runRoot = foldPath(run) + path.sep;
    const changed = filesChanged(top, snapshot)
      .filter((entry) => !foldPath(path.join(top, entry.path)).startsWith(runRoot))
      .map((entry) => ({ path: entry.path, change: entry.before === null ? "added" : entry.after === null ? "deleted" : "modified" }));
    return { repo: top, files: changed.slice(0, FILE_LIMIT), omitted: Math.max(0, changed.length - FILE_LIMIT), head_moved: headAfter !== snapshot.head };
  } catch (error) {
    if (error instanceof Refusal) return { unavailable: error.message };
    throw error;
  }
}

module.exports = { FILE_LIMIT, workTree, snapshotTree, changedSince };
