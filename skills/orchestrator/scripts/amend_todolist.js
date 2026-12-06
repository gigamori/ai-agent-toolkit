"use strict";

const fs = require("fs");
const path = require("path");
const { randomUUID } = require("crypto");
const { Refusal, UsageError, absolutePath, samePath, sha256Of } = require("./gate_util");
const { derive, interactive } = require("./task_sources");

function requireFact(ok, message, Failure = Refusal) {
  if (!ok) throw new Failure(`amend-todolist: ${message}`);
}

function requireShape(ok, message) {
  requireFact(ok, message, UsageError);
}

function fields(value, required, optional = []) {
  return value && typeof value === "object" && !Array.isArray(value)
    && required.every(key => Object.hasOwn(value, key))
    && Object.keys(value).every(key => required.includes(key) || optional.includes(key));
}

const evidenceLine = "Replace evidence: effects=none; required-output=none";

function linesWithFences(text) {
  let fence = null;
  return (text.match(/[^\n]*\n|[^\n]+$/g) || []).map(raw => {
    const line = raw.replace(/\r?\n$/, "");
    const mark = /^[ \t]*(`{3,}|~{3,})(.*)$/.exec(line);
    const fenced = Boolean(fence || mark);
    if (mark && !fence) fence = mark[1];
    else if (mark && mark[1][0] === fence[0] && mark[1].length >= fence.length && !mark[2].trim()) fence = null;
    return { raw, line, fenced };
  });
}

function humanTail(text) {
  const lines = linesWithFences(text);
  const headings = lines.flatMap(({ line, fenced }, index) =>
    !fenced && /^ {0,3}##[ \t]+Amended todolist tail[ \t]*$/.test(line) ? [index] : []);
  requireFact(headings.length === 1, "expected exactly one human amendment section");
  const start = headings[0] + 1;
  const end = lines.findIndex(({ line, fenced }, index) =>
    index >= start && !fenced && /^ {0,3}#{1,2}[ \t]+/.test(line));
  return lines.slice(start, end === -1 ? undefined : end).map(row => row.raw).join("");
}

function tailItems(text) {
  const rows = [];
  for (const { line, fenced } of linesWithFences(text)) {
    const match = !fenced && /^ {0,3}([1-9][0-9]*)\.[ \t]+(\S.*)$/.exec(line);
    if (match) {
      requireFact(Number(match[1]) === rows.length + 1, "tail items must be numbered in order from one");
      rows.push({ item: Number(match[1]), text: match[2] });
    } else if (rows.length) {
      rows.at(-1).text += `\n${line}`;
    } else requireFact(!line.trim(), "tail must start with a numbered item");
  }
  for (const row of rows) row.text = row.text.replace(/(?:\n[ \t]*)+$/, "");
  requireFact(rows.length > 0, "empty tail");
  return rows;
}

function apply(flags, api) {
  const snapshots = new Map();
  const snapshot = (name, Failure = Refusal) => {
    const file = absolutePath(name);
    try {
      requireFact(fs.lstatSync(file).isFile(), `${path.basename(file)} must be a regular file`, Failure);
      if (!snapshots.has(file)) snapshots.set(file, fs.readFileSync(file));
      const data = snapshots.get(file);
      const text = data.toString("utf8");
      requireFact(Buffer.from(text).equals(data), `${path.basename(file)} is not UTF-8`, Failure);
      return text;
    } catch (err) {
      if (err instanceof Failure) throw err;
      throw new Failure(`amend-todolist: cannot read ${path.basename(file)} (${err.code || "IO"})`);
    }
  };
  const json = (file, Failure = Refusal) => {
    const text = snapshot(file, Failure);
    try { return JSON.parse(text); } catch { throw new Failure(`amend-todolist: malformed JSON: ${path.basename(file)}`); }
  };
  const input = json(flags.input, UsageError);
  requireShape(input && typeof input === "object" && !Array.isArray(input), "the request is not a JSON object");
  requireShape(!Object.hasOwn(input, "remaining") && !(Array.isArray(input.items)
    && input.items.some(row => row && typeof row === "object" && Object.hasOwn(row, "text"))),
  "remaining and items[].text are derived by the helper; remove them from the request");
  requireShape(!(Array.isArray(input.turns) && input.turns.some(turn => turn && typeof turn === "object"
    && Object.hasOwn(turn, "step"))), "turns[].step is derived by the helper (the item number); remove it from the request");
  requireShape(fields(input, ["plan", "replaces", "key", "raising", "parent", "after_turn",
    "disposition", "approval_ref", "source_file", "source_sha256", "items", "turns", "close"],
  ["approved_items", "raising_gist", "adjudication_line", "work_state", "option", "close_line"]), "invalid request fields");
  requireShape(/^r[0-9]+$/.test(input.plan) && /^r[0-9]+$/.test(input.replaces)
    && /^amend-[0-9]+$/.test(input.key), "invalid plan or amendment key");
  requireShape(["replace", "continue"].includes(input.disposition), "invalid disposition");
  requireShape(typeof input.source_file === "string", "invalid tail path");
  requireShape(Array.isArray(input.items) && input.items.every(row => fields(row, ["item", "mode"])
    && (row.mode === null || (typeof row.mode === "string" && row.mode))), "invalid planned items");
  const closeProblems = api.closeRequestProblems(input.close);
  requireShape(closeProblems.length === 0, `invalid close: ${closeProblems.join("; ")}`);
  const byItem = new Map(input.items.map(row => [row.item, row]));
  requireShape(Array.isArray(input.turns) && input.turns.length > 0, "missing replacement turns");
  const auto = mode => ["auto-plan", "auto-survey", "auto-execute"].includes(mode);
  const requested = new Set();
  let lastItem = 0;
  for (const turn of input.turns) {
    requireShape(fields(turn, ["key", "item", "inputs", "mode", "effort", "effort_source", "selection", "dispatch_plan", "deadline"], ["role"])
      && typeof turn.key === "string" && !requested.has(turn.key)
      && byItem.has(turn.item) && turn.item >= lastItem,
    "invalid, duplicate or out-of-order replacement turn");
    requireShape(!interactive(byItem.get(turn.item).mode), `item ${turn.item} is interactive and runs no turn`);
    requireShape(!auto(turn.mode) || turn.mode === byItem.get(turn.item).mode, "auto mode differs from its source item");
    requireShape(Array.isArray(turn.inputs), "replacement turn inputs must be an array");
    requested.add(turn.key);
    lastItem = turn.item;
  }
  requireShape(input.approved_items === undefined || (Array.isArray(input.approved_items)
    && input.approved_items.every(item => byItem.has(item))), "invalid explicitly approved items");
  const index = absolutePath(flags.file);
  requireShape(path.basename(index) === "index.md", "expected the run's index.md");
  const run = path.dirname(index);
  for (const name of ["input", "approvals", "resolutions", "policy"]) {
    requireShape(samePath(path.dirname(absolutePath(flags[name])), run), `${name} must be in the run directory`);
  }
  const source = absolutePath(input.source_file);
  requireShape(samePath(path.dirname(source), run), "tail source must be in the run directory");
  const body = snapshot(index);
  const old = api.readLedger(index, body);
  old.index();
  const close = api.extractLedgerBlock(body, index, true);
  const evidence = api.evidenceFromFlags(flags, Object.fromEntries(
    ["approvals", "resolutions", "policy"].map(name => [name, snapshot(flags[name])])));
  api.audit(old, evidence);
  const previous = old.plans.at(-1)?.entry;
  requireFact(previous?.id === input.replaces && !old.get(input.plan) && !old.get(input.key), "stale or duplicate amendment");
  const lastAttempt = key => old.attempts.filter(({ entry }) => entry.turn === key).at(-1)?.entry;
  const adjudicator = old.get(input.parent);
  const judge = lastAttempt(input.parent);
  const closeTail = adjudicator?.record === "turn" && adjudicator.kind === "close";
  const asked = adjudicator?.record === "decision" && adjudicator.decider === "human" ? old.get(adjudicator.parent) : null;
  const closeAnswer = asked?.record === "turn" && asked.kind === "close";
  if (closeAnswer) {
    requireShape(input.raising === null && input.disposition === "continue"
      && ["raising_gist", "adjudication_line", "work_state", "option", "close_line"].every(name => !Object.hasOwn(input, name)),
    "an answer on a close has no raising turn: raising null, disposition continue, and no raising_gist, adjudication_line, work_state, option or close_line");
    requireFact(asked.plan === previous.id && lastAttempt(asked.key)?.effective_status === "ok", "the decision answers a close that is not the replaced plan's, or did not end ok");
  } else if (closeTail) {
    requireShape(input.raising === null && input.disposition === "continue"
      && ["raising_gist", "adjudication_line", "work_state", "option"].every(name => !Object.hasOwn(input, name)),
    "a close tail has no raising turn: raising null, disposition continue, and no raising_gist, adjudication_line, work_state or option");
    requireFact(adjudicator.plan === previous.id && judge?.effective_status === "ok", "parent is not the close of the replaced plan, ended ok");
    requireFact(/^close: open=[0-9]+; tail=written$/.test(input.close_line ?? ""), "invalid close: line for this tail");
  } else requireShape(!Object.hasOwn(input, "close_line"), "close_line belongs to a close tail only");
  const raising = closeTail ? adjudicator : closeAnswer ? asked : old.get(input.raising);
  const human = adjudicator?.record === "decision" && adjudicator.decider === "human";
  let workState;
  let option;
  if (!closeTail && !closeAnswer) {
    const raisingAttempt = lastAttempt(input.raising);
    requireFact(raising?.record === "turn" && raising.plan === previous.id
      && raisingAttempt?.effective_status === "needs-decision", "raising turn has no effective decision request");
    requireFact(adjudicator?.parent === raising.key && (human || (adjudicator.record === "turn"
      && adjudicator.kind === "decision-turn" && adjudicator.plan === previous.id
      && judge?.effective_status === "ok")), "parent is not the successful adjudication of the raising turn");
    const modeled = /^adjudication: work-state=(complete|stopped); option=(listed|unlisted); tail=written(; raising=replace)?$/
      .exec(input.adjudication_line ?? "");
    workState = human ? input.work_state : modeled?.[1];
    option = human ? input.option : modeled?.[2];
    requireFact(["complete", "stopped"].includes(workState) && ["listed", "unlisted"].includes(option)
      && (human || Boolean(modeled?.[3]) === (input.disposition === "replace")), "invalid adjudication for this tail");
  }
  if (input.disposition === "replace") {
    const gist = typeof input.raising_gist === "string" ? input.raising_gist.split(/\r?\n/) : input.raising_gist;
    requireFact(workState === "stopped" && raising.kind === "planned" && Array.isArray(gist)
      && gist.every(line => typeof line === "string" && !/[\r\n]/.test(line))
      && gist.filter(line => line === evidenceLine).length === 1,
    "replace needs unique evidence from the raising attempt");
  }
  const boundary = old.attempts.at(-1)?.entry;
  requireFact(boundary?.turn === input.after_turn, "after_turn is not the last recorded attempt");
  const direct = human ? raising.key : adjudicator.key;
  const rerun = old.get(boundary.turn);
  const stands = closeTail || closeAnswer || (workState === "complete" && option === "listed");
  requireFact(input.disposition === "replace" || stands ? boundary.turn === direct
    : rerun?.kind === "decision-rerun" && rerun.parent === adjudicator.key && rerun.inherits === raising.key
      && boundary.effective_status === "ok", "wrong adjudication or rerun boundary");
  const bindingFile = human ? adjudicator.file : judge.file;
  requireFact(typeof bindingFile === "string" && /\.md$/i.test(bindingFile)
    && samePath(source, human ? bindingFile : bindingFile.replace(/\.md$/i, "-tail.md")),
  "tail source does not belong to the adjudication");
  const sourceText = snapshot(source);
  const tail = human ? humanTail(sourceText) : sourceText;
  const digest = sha256Of(tail);
  requireFact(digest === input.source_sha256, "amended tail changed since approval");
  const approval = evidence.approvals.byKey.get(input.approval_ref);
  requireFact(approval?.record === "approval", "missing tail approval");
  const reused = old.plans.find(({ entry }) => entry.approval_ref === input.approval_ref);
  requireFact(!reused, `tail approval already approves plan ${reused?.entry.id}`);
  const tokens = typeof approval.event_ref === "string" ? approval.event_ref.split(/[^\w-]+/) : [];
  const namesTail = tokens.includes(adjudicator.key) && tokens.includes(digest);
  const humanApproved = approval.kind === "user-plan" && namesTail;
  if (human) {
    requireFact(humanApproved, "tail requires a human approval naming this decision and the tail sha256");
    const recorded = linesWithFences(sourceText).filter(row => !row.fenced).map(row => row.line).join("\n");
    const replaceRecorded = /^ {0,3}##[ \t]+Raising turn disposition[ \t]*\n(?:[ \t]*\n)*replace[ \t]*$/m.test(recorded);
    requireFact(replaceRecorded === (input.disposition === "replace"), replaceRecorded
      ? "human decision record replaces the raising turn; continue is not allowed"
      : "human decision record does not expressly replace the raising turn");
  } else {
    const contingency = evidence.approvals.byKey.get(previous.contingency_policy_ref);
    const bound = approval.kind === "derived" && approval.parent_approval_ref === previous.approval_ref && namesTail;
    requireFact((bound || humanApproved) && (closeTail || (contingency?.record === "contingency"
      && contingency.allowed_kinds?.includes("decision-turn"))), "model tail lacks the bound derived approval or explicit human approval");
    const modelAmendments = old.amendments.filter(({ entry }) => entry.cause === "todolist"
      && ["decision-turn", "close"].includes(old.get(entry.parent)?.kind)
      && evidence.approvals.byKey.get(old.get(entry.plan)?.approval_ref)?.kind === "derived");
    requireFact(humanApproved || modelAmendments.length < 2, "amendment cap reached: decision-turn and close tails");
  }

  const superseded = new Set(old.amendments.flatMap(({ entry }) => entry.supersedes));
  const attempted = new Set(old.attempts.map(({ entry }) => entry.turn));
  const called = new Set(old.delegations.filter(({ entry }) => entry.owner_kind === "turn").map(({ entry }) => entry.owner));
  const supersedes = old.turns.map(({ entry }) => entry).filter(turn => turn.plan === previous.id
    && !superseded.has(turn.key) && !["ok", "failed", "needs-human", "needs-decision"]
      .includes(lastAttempt(turn.key)?.effective_status)).map(turn => turn.key);
  requireFact(supersedes.every(key => !attempted.has(key) && !called.has(key)), "old tail has a started or unresolved attempt");
  const prior = json(path.join(run, `${previous.id}-task-sources.json`));
  requireFact(prior?.plan === previous.id, "previous source table names another plan");
  requireFact(prior.source && typeof prior.source === "object" && !Array.isArray(prior.source) && Array.isArray(prior.items)
    && prior.items.every(row => row && typeof row === "object" && Array.isArray(row.turns)
      && row.turns.every(key => typeof key === "string")), "previous source table lacks turns");
  for (const key of supersedes) {
    if (old.get(key)?.kind === "close") continue;
    const owners = prior.items.filter(row => row.turns.includes(key)).length;
    requireFact(owners > 0, `superseded turn ${key} belongs to no item`);
    requireFact(owners === 1, `superseded turn ${key} belongs to more than one item`);
  }
  const unexecuted = new Set(supersedes);
  const remaining = prior.items.filter(row => row.turns.length === 0 || row.turns.some(key => unexecuted.has(key)))
    .map(({ item, text }) => ({ item, text }));
  const items = tailItems(tail);
  requireFact(input.items.length === items.length && input.items.every((row, i) => row.item === items[i].item),
    "planned items differ from the numbered tail");
  const known = new Set();
  const covered = new Set();
  const next = input.turns.map(turn => {
    requireFact(!old.get(turn.key), `replacement turn key already in the ledger: ${turn.key}`);
    requireFact(turn.inputs.every(key => known.has(key)
      || (old.recordOf(key) === "decision") || (old.recordOf(key) === "turn" && attempted.has(key)
        && !superseded.has(key) && !supersedes.includes(key) && ["ok", "needs-decision"].includes(lastAttempt(key)?.effective_status)
        && !(input.disposition === "replace" && key === raising.key))), "replacement depends on unavailable old work");
    known.add(turn.key);
    covered.add(turn.item);
    const { item, ...record } = turn;
    return { ...record, record: "turn", plan: input.plan, kind: "planned", step: item, parent: null, inherits: null,
      rebinds: null, budget_refs: { recovery_owner: turn.key, decision_owner: turn.key, restart_owner: turn.key },
      amendment_ref: input.key, amendment_item: String(item) };
  });
  requireFact(input.items.every(row => interactive(row.mode) || covered.has(row.item)), "replacement turns omit a tail item");
  requireFact(input.approved_items === undefined || humanApproved,
    "explicitly approved items need the human approval of this tail");
  let derived;
  try {
    const provenance = { plan: input.plan, approvalRef: input.approval_ref, prior, remaining,
      next: input.items.map(({ item, mode }, i) => ({ item, text: items[i].text, mode })) };
    if (!human) derived = derive({ ...provenance, origin: "model" });
    if (human || input.approved_items !== undefined) {
      derived = derive({ ...provenance, origin: "human", approvedItems: input.approved_items });
    }
  } catch (err) { throw new Refusal(`amend-todolist: task provenance: ${err.message}`); }
  const table = { plan: input.plan,
    source: { kind: "tail", file: source, heading_line: null, sha256: digest },
    items: derived.items.map(({ item, text, mode, source: from, evidence: grounds }) => ({ item, text, mode,
      turns: next.filter(turn => turn.amendment_item === String(item)).map(turn => turn.key),
      source: from, evidence: grounds })) };

  const appended = [{ record: "amendment", key: input.key, plan: input.plan, replaces: previous.id,
    after_turn: boundary.turn, parent: adjudicator.key, cause: "todolist", source_file: source,
    source_sha256: digest, supersedes, replacements: next.map(({ key, amendment_item }) => ({ key, amendment_item })) },
  { record: "plan", id: input.plan, replaces: previous.id, after_turn: boundary.turn,
    approval_ref: input.approval_ref, contingency_policy_ref: previous.contingency_policy_ref }, ...next];
  const entries = old.records.map(({ entry }) => entry).concat(appended);
  const closeTurn = api.closeRecord(input.plan, api.nextCloseKey(entries), api.closeInputs(entries), input.close);
  appended.push(closeTurn);
  const eol = body.slice(close - 2, close) === "\r\n" ? "\r\n" : "\n";
  const candidate = body.slice(0, close) + appended.map(row => JSON.stringify(row) + eol).join("") + body.slice(close);
  const candidateLedger = api.readLedger(index, candidate);
  candidateLedger.index();
  api.audit(candidateLedger, evidence);

  const tableFile = path.join(run, `${input.plan}-task-sources.json`);
  const stage = path.join(run, `.amend-${randomUUID()}.tmp`);
  try {
    for (const [file, original] of snapshots) {
      requireFact(fs.lstatSync(file).isFile() && fs.readFileSync(file).equals(original),
        `${path.basename(file)} changed during preparation`);
    }
    fs.writeFileSync(tableFile, JSON.stringify(table) + "\n", { flag: "wx" });
    fs.writeFileSync(stage, candidate, { flag: "wx" });
    fs.renameSync(stage, index);
  } catch (err) {
    if (err instanceof Refusal) throw err;
    throw new Refusal(`amend-todolist: cannot publish plan ${input.plan} (${err.code || "IO"}); do not dispatch or retry`);
  }
  process.stdout.write(`OK amend-todolist plan=${input.plan} first=${next[0].key} close=${closeTurn.key}\n`);
  return 0;
}

module.exports = { apply };
