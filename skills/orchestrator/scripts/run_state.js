"use strict";

const crypto = require("crypto");
const fs = require("fs");

const { Refusal, UsageError } = require("./gate_util");

function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value !== null && typeof value === "object") {
    return `{${Object.keys(value).sort().map((key) => `${JSON.stringify(key)}:${canonical(value[key])}`).join(",")}}`;
  }
  const text = JSON.stringify(value);
  if (text === undefined) throw new Refusal(`cannot hash a ${typeof value} value`);
  return text;
}

function sha256(text) {
  return crypto.createHash("sha256").update(text, "utf8").digest("hex");
}

function planHash(plan) {
  return sha256(canonical(plan));
}

function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function appendRecord(file, record) {
  if (!isObject(record) || typeof record.record !== "string" || record.record === "") {
    throw new Refusal("a ledger record is an object with a non-empty record name");
  }
  fs.appendFileSync(file, `${JSON.stringify(record)}\n`);
}

function readRecords(file) {
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (error) {
    if (error && error.code === "ENOENT") return [];
    throw new Refusal(`cannot read ${file} (${(error && error.code) || "IO"})`);
  }
  if (text === "") return [];
  if (!text.endsWith("\n")) throw new Refusal(`${file} line ${text.split("\n").length}: the last line has no newline, so it may be a partial write`);
  const entries = [];
  const lines = text.slice(0, -1).split("\n");
  lines.forEach((line, index) => {
    const where = `${file} line ${index + 1}`;
    let record;
    try {
      record = JSON.parse(line);
    } catch {
      throw new Refusal(`${where}: not valid JSON`);
    }
    if (!isObject(record)) throw new Refusal(`${where}: not a JSON object`);
    if (typeof record.record !== "string" || record.record === "") throw new Refusal(`${where}: no record name`);
    entries.push({ line: index + 1, record });
  });
  return entries;
}

function claimShapeProblem(row) {
  if (typeof row.kind !== "string" || row.kind === "") return "a claim needs a kind";
  if (typeof row.id !== "string" || row.id === "") return "a claim needs an id";
  if (!Array.isArray(row.keys) || row.keys.length === 0) return "a claim needs a non-empty list of keys";
  if (row.keys.some((key) => typeof key !== "string" || key === "")) return "a claim key is a non-empty text";
  if (new Set(row.keys).size !== row.keys.length) return "a claim lists a key twice";
  return null;
}

function replay(entries) {
  const holders = new Map();
  const valid = new Set();
  const invalid = new Set();
  let interrupted = false;
  for (const { line, record: row } of entries) {
    if (row.record === "interrupt") interrupted = true;
    if (row.record !== "claim") continue;
    const problem = claimShapeProblem(row);
    if (problem !== null) throw new Refusal(`ledger line ${line}: ${problem}`);
    if (interrupted && row.kind === "attempt") { invalid.add(row.id); continue; }
    const slots = row.keys.map((key) => `${row.kind}\u0000${key}`);
    const conflict = slots.some((slot) => holders.has(slot));
    if (conflict) { invalid.add(row.id); continue; }
    for (const slot of slots) holders.set(slot, row);
    valid.add(row.id);
  }
  return { holders, valid, invalid };
}

function claim(file, { kind, keys, data, withToken = false }) {
  const id = crypto.randomUUID();
  const row = { record: "claim", kind, keys, id };
  const problem = claimShapeProblem(row);
  if (problem !== null) throw new Refusal(problem);
  let token;
  if (withToken) {
    token = crypto.randomBytes(16).toString("hex");
    row.token_sha256 = sha256(token);
  }
  if (data !== undefined) row.data = data;
  appendRecord(file, row);
  const replayed = replay(readRecords(file));
  const won = replayed.valid.has(id);
  return won ? { won, id, ...(token === undefined ? {} : { token }) } : { won, id };
}

function holds(replayed, kind, key) {
  return replayed.holders.has(`${kind}\u0000${key}`);
}

function holdsToken(replayed, kind, key, token) {
  const row = replayed.holders.get(`${kind}\u0000${key}`);
  return row !== undefined && typeof row.token_sha256 === "string" && row.token_sha256 === sha256(String(token));
}

module.exports = { Refusal, UsageError, canonical, planHash, appendRecord, readRecords, replay, claim, holds, holdsToken };
