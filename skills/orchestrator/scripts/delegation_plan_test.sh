#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
script="$root/scripts/delegation_plan.js"
base=$(mktemp -d)
runs_rel=tmp/runs
tmp="$base/ws/$runs_rel/run"
mkdir -p "$tmp"
trap 'rm -rf "$base"' EXIT
if command -v cygpath >/dev/null 2>&1; then
  export MO_SCRIPTS_DIR=$(cygpath -m "$root/scripts")
else
  export MO_SCRIPTS_DIR="$root/scripts"
fi

pass=0

cat > "$tmp/mk.js" <<'EOF'
"use strict";
const fs = require("fs");
const path = require("path");

const ZERO = "0".repeat(64);

function baseTurns() {
  return [
    {
      record: "turn", plan: "r0", key: "01", kind: "planned",
      step: "survey the module layout", parent: null, inherits: null, inputs: [],
      mode: "survey", role: null, effort: "basic", effort_source: "step-model",
      budget_refs: { recovery_owner: "01", decision_owner: "01", restart_owner: "01" },
      rebinds: null, amendment_ref: null,
      selection: {
        source: "runtime", request: "run every step with sonnet",
        scope_ref: "launch prompt: whole run", resolution_ref: "res-01",
        resolved_model: "sonnet", granularity: "harness-ref",
        thinking: { state: "host-inherited" },
      },
      dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
    },
    {
      record: "turn", plan: "r0", key: "02", kind: "planned",
      step: "implement the fix", parent: null, inherits: null, inputs: ["01"],
      mode: "execute", role: null, effort: null, effort_source: "step-model",
      budget_refs: { recovery_owner: "02", decision_owner: "02", restart_owner: "02" },
      rebinds: null, amendment_ref: null,
      selection: {
        source: "skill", request: "(default profile)", scope_ref: "input doc step 2",
        resolution_ref: "res-02", resolved_model: "sonnet", granularity: "harness-ref",
        thinking: { state: "undisclosed" },
      },
      dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
    },
    {
      record: "turn", plan: "r0", key: "03", kind: "planned",
      step: "review the change", parent: null, inherits: null, inputs: ["02"],
      mode: "review-dev", role: null, effort: "pro", effort_source: "inferred-effort",
      budget_refs: { recovery_owner: "03", decision_owner: "03", restart_owner: "03" },
      rebinds: null, amendment_ref: null,
      selection: {
        source: "skill", request: "(default profile)", scope_ref: "input doc step 3",
        resolution_ref: "res-03", resolved_model: null, granularity: "harness-ref",
        thinking: { state: "undisclosed" },
      },
      dispatch_plan: { route: "native-subagent", args: { effort: "pro" } },
    },
  ];
}

function baseEvidence() {
  return {
    approvals: [
      {
        record: "approval", key: "ap1", kind: "user-plan",
        event_ref: "user message: plan approved", parent_approval_ref: null,
        scope: "all three steps",
      },
    ],
    resolutions: [
      {
        record: "resolution", key: "res-01", turn: "01", request: "run every step with sonnet",
        source: "runtime", observed_state: null, candidates: [], match: "exact",
        resolved_model: "sonnet", granularity: "harness-ref",
        thinking: { state: "host-inherited" }, grounds: "published model parameter value",
      },
      {
        record: "resolution", key: "res-02", turn: "02", request: "(default profile)",
        source: "skill", observed_state: "absent", candidates: [], match: "exact",
        resolved_model: "sonnet", granularity: "harness-ref",
        thinking: { state: "undisclosed" }, grounds: "profile pro row",
      },
      {
        record: "resolution", key: "res-03", turn: "03", request: "(default profile)",
        source: "skill", observed_state: "unset", candidates: [], match: "exact",
        resolved_model: null, granularity: "harness-ref",
        thinking: { state: "undisclosed" }, grounds: "profile pro row, effort-bound",
      },
    ],
    policy: [
      {
        record: "route-policy", key: "rp1", route: "native-subagent", state: "available",
        constraints: { nested: false, child_skills: "disabled" }, grounds: "published delegation contract",
      },
      {
        record: "agent", key: "ag-gp", name: "general-purpose", scope: null, effective_scope: null, project_trusted: null,
        source: "user", file: "/a/general-purpose.md", tools: null, disallowedTools: ["Agent"], model: null, description: null,
        state: "found", grounds: "agent listing line",
      },
    ],
  };
}

function baseDelegations() {
  return [
    {
      record: "delegation", id: "d1", owner: "01", owner_kind: "turn", plan: "r0",
      approval_ref: "ap1", resolution_ref: "res-01", policy_ref: "rp1",
      route: "native-subagent", actual_selection_args: { model: "sonnet" },
      call_ref: "task-01", reported_model: "sonnet", reported_thinking: null,
    },
    {
      record: "attempt", turn: "01", attempt: 1, delegation_id: "d1",
      reported_status: "ok", effective_status: "ok", file: "01-survey.md",
    },
    {
      record: "delegation", id: "d2", owner: "02", owner_kind: "turn", plan: "r0",
      approval_ref: "ap1", resolution_ref: "res-02", policy_ref: "rp1",
      route: "native-subagent", actual_selection_args: { model: "sonnet" },
      call_ref: "task-02", reported_model: "sonnet", reported_thinking: null,
    },
    {
      record: "attempt", turn: "02", attempt: 1, delegation_id: "d2",
      reported_status: "ok", effective_status: "ok", file: "02-execute.md",
    },
  ];
}

function buildHumanDecisionTurn(kind, fields) {
  const built = buildRebind();
  const raising = findRecord(built, "turn", "key", "02");
  const resolution = built.evidence.resolutions.find((r) => r.key === raising.selection.resolution_ref);
  built.evidence.resolutions.push({ ...deepCopy(resolution), key: "res-02b", turn: "02b" });
  built.ledger.push({ record: "decision", key: "02a", parent: "02", decider: "human", file: "02a-decision.md" });
  built.ledger.push({
    record: "turn", plan: "r0", key: "02b", kind,
    step: "re-run the step with the human answer", parent: "02a", inherits: "02", inputs: ["02", "02a"],
    mode: raising.mode, role: raising.role, effort: raising.effort, effort_source: "inherited",
    budget_refs: { recovery_owner: "02", decision_owner: "02", restart_owner: "02b" },
    rebinds: null, amendment_ref: null,
    selection: { ...deepCopy(raising.selection), resolution_ref: "res-02b" },
    dispatch_plan: deepCopy(raising.dispatch_plan),
    ...fields,
  });
  return built;
}

function buildBase() {
  const turns = baseTurns();
  const evidence = baseEvidence();
  const ledger = [
    { record: "contract", version: "mo-delegation-v2" },
    { record: "plan", id: "r0", replaces: null, after_turn: null, approval_ref: "ap1", contingency_policy_ref: null },
    ...turns,
    ...baseDelegations(),
  ];
  return { ledger, evidence };
}

function buildRebind() {
  const base = buildBase();
  const ledger = [...base.ledger];
  const evidence = base.evidence;
  const raising = {
    record: "turn", plan: "r0", key: "04", kind: "planned",
    step: "run the planned check", parent: null, inherits: null, inputs: ["02"],
    mode: "execute", role: null, effort: "pro", effort_source: "inferred-effort",
    budget_refs: { recovery_owner: "04", decision_owner: "04", restart_owner: "04" },
    rebinds: null, amendment_ref: null,
    selection: {
      source: "skill", request: "(default profile)", scope_ref: "input doc step 4",
      resolution_ref: "res-04", resolved_model: "sonnet", granularity: "harness-ref",
      thinking: { state: "undisclosed" },
    },
    dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
  };
  ledger.push(raising);
  ledger.push({
    record: "delegation", id: "d4", owner: "04", owner_kind: "turn", plan: "r0",
    approval_ref: "ap1", resolution_ref: "res-04", policy_ref: "rp1",
    route: "native-subagent", actual_selection_args: { model: "sonnet" },
    call_ref: "task-04", reported_model: "sonnet", reported_thinking: null,
  });
  ledger.push({
    record: "attempt", turn: "04", attempt: 1, delegation_id: "d4",
    reported_status: "ok", effective_status: "ok", file: "04-execute.md",
  });
  const staleTurn = {
    record: "turn", plan: "r0", key: "04a", kind: "decision-turn",
    step: "adjudicate the fork raised by step 4", parent: "04", inherits: null, inputs: ["04"],
    mode: "review-dev", role: null, effort: "ultra", effort_source: "policy-effort",
    budget_refs: { recovery_owner: "04", decision_owner: "04", restart_owner: "04a" },
    rebinds: null, amendment_ref: null,
    selection: {
      source: "skill", request: "(default profile)", scope_ref: "decision insertion policy",
      resolution_ref: "res-04a", resolved_model: "sonnet", granularity: "harness-ref",
      thinking: { state: "undisclosed" },
    },
    dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
  };
  ledger.push(staleTurn);
  ledger.push({
    record: "delegation", id: "d5", owner: "04a", owner_kind: "turn", plan: "r0",
    approval_ref: "da1", resolution_ref: "res-04a", policy_ref: "rp1",
    route: "native-subagent", actual_selection_args: { model: "sonnet" },
    call_ref: "task-04a", reported_model: null, reported_thinking: null,
  });
  ledger.push({
    record: "attempt", turn: "04a", attempt: 1, delegation_id: "d5",
    reported_status: null, effective_status: "stale-plan", file: "-",
  });
  evidence.resolutions.push({
    record: "resolution", key: "res-04", turn: "04", request: "(default profile)",
    source: "skill", observed_state: "unset", candidates: [], match: "exact",
    resolved_model: "sonnet", granularity: "harness-ref",
    thinking: { state: "undisclosed" }, grounds: "profile pro row",
  });
  evidence.resolutions.push({
    record: "resolution", key: "res-04a", turn: "04a", request: "(default profile)",
    source: "skill", observed_state: "unset", candidates: [], match: "exact",
    resolved_model: "sonnet", granularity: "harness-ref",
    thinking: { state: "undisclosed" }, grounds: "profile ultra row",
  });
  evidence.resolutions.push({
    record: "resolution", key: "res-03b", turn: "03b", request: "(default profile)",
    source: "skill", observed_state: "unset", candidates: [], match: "exact",
    resolved_model: null, granularity: "harness-ref",
    thinking: { state: "undisclosed" }, grounds: "profile pro row, effort-bound",
  });
  const tailPlannedSelection = deepCopy(findTurn(ledger, "03").selection);
  tailPlannedSelection.resolution_ref = "res-03b";
  const rebindTurn = {
    record: "turn", plan: "r1", key: "04b", kind: "decision-turn",
    step: "adjudicate the fork raised by step 4", parent: "04", inherits: null, inputs: ["04"],
    mode: "review-dev", role: null, effort: "ultra", effort_source: "policy-effort",
    budget_refs: { recovery_owner: "04", decision_owner: "04", restart_owner: "04a" },
    rebinds: "04a", amendment_ref: "amend-1", amendment_item: "2",
    selection: {
      source: "runtime", request: "use opus for the decision",
      scope_ref: "user approval of the rebind", resolution_ref: "res-04b",
      resolved_model: "opus", granularity: "harness-ref",
      thinking: { state: "undisclosed" },
    },
    dispatch_plan: { route: "native-subagent", args: { model: "opus" } },
  };
  const stale = findTurn(ledger, "04a");
  const tailPlanned = {
    record: "turn", plan: "r1", key: "03b", kind: "planned",
    step: findTurn(ledger, "03").step, parent: null, inherits: null, inputs: [],
    mode: "review-dev", role: null, effort: "pro", effort_source: "inferred-effort",
    budget_refs: deepCopy(findTurn(ledger, "03").budget_refs),
    rebinds: "03", amendment_ref: "amend-1", amendment_item: "1",
    selection: tailPlannedSelection,
    dispatch_plan: deepCopy(findTurn(ledger, "03").dispatch_plan),
  };
  const newPlanTurns = [tailPlanned, rebindTurn];
  ledger.push({ record: "amendment", key: "amend-1", plan: "r1", replaces: "r0", after_turn: "04", parent: null, cause: "model-resolution", source_file: "amend-tail.md", source_sha256: "a".repeat(64), supersedes: ["03", "04a"], replacements: [{ key: "03b", amendment_item: "1" }, { key: "04b", amendment_item: "2" }] });
  ledger.push({ record: "plan", id: "r1", replaces: "r0", after_turn: "04", approval_ref: "ap2", contingency_policy_ref: null });
  ledger.push(tailPlanned);
  ledger.push(rebindTurn);
  ledger.push({
    record: "delegation", id: "d6", owner: "04b", owner_kind: "turn", plan: "r1",
    approval_ref: "ap2", resolution_ref: "res-04b", policy_ref: "rp1",
    route: "native-subagent", actual_selection_args: { model: "opus" },
    call_ref: "task-04b", reported_model: "opus", reported_thinking: null,
  });
  ledger.push({
    record: "attempt", turn: "04b", attempt: 1, delegation_id: "d6",
    reported_status: "ok", effective_status: "ok", file: "04b-decision.md",
  });
  evidence.resolutions.push({
    record: "resolution", key: "res-04b", turn: "04b", request: "use opus for the decision",
    source: "runtime", observed_state: null, candidates: [], match: "exact",
    resolved_model: "opus", granularity: "harness-ref",
    thinking: { state: "undisclosed" }, grounds: "user-designated model reference",
  });
  evidence.approvals.push({
    record: "approval", key: "ap2", kind: "user-plan",
    event_ref: "user message: rebind approved", parent_approval_ref: null,
    scope: "replaced tail",
  });
  ledger[1].after_turn = null;
  ledger[1].contingency_policy_ref = "cp1";
  evidence.approvals.push({
    record: "contingency", key: "cp1",
    allowed_kinds: ["recovery-debug", "recovery-reexecute", "decision-turn", "decision-rerun"],
    origin_turn: "04",
    mode_policy: "inserted review-dev for forks; debug for failures",
    effort_policy: "ultra for debug and decision; inherits otherwise",
    model_binding: "inherits unless the insertion's own request resolves otherwise",
    scope: "the letter sequence of turn 04",
    tool_constraints: "unchanged from the plan",
    caps: "the existing per-origin caps",
  });
  evidence.approvals.push({
    record: "approval", key: "da1", kind: "derived",
    event_ref: null, parent_approval_ref: "ap1",
    scope: "the 04a insertion", contingency_ref: "cp1",
  });
  return { ledger, evidence };
}

function buildRebindChain() {
  const built = buildRebind();
  built.ledger = built.ledger.filter((r) => !(r.record === "delegation" && r.id === "d6" || r.record === "attempt" && r.delegation_id === "d6"));
  const chained = (key, from, item) => {
    const old = findTurn(built.ledger, from);
    return { ...deepCopy(old), plan: "r2", key, rebinds: from, amendment_ref: "amend-2", amendment_item: item,
      selection: { ...deepCopy(old.selection), resolution_ref: `res-${key}` } };
  };
  built.ledger.push(
    { record: "amendment", key: "amend-2", plan: "r2", replaces: "r1", after_turn: "04", parent: null, cause: "model-resolution", source_file: "amend-tail-2.md", source_sha256: "e".repeat(64), supersedes: ["03b", "04b"], replacements: [{ key: "03c", amendment_item: "1" }, { key: "04c", amendment_item: "2" }] },
    { record: "plan", id: "r2", replaces: "r1", after_turn: "04", approval_ref: "ap3", contingency_policy_ref: null },
    chained("03c", "03b", "1"),
    chained("04c", "04b", "2"),
  );
  for (const [key, from] of [["03c", "res-03b"], ["04c", "res-04b"]]) {
    built.evidence.resolutions.push({ ...deepCopy(built.evidence.resolutions.find((r) => r.key === from)), key: `res-${key}`, turn: key });
  }
  built.evidence.approvals.push({
    record: "approval", key: "ap3", kind: "user-plan",
    event_ref: "user message: second rebind approved", parent_approval_ref: null,
    scope: "replaced tail",
  });
  return built;
}

function buildDecisionAmend(rerun) {
  const built = buildBase();
  const { ledger, evidence } = built;
  const raising = findTurn(ledger, "02");
  const raisingAttempt = findRecord(built, "attempt", "turn", "02");
  raisingAttempt.reported_status = "needs-decision";
  raisingAttempt.effective_status = "needs-decision";
  ledger[1].contingency_policy_ref = "cp1";
  const tailSha = "c".repeat(64);
  evidence.approvals.push(
    {
      record: "contingency", key: "cp1",
      allowed_kinds: ["recovery-debug", "recovery-reexecute", "decision-turn", "decision-rerun"],
      origin_turn: "02",
      mode_policy: "inserted review-dev for forks; debug for failures",
      effort_policy: "ultra for debug and decision; inherits otherwise",
      model_binding: "inherits unless the insertion's own request resolves otherwise",
      scope: "the letter sequence of turn 02",
      tool_constraints: "unchanged from the plan",
      caps: "the existing per-origin caps; at most 2 amendments from decision turns per run",
    },
    {
      record: "approval", key: "da1", kind: "derived",
      event_ref: null, parent_approval_ref: "ap1",
      scope: "the 02a insertion", contingency_ref: "cp1",
    },
  );
  const cloneResolution = (key, turnKey, from) => {
    evidence.resolutions.push({ ...deepCopy(evidence.resolutions.find((r) => r.key === from)), key, turn: turnKey });
  };
  const launch = (turn, id, approvalRef, file) => {
    ledger.push({
      record: "delegation", id, owner: turn.key, owner_kind: "turn", plan: turn.plan,
      approval_ref: approvalRef, resolution_ref: turn.selection.resolution_ref, policy_ref: "rp1",
      route: turn.dispatch_plan.route, actual_selection_args: deepCopy(turn.dispatch_plan.args),
      call_ref: `task-${turn.key}`, reported_model: turn.selection.resolved_model, reported_thinking: null,
    });
    ledger.push({
      record: "attempt", turn: turn.key, attempt: 1, delegation_id: id,
      reported_status: "ok", effective_status: "ok", file,
    });
  };
  const decisionTurn = {
    record: "turn", plan: "r0", key: "02a", kind: "decision-turn",
    step: "adjudicate the fork raised by step 2", parent: "02", inherits: null, inputs: ["02"],
    mode: "review-dev", role: null, effort: "ultra", effort_source: "policy-effort",
    budget_refs: { recovery_owner: "02", decision_owner: "02", restart_owner: "02a" },
    rebinds: null, amendment_ref: null,
    selection: {
      source: "skill", request: "(default profile)", scope_ref: "decision insertion policy",
      resolution_ref: "res-02a", resolved_model: "sonnet", granularity: "harness-ref",
      thinking: { state: "undisclosed" },
    },
    dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
  };
  ledger.push(decisionTurn);
  evidence.resolutions.push({
    record: "resolution", key: "res-02a", turn: "02a", request: "(default profile)",
    source: "skill", observed_state: "unset", candidates: [], match: "exact",
    resolved_model: "sonnet", granularity: "harness-ref",
    thinking: { state: "undisclosed" }, grounds: "profile ultra row",
  });
  launch(decisionTurn, "d5", "da1", "02a-review-dev.md");
  let boundary = "02a";
  let firstInput = "02";
  if (rerun) {
    const rerunTurn = {
      record: "turn", plan: "r0", key: "02b", kind: "decision-rerun",
      step: "re-run the forked step with the adjudication", parent: "02a", inherits: "02", inputs: ["02", "02a"],
      mode: raising.mode, role: raising.role, effort: raising.effort, effort_source: "inherited",
      budget_refs: { recovery_owner: "02", decision_owner: "02", restart_owner: "02b" },
      rebinds: null, amendment_ref: null,
      selection: { ...deepCopy(raising.selection), resolution_ref: "res-02b" },
      dispatch_plan: deepCopy(raising.dispatch_plan),
    };
    ledger.push(rerunTurn);
    cloneResolution("res-02b", "02b", "res-02");
    evidence.approvals.push({
      record: "approval", key: "da1b", kind: "derived",
      event_ref: null, parent_approval_ref: "ap1",
      scope: "the 02b insertion", contingency_ref: "cp1",
    });
    launch(rerunTurn, "d6", "da1b", "02b-execute.md");
    boundary = "02b";
    firstInput = "02b";
  }
  ledger.push({
    record: "amendment", key: "amend-1", plan: "r1", replaces: "r0", after_turn: boundary, parent: "02a",
    cause: "todolist", source_file: "02a-review-dev-tail.md", source_sha256: tailSha,
    supersedes: ["03"],
    replacements: [{ key: "04", amendment_item: "1" }, { key: "05", amendment_item: "2" }],
  });
  ledger.push({ record: "plan", id: "r1", replaces: "r0", after_turn: boundary, approval_ref: "da2", contingency_policy_ref: "cp1" });
  evidence.approvals.push({
    record: "approval", key: "da2", kind: "derived",
    event_ref: `decision turn 02a: tail sha256 ${tailSha}`, parent_approval_ref: "ap1",
    scope: "the replaced tail",
  });
  const amended = (from, key, item, resolutionRef, inputs) => ({
    ...deepCopy(from), plan: "r1", key, inputs,
    budget_refs: { recovery_owner: key, decision_owner: key, restart_owner: key },
    amendment_ref: "amend-1", amendment_item: item,
    selection: { ...deepCopy(from.selection), resolution_ref: resolutionRef },
  });
  const added = amended(findTurn(ledger, "02"), "04", "1", "res-04", [firstInput, "02a"]);
  added.step = "run the check the adjudication added";
  const kept = amended(findTurn(ledger, "03"), "05", "2", "res-05", ["04"]);
  ledger.push(added, kept);
  cloneResolution("res-04", "04", "res-02");
  cloneResolution("res-05", "05", "res-03");
  launch(added, "d7", "da2", "04-execute.md");
  launch(kept, "d8", "da2", "05-review-dev.md");
  return built;
}

function buildHumanDecisionAmend() {
  const built = buildDecisionAmend(false);
  const adjudicated = (r) => (r.record === "turn" && r.key === "02a")
    || (r.record === "delegation" && r.id === "d5")
    || (r.record === "attempt" && r.delegation_id === "d5");
  const at = built.ledger.findIndex(adjudicated);
  built.ledger = built.ledger.filter((r) => !adjudicated(r));
  built.ledger.splice(at, 0, { record: "decision", key: "02a", parent: "02", decider: "human", file: "02a-decision.md" });
  built.evidence.resolutions = built.evidence.resolutions.filter((r) => r.key !== "res-02a");
  const amendment = findRecord(built, "amendment", "key", "amend-1");
  amendment.after_turn = "02";
  findRecord(built, "plan", "id", "r1").after_turn = "02";
  Object.assign(findRecord({ ledger: built.evidence.approvals }, "approval", "key", "da2"), {
    kind: "user-plan", parent_approval_ref: null,
    event_ref: `user message: decision 02a, tail sha256 ${amendment.source_sha256}`,
  });
  return built;
}

function addDerived(built, key, kind, step) {
  const template = findTurn(built.ledger, "02a");
  const dynamic = kind !== "planned";
  const origin = key.replace(/[a-z]+$/, "");
  const ref = `res-${key}`;
  built.ledger.push({
    ...deepCopy(template), plan: "r1", key, kind, step,
    parent: dynamic ? "02" : null, inputs: dynamic ? ["02"] : [],
    budget_refs: { recovery_owner: dynamic ? origin : key, decision_owner: dynamic ? origin : key, restart_owner: key },
    selection: { ...deepCopy(template.selection), resolution_ref: ref },
  });
  built.evidence.resolutions.push({ ...deepCopy(built.evidence.resolutions.find((r) => r.key === "res-02a")), key: ref, turn: key });
}

function dropSourceTables() {
  for (const name of fs.readdirSync(".")) {
    if (name.endsWith("-task-sources.json")) fs.rmSync(name, { recursive: true, force: true });
  }
}

function findTurn(ledger, key) {
  return ledger.find((r) => r.record === "turn" && r.key === key);
}

function closeRequest(key) {
  return {
    selection: { source: "skill", request: "(default profile)", scope_ref: "close turn", resolution_ref: `res-${key}`,
      resolved_model: "sonnet", granularity: "harness-ref", thinking: { state: "undisclosed" } },
    dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
    deadline: 1800,
  };
}

function closeResolution(key) {
  return { record: "resolution", key: `res-${key}`, turn: key, request: "(default profile)", source: "skill",
    observed_state: "absent", candidates: [], match: "exact", resolved_model: "sonnet", granularity: "harness-ref",
    thinking: { state: "undisclosed" }, grounds: "profile pro row" };
}

// Gives every plan of a fixture ledger the close turn append-close and
// amend-todolist write; an amendment supersedes the close of the plan it replaces.
function withCloses(built, first) {
  const ledger = built.ledger;
  if (built.noCloses || ledger.some((r) => r.record === "turn" && r.kind === "close")) return built;
  let number = first ?? Math.max(0, ...ledger.filter((r) => r.record === "turn").map((r) => Number((/^([0-9]+)/.exec(r.key) || [0, 0])[1]))) + 1;
  for (const plan of ledger.filter((r) => r.record === "plan")) {
    const own = ledger.filter((r) => r.record === "turn" && r.plan === plan.id && r.kind === "planned");
    const position = ledger.indexOf(own.length > 0 ? own[own.length - 1] : plan) + 1;
    const key = String(number).padStart(2, "0");
    number += 1;
    const before = ledger.slice(0, position);
    const superseded = new Set(before.filter((r) => r.record === "amendment").flatMap((r) => r.supersedes || []));
    const inputs = before.filter((r) => r.record === "turn" && r.kind === "planned").map((r) => r.key).filter((k) => !superseded.has(k));
    const request = closeRequest(key);
    ledger.splice(position, 0, { record: "turn", plan: plan.id, key, kind: "close", step: null, parent: null, inherits: null, inputs,
      mode: "review-process", effort: "pro", effort_source: "policy-effort",
      budget_refs: { recovery_owner: key, decision_owner: key, restart_owner: key }, rebinds: null, amendment_ref: null, ...request });
    for (const amendment of ledger.filter((r) => r.record === "amendment" && r.replaces === plan.id)) {
      if (Array.isArray(amendment.supersedes)) amendment.supersedes.push(key);
    }
    built.evidence.resolutions.push(closeResolution(key));
  }
  return built;
}

let stampOff = false;

function stamp(records) {
  if (stampOff) return records;
  return records.map((r) => ((r.record === "turn" || r.record === "delegation") && r.deadline === undefined ? { ...r, deadline: 1800 } : r));
}

function writeJsonl(name, records) {
  fs.writeFileSync(name, stamp(records).map((r) => JSON.stringify(r)).join("\n") + "\n");
}
function runsDir() {
  return path.dirname(process.cwd());
}
function clearSiblings() {
  for (const name of fs.readdirSync(runsDir())) {
    if (name !== path.basename(process.cwd())) fs.rmSync(path.join(runsDir(), name), { recursive: true, force: true });
  }
}
function sibling(name, options = {}) {
  const { sha = "d".repeat(64), plan = "s0", approvalRef = "sap", approved = true, approvalKey = approvalRef, table = true,
    ledger = "v2", amended = false, taskflowLine = null, from = null } = options;
  const dir = path.join(runsDir(), name);
  fs.mkdirSync(dir);
  const records = [{ record: "contract", version: ledger === "v1" ? "adaptive-effort-v1" : "mo-delegation-v2" },
    { record: "plan", id: plan, replaces: null, after_turn: null, approval_ref: approvalRef, contingency_policy_ref: null }];
  if (amended) records.push({ record: "plan", id: "s1", replaces: plan, after_turn: "01", approval_ref: "sap2", contingency_policy_ref: null });
  const head = taskflowLine === null ? "" : `${taskflowLine}\n`;
  fs.writeFileSync(path.join(dir, "index.md"), ledger === "none" ? "# prose only, no ledger\n"
    : `${head}# Run index\n\n\`\`\`jsonl\n${records.map((r) => JSON.stringify(r)).join("\n")}\n\`\`\`\n`);
  const tableOf = (id, digest, ref) => JSON.stringify({ plan: id, source: { kind: "document", file: "/x/todolist.md", heading_line: 0, sha256: digest, ...(from === null || id !== plan ? {} : { from }) },
    items: [{ item: 1, text: "a", mode: "survey", turns: ["01"], source: "user", evidence: { approvalRef: ref } }] });
  if (table) fs.writeFileSync(path.join(dir, `${plan}-task-sources.json`), tableOf(plan, sha, approvalRef));
  if (amended) fs.writeFileSync(path.join(dir, "s1-task-sources.json"), tableOf("s1", "9".repeat(64), "sap2"));
  if (approved) {
    fs.writeFileSync(path.join(dir, "approvals.jsonl"), JSON.stringify({ record: "approval", key: approvalKey, kind: "user-plan",
      event_ref: "user message: plan approved", parent_approval_ref: null, scope: "all steps" }) + "\n");
  }
  return dir.split(path.sep).join("/");
}

function piCall(ref) {
  return { agent: "general-purpose", task: "Task: run the step", expectedResolution: ref, nested: false, timeout: 1800 };
}

function ccCall(model) {
  return { description: "run the step", prompt: "Task: run the step", subagent_type: "general-purpose", model, run_in_background: true };
}

function emit(built, calls = {}) {
  withCloses(built);
  for (const name of fs.readdirSync(".")) {
    if (name.endsWith("-remaining.md")) fs.rmSync(name, { recursive: true, force: true });
  }
  writeJsonl("ledger.jsonl", built.ledger);
  writeJsonl("approvals.jsonl", built.evidence.approvals);
  writeJsonl("resolutions.jsonl", built.evidence.resolutions);
  writeJsonl("policy.jsonl", built.evidence.policy);
  fs.writeFileSync("pi.json", JSON.stringify(piCall(calls.ref || "host-ref-x")));
  fs.writeFileSync("cc.json", JSON.stringify(ccCall(calls.model || "sonnet")));
}

function deepCopy(v) {
  return JSON.parse(JSON.stringify(v));
}

let agentSeq = 0;

function agentRecord(fields) {
  agentSeq += 1;
  return {
    record: "agent", key: `ag${agentSeq}`, name: "reviewer", scope: null, effective_scope: null, project_trusted: null,
    source: "user", file: "/a/agent.md", tools: null, disallowedTools: null, model: null, description: null,
    state: "found", grounds: "resolve result agent", ...fields,
  };
}

function notFoundRecord(fields) {
  return agentRecord({
    source: null, file: null, effective_scope: null, project_trusted: null, state: "not-found",
    grounds: "resolve failed: Unknown agent", ...fields,
  });
}

function findRecord(built, record, keyField, keyValue) {
  return built.ledger.find((r) => r.record === record && r[keyField] === keyValue);
}

function buildCloseRun() {
  const built = buildBase();
  const parent = findTurn(built.ledger, "03");
  delete parent.role;
  Object.assign(parent, { mode: null, effort: null, effort_source: null, selection: null, dispatch_plan: { route: "parent" }, deadline: null });
  built.evidence.resolutions = built.evidence.resolutions.filter((r) => r.key !== "res-03");
  built.ledger.push({ record: "attempt", turn: "03", attempt: 1, delegation_id: null, reported_status: null, effective_status: "ok", file: "03-parent.md" });
  withCloses(built);
  built.ledger.push({ record: "delegation", id: "d4", owner: "04", owner_kind: "turn", plan: "r0", approval_ref: "ap1", resolution_ref: "res-04",
    policy_ref: "rp1", route: "native-subagent", actual_selection_args: { model: "sonnet" }, call_ref: "task-04", reported_model: "sonnet", reported_thinking: null },
  { record: "attempt", turn: "04", attempt: 1, delegation_id: "d4", reported_status: "ok", effective_status: "ok", file: "04-review-process.md" });
  return built;
}

function writeCloseSources() {
  const row = (item, text, mode, turns) => ({ item, text, mode, turns, source: "user", evidence: { approvalRef: "ap1" } });
  fs.writeFileSync("r0-task-sources.json", JSON.stringify({ plan: "r0", source: { kind: "document", file: "/x/todolist.md", heading_line: 0, sha256: "d".repeat(64) },
    items: [row(1, "survey the module layout", "survey", ["01"]), row(2, "implement the fix", "execute", ["02"]), row(3, "commit the change", null, ["03"])] }));
}

function closeTailRound(report, plan, next, amendKey, key) {
  const closeKey = report.slice(0, 2);
  const items = JSON.parse(fs.readFileSync(`${plan}-task-sources.json`, "utf8")).items.map((row) => `- ${row.item}: ${row.item === 1 ? "open" : "done"}`);
  fs.writeFileSync(report, ["## Items", ...items, "## Open", "- O1 [item 1] the step is not done (evidence: x.md)", ""].join("\n"));
  const tailFile = report.replace(/\.md$/, "-tail.md");
  const tail = `1. finish the step left open by close ${closeKey}\n`;
  fs.writeFileSync(tailFile, tail);
  const hash = require("node:crypto").createHash("sha256").update(tail).digest("hex");
  const approvals = fs.readFileSync("approvals.jsonl", "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));
  const parentApproval = { r0: "ap1" }[plan] ?? `ap-${plan}`;
  approvals.push({ record: "approval", key: `ap-${next}`, kind: "derived", event_ref: `close ${closeKey}: tail sha256 ${hash}`, parent_approval_ref: parentApproval, scope: "the close tail" });
  fs.writeFileSync("approvals.jsonl", approvals.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const closeNext = String(Number(key) + 1).padStart(2, "0");
  const resolutions = fs.readFileSync("resolutions.jsonl", "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));
  resolutions.push({ ...closeResolution(key) }, closeResolution(closeNext));
  fs.writeFileSync("resolutions.jsonl", resolutions.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const request = closeRequest(key);
  fs.writeFileSync("close-tail-request.json", JSON.stringify({ plan: next, replaces: plan, key: amendKey, raising: null, parent: closeKey, after_turn: closeKey,
    disposition: "continue", approval_ref: `ap-${next}`, source_file: tailFile, source_sha256: hash, items: [{ item: 1, mode: "execute" }],
    turns: [{ key, item: 1, inputs: [closeKey], mode: "execute", effort: "pro", effort_source: "inferred-effort", selection: request.selection,
      dispatch_plan: request.dispatch_plan, deadline: 1800 }], close: closeRequest(closeNext), close_line: "close: open=1; tail=written" }));
}

function closeAnswerRound(closeKey, plan, next, amendKey, key) {
  const source = `${closeKey}a-decision.md`;
  const tail = "1. do the work the user asked for\n";
  fs.writeFileSync(source, "## Amended todolist tail\n" + tail);
  const hash = require("node:crypto").createHash("sha256").update(tail).digest("hex");
  const approvals = fs.readFileSync("approvals.jsonl", "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));
  approvals.push({ record: "approval", key: `ap-${next}`, kind: "user-plan", event_ref: `decision ${closeKey}a: tail sha256 ${hash}`, parent_approval_ref: null, scope: "the answer on the close" });
  fs.writeFileSync("approvals.jsonl", approvals.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const closeNext = String(Number(key) + 1).padStart(2, "0");
  const resolutions = fs.readFileSync("resolutions.jsonl", "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line));
  resolutions.push(closeResolution(key), closeResolution(closeNext));
  fs.writeFileSync("resolutions.jsonl", resolutions.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const request = closeRequest(key);
  fs.writeFileSync("close-answer-request.json", JSON.stringify({ plan: next, replaces: plan, key: amendKey, raising: null, parent: `${closeKey}a`, after_turn: closeKey,
    disposition: "continue", approval_ref: `ap-${next}`, source_file: source, source_sha256: hash, items: [{ item: 1, mode: "execute" }],
    turns: [{ key, item: 1, inputs: [`${closeKey}a`], mode: "execute", effort: "pro", effort_source: "inferred-effort", selection: request.selection,
      dispatch_plan: request.dispatch_plan, deadline: 1800 }], close: closeRequest(closeNext) }));
}

const scenarios = {
  base() {
    emit(buildBase());
  },
  rebind() {
    emit(buildRebind(), { model: "opus" });
    fs.writeFileSync("04a-remaining.md", "1. review the change\n");
  },
  "dispatch-no-remaining"() {
    emit(buildRebind(), { model: "opus" });
  },
  "dispatch-own-remaining"() {
    emit(buildRebind(), { model: "opus" });
    fs.writeFileSync("04b-remaining.md", "1. review the change\n");
  },
  "dispatch-remaining-dir"() {
    emit(buildRebind(), { model: "opus" });
    fs.mkdirSync("04a-remaining.md");
  },
  "rebind-chain"() {
    emit(buildRebindChain(), { model: "opus" });
    for (const key of process.argv.slice(3)) fs.writeFileSync(`${key}-remaining.md`, "1. review the change\n");
  },
  "decision-remaining"() {
    emit(buildDecisionAmend(false));
    for (const key of process.argv.slice(3)) fs.writeFileSync(`${key}-remaining.md`, "1. review the change\n");
  },
  "dispatch-calls"() {
    emit(buildBase());
    const pi = piCall("host-ref-x");
    const cc = ccCall("sonnet");
    const { timeout, ...piNoTimeout } = pi;
    const files = {
      "call-not-json.json": "{not json",
      "call-array.json": [pi],
      "call-empty.json": {},
      "call-old.json": { turn: "03", route: "native-subagent", args: { effort: "pro" } },
      "call-mixed.json": { ...pi, model: "sonnet" },
      "call-pi-extra.json": { ...pi, turn: "03" },
      "call-pi-no-timeout.json": piNoTimeout,
      "call-pi-nested.json": { ...pi, nested: true },
      "call-pi-timeout-text.json": { ...pi, timeout: "1800" },
      "call-pi-scope.json": { ...pi, agentScope: "project" },
      "call-pi-other-agent.json": { ...pi, agent: "reviewer" },
      "call-pi-bad-scope.json": { ...pi, agentScope: "global" },
      "call-cc-type.json": { ...cc, subagent_type: "Explore" },
      "call-cc-foreground.json": { ...cc, run_in_background: false },
      "call-cc-model-number.json": { ...cc, model: 5 },
      "dispatch.json": { turn: "03", route: "native-subagent", args: { effort: "pro" } },
    };
    for (const [name, body] of Object.entries(files)) {
      fs.writeFileSync(name, typeof body === "string" ? body : JSON.stringify(body));
    }
    fs.rmSync("call-absent.json", { force: true });
  },
  "dispatch-blocked"() {
    const built = buildBase();
    const turn = findTurn(built.ledger, "03");
    built.ledger.push({
      record: "delegation", id: "d3", owner: "03", owner_kind: "turn", plan: "r0",
      approval_ref: "ap1", resolution_ref: "res-03", policy_ref: "rp1",
      route: "native-subagent", actual_selection_args: deepCopy(turn.dispatch_plan.args),
      call_ref: "task-03", reported_model: null, reported_thinking: null,
    }, {
      record: "attempt", turn: "03", attempt: 1, delegation_id: "d3",
      reported_status: null, effective_status: "blocked", file: "-",
    });
    emit(built);
  },
  "v1-ledger"() {
    const built = buildBase();
    built.ledger[0] = { record: "contract", version: "adaptive-effort-v1" };
    emit(built);
  },
  corrupt() {
    const built = buildBase();
    const lines = stamp(built.ledger).map((r) => JSON.stringify(r));
    lines.splice(3, 0, "{not json");
    fs.writeFileSync("ledger.jsonl", lines.join("\n") + "\n");
    writeJsonl("approvals.jsonl", built.evidence.approvals);
    writeJsonl("resolutions.jsonl", built.evidence.resolutions);
    writeJsonl("policy.jsonl", built.evidence.policy);
  },
  "extra-key"() {
    const built = buildBase();
    findRecord(built, "turn", "key", "01").model = "sonnet";
    emit(built);
  },
  "missing-key"() {
    const built = buildBase();
    delete findRecord(built, "turn", "key", "01").effort_source;
    emit(built);
  },
  "rebind-kind"() {
    const built = buildRebind();
    findRecord(built, "turn", "key", "04b").kind = "recovery-debug";
    emit(built);
  },
  "rebind-budget"() {
    const built = buildRebind();
    findRecord(built, "turn", "key", "04b").budget_refs.restart_owner = "04b";
    emit(built);
  },
  "rebind-parent"() {
    const built = buildRebind();
    findRecord(built, "turn", "key", "04b").parent = "04a";
    emit(built);
  },
  "rebind-cycle"() {
    const built = buildRebind();
    const staleStep = findRecord(built, "turn", "key", "04a").step;
    const staleBudget = deepCopy(findRecord(built, "turn", "key", "04a").budget_refs);
    const cycleA = {
      record: "turn", plan: "r1", key: "90a", kind: "decision-turn",
      step: staleStep, parent: "04", inherits: null, inputs: [],
      mode: "review-dev", role: null, effort: "ultra", effort_source: "policy-effort",
      budget_refs: deepCopy(staleBudget), rebinds: "90b", amendment_ref: "amend-1", amendment_item: "9a",
      selection: deepCopy(findRecord(built, "turn", "key", "04a").selection),
      dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
    };
    const cycleB = deepCopy(cycleA);
    cycleB.key = "90b";
    cycleB.rebinds = "90a";
    cycleB.amendment_item = "9b";
    cycleB.plan = "r0";
    built.ledger.push(cycleA, cycleB);
    emit(built);
  },
  "rebind-branch"() {
    const built = buildRebind();
    const staleTurn = findRecord(built, "turn", "key", "04a");
    for (const key of ["91a", "91b"]) {
      const branch = deepCopy(staleTurn);
      branch.key = key;
      branch.plan = "r1";
      branch.rebinds = "04a";
      branch.amendment_ref = "amend-1";
      branch.amendment_item = key;
      built.ledger.push(branch);
    }
    emit(built);
  },
  "decision-rerun-human-parent"() {
    emit(buildHumanDecisionTurn("decision-rerun", {}));
  },
  "decision-parent-reexecute"() {
    emit(buildHumanDecisionTurn("recovery-reexecute", {}));
  },
  "decision-parent-wrong-kind"() {
    emit(buildHumanDecisionTurn("recovery-debug", { inputs: ["02"] }));
  },
  "decision-input-planned"() {
    const built = buildBase();
    built.ledger.push({ record: "decision", key: "02a", parent: "02", decider: "human", file: "02a-decision.md" });
    findRecord(built, "turn", "key", "03").inputs.push("02a");
    emit(built);
  },
  "decision-rerun-inherits-decision"() {
    emit(buildHumanDecisionTurn("decision-rerun", { inherits: "02a" }));
  },
  "planned-parent"() {
    const built = buildBase();
    findRecord(built, "turn", "key", "01").parent = "02";
    emit(built);
  },
  "dynamic-orphan"() {
    const built = buildRebind();
    findRecord(built, "turn", "key", "04a").parent = null;
    emit(built);
  },
  "recorded-digest-fields"() {
    const built = buildBase();
    findRecord(built, "plan", "id", "r0").digest = "PENDING";
    built.evidence.approvals[0].target_digest = ZERO;
    built.evidence.approvals[0].snapshot_keys = ["01"];
    emit(built);
  },
  "auto-alias"() {
    const built = buildBase();
    built.evidence.approvals[0].kind = "auto-invocation";
    built.evidence.approvals[0].event_ref = "user invocation: /orchestrator --auto plan.md";
    built.evidence.resolutions[0].match = "alias";
    emit(built);
  },
  "auto-exact-ok"() {
    const built = buildBase();
    built.evidence.approvals[0].kind = "auto-invocation";
    built.evidence.approvals[0].event_ref = "user invocation: /orchestrator --auto plan.md";
    emit(built);
  },
  "auto-no-flag"() {
    const built = buildBase();
    built.evidence.approvals[0].kind = "auto-invocation";
    built.evidence.approvals[0].event_ref = "user invocation: /orchestrator plan.md";
    emit(built);
  },
  "auto-other-flag"() {
    const built = buildBase();
    built.evidence.approvals[0].kind = "auto-invocation";
    built.evidence.approvals[0].event_ref = "user invocation: /orchestrator --auto-resume plan.md";
    emit(built);
  },
  "env-invalid"() {
    const built = buildBase();
    built.evidence.resolutions[1].observed_state = "invalid";
    emit(built);
  },
  "stale-reported"() {
    const built = buildRebind();
    findRecord(built, "attempt", "turn", "04a").reported_status = "aborted";
    emit(built);
  },
  "stale-retry"() {
    const built = buildRebind();
    built.ledger = built.ledger.filter((r) => !(r.record === "amendment" || r.record === "plan" && r.id === "r1" || r.record === "turn" && (r.key === "04b" || r.key === "03b") || r.record === "delegation" && r.id === "d6" || r.record === "attempt" && r.turn === "04b"));
    built.evidence.approvals = built.evidence.approvals.filter((a) => a.key === "ap1");
    built.ledger.push({
      record: "delegation", id: "d7", owner: "04a", owner_kind: "turn", plan: "r0",
      approval_ref: "ap1", resolution_ref: "res-04a", policy_ref: "rp1",
      route: "native-subagent", actual_selection_args: { model: "sonnet" },
      call_ref: "task-04a-2", reported_model: "sonnet", reported_thinking: null,
    });
    built.ledger.push({
      record: "attempt", turn: "04a", attempt: 2, delegation_id: "d7",
      reported_status: "ok", effective_status: "ok", file: "04b-decision.md",
    });
    emit(built);
  },
  "stale-successor"() {
    const built = buildRebind();
    built.ledger = built.ledger.filter((r) => !(r.record === "amendment" || r.record === "plan" && r.id === "r1" || r.record === "turn" && (r.key === "04b" || r.key === "03b") || r.record === "delegation" && r.id === "d6" || r.record === "attempt" && r.turn === "04b"));
    built.evidence.approvals = built.evidence.approvals.filter((a) => a.key === "ap1");
    built.ledger.push({
      record: "turn", plan: "r0", key: "04b", kind: "decision-rerun",
      step: "re-run the forked step", parent: "04a", inherits: "04a", inputs: ["04a"],
      mode: "execute", role: null, effort: "pro", effort_source: "inherited",
      budget_refs: { recovery_owner: "04", decision_owner: "04", restart_owner: "04b" },
      rebinds: null, amendment_ref: null,
      selection: deepCopy(findRecord(built, "turn", "key", "04a").selection),
      dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
    });
    emit(built);
  },
  "contradiction-ok"() {
    const built = buildBase();
    findRecord(built, "delegation", "id", "d2").reported_model = "opus";
    if (process.argv[3] === "blocked") findRecord(built, "attempt", "delegation_id", "d2").effective_status = "blocked";
    emit(built);
  },
  "delegation-orphan"() {
    const built = buildBase();
    built.ledger = built.ledger.filter((r) => r.record !== "attempt");
    emit(built);
  },
  "judge-attempt"() {
    const built = buildBase();
    built.ledger.push({
      record: "delegation", id: "d9", owner: "01-1", owner_kind: "restart-judge", plan: "r0",
      approval_ref: "ap1", resolution_ref: "res-01", policy_ref: "rp1",
      route: "native-subagent", actual_selection_args: { model: "sonnet" },
      call_ref: "task-judge", reported_model: "sonnet", reported_thinking: null,
    });
    built.ledger.push({
      record: "attempt", turn: "01", attempt: 2, delegation_id: "d9",
      reported_status: "ok", effective_status: "ok", file: "-",
    });
    emit(built);
  },
  "null-ok"() {
    const built = buildBase();
    findRecord(built, "attempt", "turn", "01").reported_status = null;
    emit(built);
  },
  "steered"() {
    const built = buildBase();
    const attempt = findRecord(built, "attempt", "turn", "01");
    attempt.reported_status = process.argv[3] === "null" ? null : "ok";
    attempt.effective_status = "needs-human";
    emit(built);
  },
  "both-args"() {
    const built = buildBase();
    findRecord(built, "delegation", "id", "d1").actual_selection_args = { model: "sonnet", effort: "basic" };
    emit(built);
  },
  "route-mismatch"() {
    const built = buildBase();
    findRecord(built, "delegation", "id", "d1").route = "cli";
    emit(built);
  },
  "superseded-attempt"() {
    const built = buildRebind();
    built.ledger.push({
      record: "delegation", id: "d7", owner: "04a", owner_kind: "turn", plan: "r0",
      approval_ref: "ap1", resolution_ref: "res-04a", policy_ref: "rp1",
      route: "native-subagent", actual_selection_args: { model: "sonnet" },
      call_ref: "task-04a-2", reported_model: null, reported_thinking: null,
    });
    built.ledger.push({
      record: "attempt", turn: "04a", attempt: 2, delegation_id: "d7",
      reported_status: null, effective_status: "stale-plan", file: "-",
    });
    emit(built);
  },
  "incomplete-supersedes"() {
    const built = buildRebind();
    findRecord(built, "amendment", "key", "amend-1").supersedes = [];
    emit(built);
  },
  "todolist-parent"() {
    const built = buildBase();
    const replacement = {
      record: "turn", plan: "r1", key: "04", kind: "planned",
      step: "the revised step text", parent: "03", inherits: null, inputs: [],
      mode: "execute", role: null, effort: "pro", effort_source: "inferred-effort",
      budget_refs: { recovery_owner: "04", decision_owner: "04", restart_owner: "04" },
      rebinds: null, amendment_ref: "amend-1", amendment_item: "1",
      selection: deepCopy(findRecord(built, "turn", "key", "03").selection),
      dispatch_plan: { route: "native-subagent", args: { model: "sonnet" } },
    };
    built.ledger.push({ record: "amendment", key: "amend-1", plan: "r1", replaces: "r0", after_turn: "03", parent: null, cause: "todolist", source_file: "amend-tail.md", source_sha256: "b".repeat(64), supersedes: ["03"], replacements: [{ key: "04", amendment_item: "1" }] });
    built.ledger.push({ record: "plan", id: "r1", replaces: "r0", after_turn: "03", approval_ref: "ap2", contingency_policy_ref: null });
    built.ledger.push(replacement);
    built.evidence.approvals.push({
      record: "approval", key: "ap2", kind: "user-plan",
      event_ref: "user message: revised tail approved", parent_approval_ref: null,
      scope: "replaced tail",
    });
    built.evidence.resolutions.push({
      record: "resolution", key: "res-04", turn: "04", request: "(default profile)",
      source: "skill", observed_state: "unset", candidates: [], match: "exact",
      resolved_model: "sonnet", granularity: "harness-ref",
      thinking: { state: "undisclosed" }, grounds: "profile pro row",
    });
    emit(built);
  },
  "amend-command"() {
    const variant = process.argv[3];
    const built = withCloses(buildDecisionAmend(variant === "retain"), 8);
    built.ledger = stamp(built.ledger);
    const candidate = findRecord(built, "amendment", "key", "amend-1");
    const turns = ["04", "05"].map((key, i) => {
      const { inputs, mode, role, effort, effort_source, selection, dispatch_plan, deadline } = findTurn(built.ledger, key);
      return { key, item: i + 1, inputs, mode, role, effort, effort_source, selection, dispatch_plan, ...(deadline !== undefined && { deadline }) };
    });
    if (variant === "deadline-missing") delete turns[1].deadline;
    let source = "02a-review-dev-tail.md";
    const texts = ["write the generator 日本語",
      variant === "literal-escape" ? "make a fresh fixture; run local-review\\n" : "make a fresh fixture"];
    const fixture = texts[1];
    const items = [{ item: 1, mode: turns[0].mode }, { item: 2, mode: turns[1].mode }];
    if (variant.startsWith("interactive")) {
      texts.splice(1, 0, "discuss the options");
      items.splice(1, 0, { item: 2, mode: "discuss" });
      items[2].item = 3;
      turns[1].item = variant === "interactive-turn" ? 2 : 3;
    }
    const prefix = built.ledger.slice(0, built.ledger.indexOf(candidate));
    let parent = "02a", boundary = candidate.after_turn;
    const tail = texts.map((text, i) => `${i + 1}. ${text}\r\n`).join("");
    const hash = require("node:crypto").createHash("sha256").update(tail).digest("hex");
    const ap = built.evidence.approvals.find(r => r.key === "da2");
    ap.event_ref = `decision turn 02a: tail sha256 ${hash}`;
    const human = variant.startsWith("human");
    const replace = !["retain", "complete", "human-continue", "human-continue-replace"].includes(variant);
    if (human) {
      source = "02a-decision.md";
      prefix.splice(prefix.findIndex(r => r.key === "02a"));
      prefix.push({ record: "decision", key: parent, parent: "02", decider: "human", file: source });
      boundary = "02";
      ap.kind = "user-plan";
      ap.parent_approval_ref = null;
      const disposition = variant === "human-continue" ? "" : "## Raising turn disposition\r\n\r\nreplace\r\n\r\n";
      fs.writeFileSync(source, disposition + "## Amended todolist tail\r\n" + tail + "## Other\r\nOutside the approved list\r\n");
    } else fs.writeFileSync(source, tail);
    const oldMode = key => findTurn(built.ledger, key).mode;
    const oldItems = [
      { item: 1, text: "survey the module layout", mode: oldMode("01"), turns: ["01"] },
      { item: 2, text: "implement the fix", mode: oldMode("02"), turns: ["02"] },
      { item: 3, text: fixture, mode: oldMode("03"), turns: ["03"] },
    ].map(row => ({ ...row, source: "user", evidence: { approvalRef: "ap1" } }));
    if (variant === "interactive-prior") {
      oldItems.push({ item: 4, text: "discuss the options", mode: "discuss", turns: [], source: "user", evidence: { approvalRef: "ap1" } });
    }
    const priorTable = { plan: "r0", items: oldItems,
      source: { kind: "document", file: "todolist.md", heading_line: 0, sha256: "d".repeat(64) } };
    if (variant === "observed-input") oldItems[1].text = texts[0];
    if (variant === "split-item") oldItems.splice(1, 2, { ...oldItems[2], item: 2, turns: ["02", "03"] });
    if (variant === "table-no-turns") delete oldItems[2].turns;
    if (variant === "table-no-source") delete priorTable.source;
    if (variant === "turn-in-no-item") oldItems[2].turns = [];
    if (variant === "turn-in-two-items") oldItems[1].turns = ["02", "03"];
    if (replace) turns[0].inputs = ["02a"];
    const request = { plan: "r1", replaces: "r0", key: "amend-1", raising: "02", parent, after_turn: boundary,
      disposition: replace ? "replace" : "continue", approval_ref: "da2", source_file: source,
      source_sha256: hash, items, turns, close: closeRequest("09"),
      raising_gist: ["Replace evidence: effects=none; required-output=none"],
      ...(human ? { work_state: replace ? "stopped" : "complete", option: "listed", approved_items: [1, 2] } : {
        adjudication_line: `adjudication: work-state=${variant === "complete" ? "complete" : "stopped"}; option=listed; tail=written${replace ? "; raising=replace" : ""}`,
      }),
    };
    if (variant === "observed-input") request.raising_gist = request.raising_gist[0];
    if (variant === "old-remaining") request.remaining = [{ item: 3, text: texts[1], turns: ["03"] }];
    if (variant === "old-item-text") request.items = items.map((row, i) => ({ ...row, text: texts[i] }));
    if (variant === "extra-field") request.note = "keep this";
    if (variant === "bad-plan-key") request.plan = "plan-1";
    if (variant === "bad-disposition") request.disposition = "drop";
    if (variant === "tail-path-type") request.source_file = 7;
    if (variant === "item-no-mode") items[0].mode = "";
    if (variant === "empty-turns") turns.length = 0;
    if (variant === "turn-inputs-type") turns[1].inputs = "04";
    if (variant === "request-step") turns[0].step = "write the generator";
    if (variant === "request-step-item") turns[1].step = 2;
    if (variant === "auto-mode") turns[0].mode = "auto-execute";
    if (variant === "approved-unknown-item") request.approved_items = [9];
    if (variant === "model-approved-items") request.approved_items = [1, 2];
    if (variant === "tail-outside-run") request.source_file = `sub/${source}`;
    if (variant === "turn-key-in-ledger") turns[1].key = "03";
    if (variant === "missing-evidence") request.raising_gist = [];
    if (variant === "missing-item") turns.pop();
    if (variant === "duplicate") turns[1].key = turns[0].key;
    if (variant === "old-input") turns[0].inputs.push("02");
    if (variant === "changed-tail") fs.appendFileSync(source, "changed\r\n");
    if (variant === "wrong-parent") request.parent = "01";
    if (variant === "wrong-boundary") request.after_turn = "02";
    if (variant === "unapproved") ap.parent_approval_ref = "wrong";
    if (["original-approval", "reused-approval"].includes(variant)) request.approval_ref = "ap1";
    if (variant === "reused-approval") built.evidence.approvals.find(r => r.key === "ap1").event_ref = ap.event_ref;
    if (["unbound-human-approval", "model-human-approval"].includes(variant)) Object.assign(ap, { kind: "user-plan", parent_approval_ref: null });
    if (variant === "unbound-human-approval") ap.event_ref = "user message: tail approved";
    if (variant === "human-unbound") ap.event_ref = "user message: answer recorded";
    if (["original-approval", "reused-approval", "unbound-human-approval", "model-human-approval"].includes(variant)) request.approved_items = [1, 2];
    if (variant === "started-tail") {
      const adjudication = prefix.findIndex(r => r.key === "02a");
      const turn = findTurn(prefix, "03");
      prefix.splice(adjudication, 0, { record: "delegation", id: "d03", owner: "03", owner_kind: "turn", plan: "r0",
        approval_ref: "ap1", resolution_ref: turn.selection.resolution_ref, policy_ref: "rp1", route: turn.dispatch_plan.route,
        actual_selection_args: turn.dispatch_plan.args, call_ref: "task-03", reported_model: null, reported_thinking: null },
        { record: "attempt", turn: "03", attempt: 1, delegation_id: "d03", reported_status: null, effective_status: "aborted", file: null });
    }
    if (variant === "publication-conflict") fs.writeFileSync("r1-task-sources.json", "leave this alone");
    if (variant === "split") {
      const split = { ...turns[0], key: "06", inputs: ["04"], selection: { ...turns[0].selection, resolution_ref: "res-06" } };
      const original = built.evidence.resolutions.find(r => r.key === "res-04");
      built.evidence.resolutions.push({ ...original, key: "res-06", turn: "06" });
      turns.splice(1, 0, split);
    }
    for (const name of ["approvals", "resolutions", "policy"]) writeJsonl(`${name}.jsonl`, built.evidence[name]);
    const index = "# Run index\r\n\r\n```jsonl\r\n" + stamp(prefix).map(JSON.stringify).join("\r\n") + "\r\n```\r\n\r\nFooter 日本語\r\n";
    fs.writeFileSync("index.md", index);
    fs.writeFileSync("before.md", index);
    fs.writeFileSync("proposal.json", JSON.stringify(request));
    if (variant === "request-missing") fs.unlinkSync("proposal.json");
    if (variant === "request-not-json") fs.writeFileSync("proposal.json", "{not json");
    if (variant === "request-not-object") fs.writeFileSync("proposal.json", JSON.stringify([request]));
    if (variant === "input-outside-run") {
      fs.mkdirSync("sub", { recursive: true });
      fs.writeFileSync("sub/proposal.json", JSON.stringify(request));
    }
    fs.writeFileSync("r0-task-sources.json", JSON.stringify(priorTable));
    fs.writeFileSync("before-sources.json", JSON.stringify(priorTable));
  },
  "step-sources"() {
    const variant = process.argv[3];
    const built = buildDecisionAmend(true);
    if (variant !== "string-steps") {
      for (const [key, step] of [["01", 1], ["02", 2], ["03", 3], ["04", 1], ["05", 2]]) findTurn(built.ledger, key).step = step;
    }
    if (variant === "other-item") findTurn(built.ledger, "05").step = 1;
    if (variant === "dynamic-steps") {
      findTurn(built.ledger, "02a").step = 2;
      findTurn(built.ledger, "02b").step = 2;
    }
    const row = (item, turns) => ({ item, text: `item ${item}`, mode: "execute", turns, source: "user", evidence: { approvalRef: "ap1" } });
    const tables = {
      r0: { plan: "r0", source: { kind: "document", file: "todolist.md", heading_line: 0, sha256: "d".repeat(64) },
        items: [row(1, ["01"]), row(2, ["02"]), row(3, ["03"])] },
      r1: { plan: "r1", source: { kind: "tail", file: "02a-review-dev-tail.md", heading_line: null, sha256: "c".repeat(64) },
        items: [row(1, ["04"]), row(2, ["05"])] },
    };
    if (variant === "no-item") tables.r1.items[1].turns = [];
    if (variant === "two-items") tables.r0.items[2].turns.push("01");
    if (variant === "string-steps") for (const table of Object.values(tables)) for (const item of table.items) item.turns = [];
    if (variant === "item-null") tables.r1.items[0] = null;
    if (variant === "turns-missing") delete tables.r1.items[0].turns;
    const texts = { r0: JSON.stringify(tables.r0), r1: JSON.stringify(tables.r1) };
    if (variant === "not-json") texts.r1 = "{not json";
    if (variant === "table-array") texts.r1 = JSON.stringify(tables.r1.items);
    if (variant === "items-object") texts.r1 = JSON.stringify({ ...tables.r1, items: { 1: tables.r1.items[0] } });
    for (const name of fs.readdirSync(".")) {
      if (name.endsWith("-task-sources.json") || name === "beside") fs.rmSync(name, { recursive: true, force: true });
    }
    emit(built);
    if (variant === "no-table") return;
    for (const plan of ["r0", "r1"]) fs.writeFileSync(`${plan}-task-sources.json`, texts[plan]);
    if (variant === "table-dir") {
      fs.rmSync("r1-task-sources.json");
      fs.mkdirSync("r1-task-sources.json");
    }
    if (variant === "beside-ledger") {
      fs.mkdirSync("beside");
      writeJsonl("beside/ledger.jsonl", built.ledger);
      fs.writeFileSync("beside/r1-task-sources.json", JSON.stringify({ ...tables.r1, items: [row(1, ["05"]), row(2, ["04"])] }));
    }
  },
  "step-agree"() {
    const variant = process.argv[3];
    const arg = process.argv[4];
    const built = buildDecisionAmend(true);
    dropSourceTables();
    const steps = { "01": 1, "02": 2, "03": 3, "04": 1, "05": 2, "02a": 2, "02b": 2 };
    if (variant === "all-text") for (const key of Object.keys(steps)) delete steps[key];
    if (variant === "dyn-text") { delete steps["02a"]; steps["02b"] = "5"; }
    if (variant === "dyn-origin-text") { delete steps["02"]; steps["02a"] = 5; steps["02b"] = 6; }
    if (variant === "dyn-02a") steps["02a"] = 3;
    if (variant === "dyn-02b") steps["02b"] = 5;
    if (variant === "repl-step" || variant === "repl-cause") steps["04"] = 2;
    if (variant === "repl-text") { delete steps["04"]; steps["05"] = "1"; }
    if (variant === "repl-rebind") steps["05"] = 3;
    for (const [key, step] of Object.entries(steps)) findTurn(built.ledger, key).step = step;
    if (variant === "dyn-extra-match") addDerived(built, "05a", arg, 2);
    if (variant === "dyn-extra-mismatch") addDerived(built, "05a", arg, 4);
    if (variant === "dyn-origin-missing") addDerived(built, "09a", "decision-turn", 7);
    if (variant === "dyn-origin-superseded") addDerived(built, "03a", "decision-turn", 4);
    if (variant === "dyn-origin-superseded-match") addDerived(built, "03a", "decision-turn", 3);
    if (variant === "planned-suffix") addDerived(built, "05b", "planned", 9);
    const amendment = findRecord(built, "amendment", "key", "amend-1");
    if (variant === "repl-item") {
      findTurn(built.ledger, "04").amendment_item = "2";
      amendment.replacements[0].amendment_item = "2";
    }
    if (variant === "repl-cause") amendment.cause = arg;
    if (variant === "repl-rebind") {
      const kept = findTurn(built.ledger, "05");
      kept.rebinds = "03";
      kept.budget_refs = deepCopy(findTurn(built.ledger, "03").budget_refs);
    }
    if (variant === "repl-no-amendment") findTurn(built.ledger, "04").amendment_ref = "amend-9";
    if (variant === "dyn-key-number") {
      const turn = findTurn(built.ledger, "02a");
      turn.key = 7;
      turn.budget_refs = {};
    }
    emit(built);
  },
  "rebind-steps"() {
    const variant = process.argv[3];
    const built = buildRebind();
    dropSourceTables();
    const steps = { "01": 1, "02": 2, "03": 3, "03b": 3, "04": 4, "04a": 4, "04b": 4 };
    if (variant === "mismatch") { steps["04a"] = 5; steps["04b"] = 5; }
    for (const [key, step] of Object.entries(steps)) findTurn(built.ledger, key).step = step;
    emit(built, { model: "opus" });
  },
  "break-index"() {
    const variant = process.argv[3];
    const lines = fs.readFileSync("index.md", "utf8").split("\r\n").map((text) => {
      if (!text.startsWith("{")) return text;
      const record = JSON.parse(text);
      if (record.record === "turn" && record.key === "04") {
        if (variant === "step") record.step = 2;
        if (variant === "item") record.amendment_item = "2";
      } else if (variant === "item" && record.record === "amendment" && record.key === "amend-1") {
        record.replacements[0].amendment_item = "2";
      } else {
        return text;
      }
      return JSON.stringify(record);
    });
    fs.writeFileSync("index.md", lines.join("\r\n"));
  },
  "remaining-steps"() {
    const variant = process.argv[3];
    const built = buildDecisionAmend(true);
    const amended = ["stale-table", "all-done"].includes(variant);
    if (!amended) {
      const dropped = new Set(["d7", "d8"]);
      built.ledger = built.ledger.filter(r => !(r.record === "amendment" || r.record === "plan" && r.id === "r1"
        || r.record === "turn" && r.plan === "r1" || r.record === "delegation" && dropped.has(r.id)
        || r.record === "attempt" && dropped.has(r.delegation_id)));
      const model = findTurn(built.ledger, "03");
      const resolution = built.evidence.resolutions.find(r => r.key === "res-03");
      for (const [key, status, file] of [["06", "ok", "C:\\runs\\demo\\06-execute.md"], ["07", "failed", "07-execute.md"], ["08", null, null]]) {
        built.ledger.push({ ...deepCopy(model), key, step: `extra step ${key}`, inputs: [],
          budget_refs: { recovery_owner: key, decision_owner: key, restart_owner: key },
          selection: { ...deepCopy(model.selection), resolution_ref: `res-${key}` } });
        built.evidence.resolutions.push({ ...deepCopy(resolution), key: `res-${key}`, turn: key });
        if (status) {
          built.ledger.push({ record: "delegation", id: `dx${key}`, owner: key, owner_kind: "turn", plan: "r0",
            approval_ref: "ap1", resolution_ref: `res-${key}`, policy_ref: "rp1", route: model.dispatch_plan.route,
            actual_selection_args: deepCopy(model.dispatch_plan.args), call_ref: `task-${key}`,
            reported_model: null, reported_thinking: null },
          { record: "attempt", turn: key, attempt: 1, delegation_id: `dx${key}`, reported_status: status,
            effective_status: variant === "steered" && key === "06" ? "needs-human" : status, file });
        }
      }
    }
    const rows = list => list.map(([text, turns], i) => ({ item: i + 1, text, mode: "execute", turns,
      source: "user", evidence: { approvalRef: "ap1" } }));
    const source = { kind: "document", file: "todolist.md", heading_line: 0, sha256: "d".repeat(64) };
    const firstLine = "write the generator 日本語; run local-review\\n";
    const body = [firstLine, "  second line, indented 日本語  ", "", "(model: haiku) tail line"];
    const main = rows([["survey the module layout", ["01"]], ["implement the fix", ["02"]],
      [body.join("\n"), ["03", "06"]], ["review it again", ["07"]], ["wrap up 日本語", ["08"]]]);
    let table = { plan: "r0", source, items: main };
    let expected = ["1. " + firstLine, ...body.slice(1), "   Already done: 06-execute.md", "2. review it again",
      "3. wrap up 日本語"].join("\n") + "\n";
    if (variant === "steered") expected = expected.replace("   Already done: 06-execute.md\n", "");
    if (variant === "done-files") {
      table.items = rows([["survey the module layout", ["01", "02", "03"]], ["retry check", ["07", "08"]]]);
      expected = "1. survey the module layout\n   Already done: 01-survey.md, 02b-execute.md\n2. retry check\n";
    }
    if (variant === "foreign-table") table.plan = "r9";
    if (variant === "no-turns") delete table.items[2].turns;
    if (variant === "unknown-turn") table.items[4].turns = ["09"];
    if (variant === "stale-table") table = { plan: "r0", source, items: main };
    if (variant === "all-done") {
      table = { plan: "r1", source, items: rows([["write the generator 日本語", ["04"]], ["make a fresh fixture", ["05"]]]) };
    }
    if (variant === "interactive") {
      table.items = rows([["survey the module layout", ["01"]], ["discuss the options", []], ["review it again", ["07"]]]);
      table.items[1].mode = "discuss";
      expected = "1. discuss the options\n2. review it again\n";
    }
    if (variant === "only-interactive") {
      table.items = rows([["discuss the options", []], ["explain the result", []]]);
      for (const item of table.items) item.mode = "explain";
      expected = "1. discuss the options\n2. explain the result\n";
    }
    const planFile = amended ? "r1" : "r0";
    if (variant !== "no-table") fs.writeFileSync(`${planFile}-task-sources.json`, JSON.stringify(table));
    if (variant === "broken-table") fs.writeFileSync(`${planFile}-task-sources.json`, "{not json");
    fs.writeFileSync("expected.md", expected);
    withCloses(built);
    for (const name of ["approvals", "resolutions", "policy"]) writeJsonl(`${name}.jsonl`, built.evidence[name]);
    fs.writeFileSync("index.md", "# Run index\n\n```jsonl\n" + stamp(built.ledger).map(JSON.stringify).join("\n") + "\n```\n");
  },
  "decision-amend-actual-shape"() {
    const built = buildDecisionAmend(false);
    const amendment = findRecord(built, "amendment", "key", "amend-1");
    amendment.replacements = ["04", "05"];
    findTurn(built.ledger, "04").amendment_item = 1;
    findTurn(built.ledger, "05").amendment_item = 2;
    emit(built);
  },
  "decision-amend-stands"() {
    emit(buildDecisionAmend(false));
  },
  "decision-amend-rerun"() {
    emit(buildDecisionAmend(true));
  },
  "decision-amend-parent-missing"() {
    const built = buildDecisionAmend(false);
    findRecord(built, "amendment", "key", "amend-1").parent = "02z";
    emit(built);
  },
  "decision-amend-human-parent"() {
    emit(buildHumanDecisionAmend());
  },
  "decision-amend-human-derived"() {
    const built = buildHumanDecisionAmend();
    Object.assign(findRecord({ ledger: built.evidence.approvals }, "approval", "key", "da2"), {
      kind: "derived", parent_approval_ref: "ap1",
    });
    emit(built);
  },
  "decision-amend-approval-replaced"() {
    const built = buildDecisionAmend(false);
    findRecord(built, "plan", "id", "r1").approval_ref = "ap1";
    emit(built);
  },
  "decision-amend-approval-reused-bound"() {
    const built = buildDecisionAmend(false);
    const sha = findRecord(built, "amendment", "key", "amend-1").source_sha256;
    findRecord(built, "plan", "id", "r1").approval_ref = "ap1";
    findRecord({ ledger: built.evidence.approvals }, "approval", "key", "ap1").event_ref = `decision turn 02a: tail sha256 ${sha}`;
    emit(built);
  },
  "decision-amend-approval-no-sha"() {
    const built = buildDecisionAmend(false);
    findRecord({ ledger: built.evidence.approvals }, "approval", "key", "da2").event_ref = "decision turn 02a: tail approved";
    emit(built);
  },
  "decision-amend-approval-no-parent"() {
    const built = buildDecisionAmend(false);
    const sha = findRecord(built, "amendment", "key", "amend-1").source_sha256;
    findRecord({ ledger: built.evidence.approvals }, "approval", "key", "da2").event_ref = `tail sha256 ${sha}`;
    emit(built);
  },
  "decision-amend-approval-other-root"() {
    const built = buildDecisionAmend(false);
    findRecord({ ledger: built.evidence.approvals }, "approval", "key", "da2").parent_approval_ref = "da1";
    emit(built);
  },
  "dispatch-model"() {
    const built = buildBase();
    emit(built, { model: "opus" });
  },
  "dispatch-unavailable"() {
    const built = buildBase();
    findRecord({ ledger: built.evidence.policy }, "route-policy", "key", "rp1").state = "unavailable";
    emit(built);
  },
  "dispatch-plan-native"() {
    const built = buildBase();
    findTurn(built.ledger, "02").dispatch_plan.route = "native";
    findTurn(built.ledger, "03").dispatch_plan.route = "native";
    emit(built);
  },
  "delegation-cli-route"() {
    const built = buildBase();
    findTurn(built.ledger, "01").dispatch_plan.route = "pi-cli";
    findRecord(built, "delegation", "id", "d1").route = "pi-cli";
    emit(built);
  },
  "policy-cli-route"() {
    const built = buildBase();
    findRecord({ ledger: built.evidence.policy }, "route-policy", "key", "rp1").route = "pi-cli";
    emit(built);
  },
  "route-state-unknown-word"() {
    const built = buildBase();
    findRecord({ ledger: built.evidence.policy }, "route-policy", "key", "rp1").state = "maybe";
    emit(built);
  },
  "legacy-ref-cli-route"() {
    const built = buildBase();
    built.evidence.policy.push({ record: "permission", key: "perm-x", state: "deny", scope: "subagent delegation", revision: "rev-0", grounds: "recorded by an earlier build" });
    findTurn(built.ledger, "01").dispatch_plan.route = "pi-cli";
    const d1 = findRecord(built, "delegation", "id", "d1");
    d1.route = "pi-cli";
    d1.policy_ref = "perm-x";
    emit(built);
  },
  "shell-route"() {
    const built = buildBase();
    findTurn(built.ledger, "01").dispatch_plan.route = "bash-shell";
    findRecord(built, "delegation", "id", "d1").route = "bash-shell";
    emit(built);
  },
  "plan-cli-route"() {
    const built = buildBase();
    findTurn(built.ledger, "03").dispatch_plan.route = "pi-cli";
    emit(built);
  },
  "policy-ref-env"() {
    const built = buildBase();
    built.evidence.policy.push({ record: "env-model-setting", key: "env1", state: "unset", per_effort: {}, grounds: "published setting state" });
    findRecord(built, "delegation", "id", "d1").policy_ref = "env1";
    emit(built);
  },
  "dispatch-no-route-policy"() {
    const built = buildBase();
    built.evidence.policy = [{ record: "route-policy", key: "rpz", route: "native", state: "available", constraints: {}, grounds: "published delegation contract" }];
    emit(built);
  },
  "dispatch-newer-available"() {
    const built = buildBase();
    built.evidence.policy.unshift({ record: "route-policy", key: "rp0", route: "native-subagent", state: "unavailable", constraints: {}, grounds: "earlier revision" });
    emit(built);
  },
  "recorded-native-allow"() {
    const built = buildBase();
    for (const r of built.ledger) {
      if (r.record === "turn") r.dispatch_plan.route = "native";
      if (r.record === "delegation") { r.route = "native"; r.policy_ref = "rp-rec"; }
    }
    built.evidence.policy = [
      { record: "permission", key: "p-rec", state: "allow", scope: "host-managed delegation", revision: "rev-rec", grounds: "recorded by an earlier build" },
      { record: "route-policy", key: "rp-rec", route: "native", state: "allow", constraints: { nested: false, skills: "disabled" }, grounds: "recorded by an earlier build" },
      { record: "env-model-setting", key: "env-rec", state: "configured", per_effort: {}, grounds: "recorded by an earlier build" },
    ];
    emit(built);
  },
  "legacy-run"() {
    const built = buildBase();
    built.evidence.policy.push(
      { record: "permission", key: "perm-old", state: "deny", scope: "subagent delegation", revision: "rev-0", grounds: "recorded by an earlier build" },
      { record: "route-policy", key: "rp-old", route: "pi-cli", state: "unknown", constraints: {}, grounds: "recorded by an earlier build" },
      { record: "route-policy", key: "rp-old2", route: "native-subagent", state: "permitted", constraints: {}, grounds: "recorded by an earlier build" },
    );
    findRecord(built, "delegation", "id", "d1").policy_ref = "perm-old";
    findRecord(built, "delegation", "id", "d2").policy_ref = "rp-old";
    emit(built);
  },
  "dispatch-stale-old-key"() {
    const built = buildRebind();
    emit(built);
  },
  "dispatch-rebind-ok"() {
    const built = buildRebind();
    emit(built, { model: "opus" });
  },
  "dispatch-stale-no-amendment"() {
    const built = buildRebind();
    built.ledger = built.ledger.filter((r) => !(r.record === "amendment" || r.record === "plan" && r.id === "r1" || r.record === "turn" && (r.key === "04b" || r.key === "03b") || r.record === "delegation" && r.id === "d6" || r.record === "attempt" && r.turn === "04b"));
    built.evidence.approvals = built.evidence.approvals.filter((a) => a.key === "ap1");
    emit(built);
  },
  "dispatch-superseded"() {
    const built = buildRebind();
    emit(built);
  },
  "insertion-unapproved"() {
    const built = buildRebind();
    built.ledger[1].contingency_policy_ref = null;
    built.evidence.approvals = built.evidence.approvals.filter((a) => a.record !== "contingency" && a.key !== "da1");
    findRecord(built, "delegation", "id", "d5").approval_ref = "ap1";
    emit(built);
  },
  "insertion-kind"() {
    const built = buildRebind();
    built.evidence.approvals.find((a) => a.record === "contingency").allowed_kinds = ["recovery-debug"];
    emit(built);
  },
  "derived-other-policy"() {
    const built = buildRebind();
    built.evidence.approvals.find((a) => a.key === "da1").contingency_ref = "cp9";
    emit(built);
  },
  deadlines() {
    const variant = process.argv[3];
    stampOff = true;
    const built = buildBase();
    for (const r of built.ledger) {
      if ((r.record === "turn" || r.record === "delegation") && variant !== "none") r.deadline = 1800;
    }
    if (variant === "partial") delete findTurn(built.ledger, "02").deadline;
    if (variant === "partial-delegation") delete findRecord(built, "delegation", "id", "d2").deadline;
    if (variant === "differs") findRecord(built, "delegation", "id", "d1").deadline = 900;
    if (variant === "not-integer") findTurn(built.ledger, "01").deadline = "1800";
    if (variant === "zero") findTurn(built.ledger, "01").deadline = 0;
    if (variant === "plan-differs") findTurn(built.ledger, "03").deadline = 900;
    if (variant === "fresh") {
      built.ledger = built.ledger.filter((r) => !(r.record === "delegation" && r.id === "d2") && !(r.record === "attempt" && r.turn === "02"));
    }
    if (["rerun", "rerun-shorter", "rerun-longer", "rerun-gap"].includes(variant)) {
      const attempt = findRecord(built, "attempt", "delegation_id", "d2");
      const delegation = findRecord(built, "delegation", "id", "d2");
      const second = variant === "rerun-shorter" ? 1200 : variant === "rerun-longer" || variant === "rerun-gap" ? 2400 : 1800;
      attempt.reported_status = null;
      attempt.effective_status = "aborted";
      attempt.file = "-";
      built.ledger.splice(built.ledger.indexOf(attempt) + 1, 0,
        { ...delegation, id: "d2-retry", call_ref: "task-02-retry", deadline: second },
        { record: "attempt", turn: "02", attempt: 2, delegation_id: "d2-retry", reported_status: "ok", effective_status: "ok", file: "02-execute-attempt2.md" });
      if (variant === "rerun-gap") delete delegation.deadline;
    }
    emit(built);
  },
  "host-ref-ok"() {
    const built = buildBase();
    findTurn(built.ledger, "01").dispatch_plan.args = { resolution_ref: "host-ref-1" };
    findRecord(built, "delegation", "id", "d1").actual_selection_args = { resolution_ref: "host-ref-1" };
    findTurn(built.ledger, "03").dispatch_plan.args = { resolution_ref: "host-ref-3" };
    emit(built, { ref: "host-ref-3" });
  },
  "fixed-thinking"() {
    const variant = process.argv[3];
    const built = buildBase();
    const turn = findTurn(built.ledger, "01");
    const thinking = { state: "fixed", value: "high", source: variant === "skill" ? "skill" : "runtime",
      request: variant === "skill" ? "(default profile)" : "(thinking: high)" };
    turn.selection.thinking = thinking;
    built.evidence.resolutions[0].thinking = { state: "fixed", value: "high" };
    const ref = "opaque-fixed-ref";
    turn.dispatch_plan.args = variant === "plan-model" ? { model: "sonnet" } : { resolution_ref: ref };
    findRecord(built, "delegation", "id", "d1").actual_selection_args = variant === "actual-model"
      ? { model: "sonnet" } : { resolution_ref: ref };
    if (variant === "bad-source") thinking.source = "host";
    if (variant === "empty-request") thinking.request = " ";
    if (variant === "bad-level") thinking.value = "inherit";
    if (variant === "legacy") { delete thinking.source; delete thinking.request; }
    const report = process.argv[4];
    if (report) findRecord(built, "delegation", "id", "d1").reported_thinking = JSON.parse(report);
    const attempt = findRecord(built, "attempt", "delegation_id", "d1");
    if (process.argv[5] === "blocked") attempt.effective_status = "blocked";
    if (process.argv[5] === "retry") {
      const delegation = findRecord(built, "delegation", "id", "d1");
      attempt.effective_status = "blocked";
      built.ledger.splice(built.ledger.indexOf(attempt) + 1, 0,
        { ...delegation, id: "d1-retry", call_ref: "task-01-retry", reported_thinking: "high" },
        { ...attempt, attempt: 2, delegation_id: "d1-retry", file: "01-survey-2.md" });
    }
    if (process.argv[5] === "unstarted") {
      attempt.effective_status = "aborted";
      attempt.reported_status = null;
    }
    emit(built, { ref });
  },
  "host-ref-other"() {
    const built = buildBase();
    findTurn(built.ledger, "01").dispatch_plan.args = { resolution_ref: "host-ref-1" };
    findRecord(built, "delegation", "id", "d1").actual_selection_args = { resolution_ref: "host-ref-9" };
    findTurn(built.ledger, "03").dispatch_plan.args = { resolution_ref: "host-ref-3" };
    emit(built, { ref: "host-ref-9" });
  },
  "host-ref-unplanned"() {
    const built = buildBase();
    findRecord(built, "delegation", "id", "d1").actual_selection_args = { resolution_ref: "host-ref-1" };
    emit(built, { ref: "host-ref-3" });
  },
  "insertion-no-delegation"() {
    const built = buildRebind();
    built.ledger = built.ledger.filter((r) => !(r.record === "delegation" && r.id === "d5") && !(r.record === "attempt" && r.delegation_id === "d5"));
    built.evidence.approvals = built.evidence.approvals.filter((a) => a.key !== "da1");
    emit(built);
  },
  "insertion-delegation"() {
    const built = buildRebind();
    findRecord(built, "delegation", "id", "d5").approval_ref = "ap1";
    emit(built);
  },
  "derived-cycle"() {
    const built = buildRebind();
    built.evidence.approvals.find((a) => a.key === "da1").parent_approval_ref = "da1";
    emit(built);
  },
  "md-v1-index"() {
    const records = [
      { record: "contract", version: "adaptive-effort-v1" },
      { record: "plan", id: "r0", replaces: null, after_turn: null },
    ];
    fs.writeFileSync("index.md", "# Run index\n\n## Turn plan\n\n```json\n" + records.map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
    fs.writeFileSync("approvals.jsonl", "");
    fs.writeFileSync("resolutions.jsonl", "");
    fs.writeFileSync("policy.jsonl", "");
  },
  "role-absent"() {
    const built = buildBase();
    for (const r of built.ledger) if (r.record === "turn") delete r.role;
    emit(built);
  },
  "dispatch-agents"() {
    const built = buildBase();
    findTurn(built.ledger, "02").dispatch_plan.agent = "reviewer";
    const scoped = findTurn(built.ledger, "03").dispatch_plan;
    scoped.agent = "reviewer";
    scoped.agent_scope = "user";
    built.evidence.policy.push(agentRecord({ scope: "user", effective_scope: "user", project_trusted: true, tools: ["read", "write"] }),
      agentRecord({ tools: ["read", "write"] }));
    emit(built);
    const pi = piCall("host-ref-x");
    const cc = ccCall("sonnet");
    const files = {
      "pi-reviewer-user.json": { ...pi, agent: "reviewer", agentScope: "user" },
      "pi-reviewer.json": { ...pi, agent: "reviewer" },
      "pi-reviewer-both.json": { ...pi, agent: "reviewer", agentScope: "both" },
      "pi-default-user.json": { ...pi, agentScope: "user" },
      "cc-reviewer.json": { ...cc, subagent_type: "reviewer" },
    };
    for (const [name, body] of Object.entries(files)) fs.writeFileSync(name, JSON.stringify(body));
  },
  "agent-records"() {
    const variant = process.argv[3];
    const built = buildBase();
    const plan = findTurn(built.ledger, "02").dispatch_plan;
    const delegation = findRecord(built, "delegation", "id", "d2");
    const reviewer = (scope) => built.evidence.policy.push(agentRecord({ scope, effective_scope: scope, tools: ["read", "write"] }));
    if (variant === "match") { plan.agent = "reviewer"; delegation.agent = "reviewer"; reviewer(null); }
    if (variant === "pi-scope") { plan.agent = "reviewer"; plan.agent_scope = "project"; delegation.agent = "reviewer"; reviewer("project"); }
    if (variant === "legacy-default") delegation.agent = "general-purpose";
    if (variant === "mismatch") { plan.agent = "reviewer"; delegation.agent = "general-purpose"; reviewer(null); }
    if (variant === "delegation-omits") { plan.agent = "reviewer"; reviewer(null); }
    if (variant === "delegation-other") { delegation.agent = "reviewer"; reviewer(null); }
    if (variant === "bad-plan-agent") plan.agent = "";
    if (variant === "bad-scope") plan.agent_scope = "global";
    if (variant === "bad-delegation-agent") delegation.agent = "";
    emit(built);
  },
  "agent-status"() {
    const variant = process.argv[3];
    const built = buildBase();
    const plan = findTurn(built.ledger, "02").dispatch_plan;
    const delegation = findRecord(built, "delegation", "id", "d2");
    const named = !variant.startsWith("default-");
    if (named) { plan.agent = "reviewer"; delegation.agent = "reviewer"; }
    const write = ["write", "edit", "multiedit", "notebookedit", "bash", "powershell"];
    const records = {
      found: () => [agentRecord({ tools: ["read", "write"] })],
      "tools-inherited": () => [agentRecord({})],
      "star-tools": () => [agentRecord({ tools: ["*"] })],
      "shell-with-specifier": () => [agentRecord({ tools: ["read", "Bash(git:*)"] })],
      "specifier-denial": () => [agentRecord({ tools: ["Bash"], disallowedTools: ["Bash(rm:*)"] })],
      "tools-unknown": () => [agentRecord({ state: "tools-unknown" })],
      "last-found": () => [notFoundRecord({}), agentRecord({ tools: ["read", "write"] })],
      "not-found": () => [notFoundRecord({})],
      "last-not-found": () => [agentRecord({ tools: ["read", "write"] }), notFoundRecord({})],
      "read-only": () => [agentRecord({ tools: ["read", "grep"] })],
      "empty-tools": () => [agentRecord({ tools: [] })],
      "denied-write": () => [agentRecord({ tools: ["Bash", "Edit"], disallowedTools: ["bash", "edit"] })],
      "extension-write": () => [agentRecord({ tools: ["read", "wiki_write"] })],
      "inherited-all-denied": () => [agentRecord({ disallowedTools: write })],
      "no-record": () => [],
      "default-read-only": () => [agentRecord({ name: "general-purpose", tools: ["read"] })],
      "default-found": () => [agentRecord({ name: "general-purpose", source: "built-in", file: null })],
      "bad-source": () => [agentRecord({ source: "registry" })],
      "bad-tools": () => [agentRecord({ tools: "read" })],
      "bad-model": () => [agentRecord({ model: [""] })],
      "bad-state": () => [agentRecord({ state: "lost" })],
      "bad-scope": () => [agentRecord({ scope: "global" })],
      "bad-trusted": () => [agentRecord({ project_trusted: "yes" })],
      "bad-description": () => [agentRecord({ description: 5 })],
      "user-without-file": () => [agentRecord({ file: null })],
      "builtin-with-file": () => [agentRecord({ source: "built-in" })],
      "not-found-with-tools": () => [notFoundRecord({ tools: ["read"] })],
      "unknown-with-tools": () => [agentRecord({ state: "tools-unknown", tools: ["read"] })],
      "missing-grounds": () => { const r = agentRecord({}); delete r.grounds; return [r]; },
      "extra-key": () => [agentRecord({ digest: "x" })],
      "duplicate-key": () => [agentRecord({ key: "agx" }), agentRecord({ key: "agx" })],
    }[variant];
    built.evidence.policy.push(...records());
    emit(built);
    const pi = piCall("host-ref-x");
    const cc = ccCall("sonnet");
    fs.writeFileSync("pi-reviewer.json", JSON.stringify({ ...pi, agent: "reviewer" }));
    fs.writeFileSync("cc-reviewer.json", JSON.stringify({ ...cc, subagent_type: "reviewer" }));
  },
  "agent-superseded"() {
    const built = buildRebind();
    findTurn(built.ledger, "03").dispatch_plan.agent = "reviewer";
    Object.assign(findTurn(built.ledger, "03b"), { rebinds: null, budget_refs: { recovery_owner: "03b", decision_owner: "03b", restart_owner: "03b" } });
    built.evidence.policy.push(notFoundRecord({}));
    emit(built, { model: "opus" });
  },
  "rebind-agent"() {
    const variant = process.argv[3];
    const built = buildRebind();
    const old = findTurn(built.ledger, "03").dispatch_plan;
    const replacement = findTurn(built.ledger, "03b").dispatch_plan;
    const reviewer = (scope) => built.evidence.policy.push(agentRecord({ scope, effective_scope: scope, tools: ["read", "write"] }));
    if (variant === "kept") {
      Object.assign(old, { agent: "reviewer", agent_scope: "user" });
      Object.assign(replacement, { agent: "reviewer", agent_scope: "user" });
      reviewer("user");
    }
    if (variant === "kept-default") replacement.agent = "general-purpose";
    if (variant === "changed") {
      replacement.agent = "reviewer";
      reviewer(null);
    }
    if (variant === "dropped") {
      Object.assign(old, { agent: "reviewer", agent_scope: "user" });
      reviewer("user");
    }
    if (variant === "scope-changed") {
      Object.assign(old, { agent: "reviewer", agent_scope: "user" });
      Object.assign(replacement, { agent: "reviewer", agent_scope: "both" });
      reviewer("user");
      reviewer("both");
    }
    emit(built, { model: "opus" });
  },
  "cc-default"() {
    const variant = process.argv[3];
    const built = buildBase();
    built.ledger[0].default_agent = variant === "bad-default" ? "" : "orchestrator-turn";
    const record = (fields) => agentRecord({ name: "orchestrator-turn", file: "/a/orchestrator-turn.md", ...fields });
    const records = {
      ok: () => [record({ disallowedTools: ["Agent"] })],
      "listed-and-denied": () => [record({ tools: ["Agent", "Read", "Write"], disallowedTools: ["agent"] })],
      allowlist: () => [record({ tools: ["Read", "Write", "Bash"] })],
      inherits: () => [record({})],
      "skill-denied": () => [record({ disallowedTools: ["Skill"] })],
      specifier: () => [record({ disallowedTools: ["Agent(Explore)"] })],
      "task-denied": () => [record({ disallowedTools: ["Task"] })],
      "grants-agent": () => [record({ tools: ["Read", "Write", "Agent"] })],
      "grants-task": () => [record({ tools: ["Read", "Write", "Task"] })],
      unknown: () => [record({ state: "tools-unknown" })],
      "no-record": () => [],
      "bad-default": () => [record({ disallowedTools: ["Agent"] })],
    };
    built.evidence.policy.push(...records[variant]());
    emit(built);
    fs.writeFileSync("cc-default.json", JSON.stringify({ ...ccCall("sonnet"), subagent_type: "orchestrator-turn" }));
  },
  "cc-general-purpose"() {
    const variant = process.argv[3];
    const built = buildBase();
    built.evidence.policy = built.evidence.policy.filter((r) => r.key !== "ag-gp");
    if (variant === "inherits") {
      built.evidence.policy.push(agentRecord({ name: "general-purpose", tools: null, disallowedTools: null }));
    }
    if (variant === "denied") {
      built.evidence.policy.push(agentRecord({ name: "general-purpose", tools: null, disallowedTools: ["Agent"] }));
    }
    emit(built);
  },
  "inserted-agents"() {
    const variant = process.argv[3];
    const built = buildDecisionAmend(true);
    const plan = (key) => findTurn(built.ledger, key).dispatch_plan;
    const delegate = (id, agent) => { findRecord(built, "delegation", "id", id).agent = agent; };
    built.evidence.policy.push(agentRecord({ tools: ["read", "write"] }),
      agentRecord({ scope: "user", effective_scope: "user", tools: ["read", "write"] }));
    if (variant === "inherited") {
      plan("02").agent = "reviewer"; plan("02b").agent = "reviewer"; delegate("d2", "reviewer"); delegate("d6", "reviewer");
    }
    if (variant === "inherited-scope") {
      Object.assign(plan("02"), { agent: "reviewer", agent_scope: "user" });
      Object.assign(plan("02b"), { agent: "reviewer", agent_scope: "user" });
      delegate("d2", "reviewer"); delegate("d6", "reviewer");
    }
    if (variant === "rerun-default") { plan("02").agent = "reviewer"; delegate("d2", "reviewer"); }
    if (variant === "rerun-scope") {
      Object.assign(plan("02"), { agent: "reviewer", agent_scope: "user" });
      plan("02b").agent = "reviewer";
      delegate("d2", "reviewer"); delegate("d6", "reviewer");
    }
    if (variant === "decision-turn-agent") { plan("02a").agent = "reviewer"; delegate("d5", "reviewer"); }
    if (variant === "debug-agent" || variant === "debug-default") {
      const template = findTurn(built.ledger, "02a");
      built.ledger.push({
        ...deepCopy(template), key: "02c", kind: "recovery-debug", step: "debug the failure", parent: "02", inputs: ["02"],
        budget_refs: { recovery_owner: "02", decision_owner: "02", restart_owner: "02c" },
        selection: { ...deepCopy(template.selection), resolution_ref: "res-02c" },
        dispatch_plan: { route: "native-subagent", args: { model: "sonnet" }, ...variant === "debug-agent" && { agent: "reviewer" } },
      });
      built.evidence.resolutions.push({ ...deepCopy(built.evidence.resolutions.find((r) => r.key === "res-02a")), key: "res-02c", turn: "02c" });
    }
    emit(built);
  },
  "plan-table"() {
    const variant = process.argv[3] || "default";
    const here = process.cwd().split(path.sep).join("/");
    clearSiblings();
    for (const name of ["r0-table.md", "next-steps.json", "expected.md", "policy.jsonl"]) fs.rmSync(name, { force: true });
    fs.rmSync("prior", { recursive: true, force: true });
    const built = withCloses(buildBase());
    const turn = (key) => findTurn(built.ledger, key);
    built.ledger[1].contingency_policy_ref = null;
    const row = (item, text, mode, turns) => ({ item, text, mode, turns, source: "user", evidence: { approvalRef: "ap1" } });
    const sourceFile = `${here}/todolist.md`;
    let source = { kind: "document", file: sourceFile, heading_line: 0, sha256: "d".repeat(64) };
    let items = [
      row(1, "survey the module layout\n  continued line", "survey", ["01"]),
      row(2, "discuss the options (model: haiku)", "discuss", []),
      row(3, "implement the fix | with a pipe", "execute", ["02"]),
      row(4, "review the change", "review-dev", ["03"]),
    ];
    const dash = "\u2014";
    const arrow = "\u2190";
    const cellsOf = (key, step) => ({
      "01": ["01", step, `survey / ${dash}`, "general-purpose (skill)", "basic (step-model)",
        `sonnet [harness-ref] ${arrow} "run every step with sonnet" (runtime, launch prompt: whole run)`,
        "host-inherited", "native-subagent / 1800s", "none (default)", "1"],
      "02": ["02", step, `execute / ${dash}`, "general-purpose (skill)", dash,
        `sonnet [harness-ref] ${arrow} "(default profile)" (skill, input doc step 2)`,
        "undisclosed", "native-subagent / 1800s", "none (default)", "2"],
      "03": ["03", step, `review-dev / ${dash}`, "general-purpose (skill)", "pro (inferred-effort)",
        `${dash} [effort-bound: pro] ${arrow} "(default profile)" (skill, input doc step 3)`,
        "undisclosed", "native-subagent / 1800s", "none (default)", "3"],
    }[key]);
    const interactiveRow = ["\u2014", "2: discuss the options (model: haiku)", "discuss / not run", ...Array(7).fill(dash)];
    let rows = [cellsOf("01", "1: survey the module layout"), interactiveRow,
      cellsOf("02", "3: implement the fix \\| with a pipe"), cellsOf("03", "4: review the change")];
    const prose = ["# Run index", "", "- run dir: example"];
    let origin = `document ${sourceFile} (heading line 0)`;
    let contingency = "none";
    let ignored = "none";
    let eol = "\n";
    let approvals = [];
    const pj = () => {
      prose.push("taskflow-pj: proj; plan: r0; index: /p/index.md; rules: absent; turns: 01=session,02=invocation",
        "taskflow-pj: none; plan: r0; turns: 03=default", "groups: r0; 01; 02,03");
      rows[0][8] = "proj (session)";
      rows[2][8] = "proj (invocation)";
      rows[3][9] = "2";
    };
    if (variant === "pj" || variant === "crlf") pj();
    if (variant === "crlf") eol = "\r\n";
    if (variant === "split") {
      items = [row(1, "survey the module layout", "survey", ["01", "02"]), items[1], row(3, "review the change", "review-dev", ["03"])];
      rows = [cellsOf("01", "1: survey the module layout"), cellsOf("02", "1: survey the module layout"), interactiveRow,
        cellsOf("03", "3: review the change")];
    }
    let agents = "none";
    let policyRecords = null;
    const reviewerBase = { name: "reviewer", scope: "user", effective_scope: "user", project_trusted: true, file: "/a/reviewer.md", tools: ["read", "write"] };
    const reviewer2Base = { name: "reviewer2", source: "project", file: "/p/reviewer2.md" };
    const reviewerLine = "reviewer [user]: source user; file /a/reviewer.md; tools read, write";
    const reviewer2Line = "reviewer2: source project; file /p/reviewer2.md";
    const namesReviewer = () => {
      turn("02").dispatch_plan.agent = "reviewer";
      turn("02").dispatch_plan.agent_scope = "user";
      rows[2][3] = "reviewer (runtime) [user]";
    };
    const namesReviewer2 = () => {
      turn("03").dispatch_plan.agent = "reviewer2";
      rows[3][3] = "reviewer2 (runtime)";
    };
    const unwritable = ` ${dash} cannot write deliverable`;
    const cannotWrite = "WARNING no write tool or shell, so it cannot write the deliverable and this plan cannot be approved";
    if (variant === "agents") {
      namesReviewer(); namesReviewer2();
      policyRecords = [agentRecord({ ...reviewerBase, disallowedTools: ["bash"], model: ["sonnet"] }), agentRecord(reviewer2Base)];
      agents = `${reviewerLine}; disallowedTools bash; declared model sonnet | ${reviewer2Line}`;
    }
    if (variant === "agents-model") {
      namesReviewer(); namesReviewer2();
      policyRecords = [agentRecord({ ...reviewerBase, disallowedTools: ["bash"], model: ["opus"] }), agentRecord({ ...reviewer2Base, model: ["haiku"] })];
      agents = `${reviewerLine}; disallowedTools bash; declared model opus; WARNING turn 02 resolved sonnet, not among the declared opus; the turn's model is used`
        + ` | ${reviewer2Line}; declared model haiku; turn 03 binds its model by effort, so the declared model is not compared`;
    }
    if (variant === "agents-model-level") {
      namesReviewer(); namesReviewer2();
      policyRecords = [agentRecord({ ...reviewerBase, model: ["sonnet:high"] }), agentRecord({ ...reviewer2Base, model: ["inherit"] })];
      agents = `${reviewerLine}; declared model sonnet:high | ${reviewer2Line}; declared model inherit`;
    }
    if (variant === "agents-not-found") {
      namesReviewer();
      policyRecords = [notFoundRecord({ name: "reviewer", scope: "user", grounds: "resolve failed: Unknown agent: reviewer" })];
      rows[2][3] += ` ${dash} not found`;
      agents = "reviewer [user]: not found (resolve failed: Unknown agent: reviewer)";
    }
    if (variant === "agents-cannot-write") {
      namesReviewer();
      policyRecords = [agentRecord({ ...reviewerBase, tools: ["read", "grep"] })];
      rows[2][3] += unwritable;
      agents = `reviewer [user]: source user; file /a/reviewer.md; tools read, grep; ${cannotWrite}`;
    }
    if (variant === "agents-tools-empty") {
      namesReviewer();
      policyRecords = [agentRecord({ ...reviewerBase, tools: [] })];
      rows[2][3] += unwritable;
      agents = `reviewer [user]: source user; file /a/reviewer.md; tools none; ${cannotWrite}`;
    }
    if (variant === "agents-tools-unknown") {
      namesReviewer();
      policyRecords = [agentRecord({ ...reviewerBase, tools: null, state: "tools-unknown" })];
      agents = "reviewer [user]: source user; file /a/reviewer.md; WARNING tools unknown, so a write tool cannot be checked";
    }
    if (variant === "agents-default-record") {
      policyRecords = [agentRecord({ name: "general-purpose", source: "built-in", file: null })];
      agents = "general-purpose: source built-in";
    }
    if (variant === "agents-last-wins") {
      namesReviewer();
      policyRecords = [notFoundRecord({ name: "reviewer", scope: "user" }), agentRecord(reviewerBase)];
      agents = reviewerLine;
    }
    if (variant === "agent-no-policy") namesReviewer();
    if (variant === "agent-no-record") {
      namesReviewer();
      policyRecords = [agentRecord({ ...reviewerBase, scope: null })];
    }
    if (variant === "agent-bad-record") {
      namesReviewer();
      policyRecords = [agentRecord({ ...reviewerBase, state: "lost" })];
    }
    if (variant === "agent-incomplete-record") {
      namesReviewer();
      const record = agentRecord(reviewerBase);
      delete record.grounds;
      policyRecords = [record];
    }
    let defaultCell = "general-purpose (skill)";
    let defaultSuffix = "";
    const turnRecord = { name: "orchestrator-turn", file: "/a/orchestrator-turn.md" };
    const turnLine = "orchestrator-turn: source user; file /a/orchestrator-turn.md";
    const delegatesWarning = (reason) => `WARNING can start a subagent on Claude Code (${reason}), so this plan cannot be approved`;
    const inheritedReason = "its record shows every tool inherited and no exclusion of Agent";
    if (variant.startsWith("cc-")) {
      built.ledger[0].default_agent = "orchestrator-turn";
      defaultCell = "orchestrator-turn (skill)";
    }
    if (variant === "cc-default") {
      policyRecords = [agentRecord({ ...turnRecord, disallowedTools: ["Agent"] })];
      agents = `${turnLine}; disallowedTools Agent`;
    }
    if (variant === "cc-default-delegates") {
      policyRecords = [agentRecord(turnRecord)];
      defaultSuffix = ` ${dash} can delegate`;
      agents = `${turnLine}; ${delegatesWarning(inheritedReason)}`;
    }
    if (variant === "cc-named-delegates") {
      namesReviewer();
      rows[2][3] += ` ${dash} can delegate`;
      policyRecords = [agentRecord({ ...turnRecord, disallowedTools: ["Agent"] }), agentRecord({ ...reviewerBase, tools: null })];
      agents = `${turnLine}; disallowedTools Agent | reviewer [user]: source user; file /a/reviewer.md; ${delegatesWarning(inheritedReason)}`;
    }
    if (variant === "cc-default-no-record") policyRecords = [];
    if (variant === "thinking") {
      turn("01").selection.thinking = { state: "fixed", value: "high", source: "runtime", request: "think high" };
      rows[0][6] = `fixed high (runtime) ${arrow} "think high"`;
    }
    if (variant.startsWith("next-steps")) {
      const file = `${here}/task.md`;
      source = { kind: "taskflow-next-steps", file, heading_line: null, sha256: "f".repeat(64) };
      const prior = variant === "next-steps-prior" ? ["/r/a", "/r/b"] : [];
      if (variant !== "next-steps-missing") {
        fs.writeFileSync("next-steps.json", JSON.stringify({ name: "proj", task: file, linked_at: "2026-12-05T10:00:00+09:00",
          sha256: variant === "next-steps-other-sha" ? "0".repeat(64) : "f".repeat(64), items: ["a"], prior_runs: prior }));
      }
      origin = `taskflow-next-steps ${file} (linked_at 2026-12-05T10:00:00+09:00; prior_runs: ${prior.length ? prior.join(", ") : "none"})`;
    }
    if (variant === "ignored" || variant === "ignored-other-file") {
      fs.mkdirSync("prior");
      fs.writeFileSync("prior/index.md", "# prior\n\n```jsonl\n" + [{ record: "contract", version: "mo-delegation-v2" },
        { record: "attempt", turn: "01", attempt: 1, delegation_id: "d1", reported_status: "ok", effective_status: "ok", file: "plan-out.md" },
      ].map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
      source.file = `${here}/prior/${variant === "ignored" ? "plan-out.md" : "other.md"}`;
      origin = `document ${source.file} (heading line 0)`;
      prose.push(`- continues: ${here}/prior`);
      items[0].text = "survey the module layout (model: haiku) (thinking: high)";
      items[2].text = "auto-execute: implement the fix | with a pipe";
      rows[2][1] = "3: auto-execute: implement the fix \\| with a pipe";
      rows[0][1] = "1: survey the module layout (model: haiku) (thinking: high)";
      if (variant === "ignored") ignored = "item 1: (model: haiku), (thinking: high); item 2: (model: haiku); item 3: mode auto-execute";
    }
    let stepsBlock = null;
    if (variant.startsWith("steps")) {
      const stepsFile = `${here}/steps.md`;
      const fromFile = variant === "steps-delivered" ? `${here}/prior/plan-out.md` : `${here}/todolist.md`;
      const marks = variant === "steps-one" ? [] : [{ item: 2, mark: "(model: haiku)" }, { item: 2, mark: "(thinking: high)" }, { item: 4, mark: "(pj: x)" }];
      const from = { file: fromFile, heading_line: 3, sha256: "d".repeat(64), items: variant === "steps-one" ? 1 : 9, marks };
      if (variant === "steps-malformed") delete from.marks;
      if (variant === "steps-malformed-mark") from.marks = [{ item: 1 }];
      source = { kind: "document", file: stepsFile, heading_line: 1, sha256: "e".repeat(64), from };
      origin = `document ${stepsFile} (heading line 1), written by the orchestrator from ${fromFile} (heading line 3; ${from.items} numbered line${from.items === 1 ? "" : "s"})`;
      if (variant === "steps-delivered") {
        fs.mkdirSync("prior");
        fs.writeFileSync("prior/index.md", "# prior\n\n```jsonl\n" + [{ record: "contract", version: "mo-delegation-v2" },
          { record: "attempt", turn: "01", attempt: 1, delegation_id: "d1", reported_status: "ok", effective_status: "ok", file: "plan-out.md" },
        ].map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
        prose.push(`- continues: ${here}/prior`);
      }
      ignored = { "steps-one": "none", "steps-delivered": "document item 2: (model: haiku), (thinking: high); document item 4: (pj: x)" }[variant]
        ?? "document item 2: (thinking: high); document item 4: (pj: x)";
      if (variant === "steps-carried") {
        items[0].text = "survey the module layout (thinking: high) (pj: x)\n  continued line";
        rows[0][1] = "1: survey the module layout (thinking: high) (pj: x)";
        items[1].text = "discuss the options ( model :  haiku )";
        rows[1][1] = "2: discuss the options ( model :  haiku )";
        ignored = "none";
      }
      stepsBlock = items.map((item) => `${item.item}. ${item.text}`);
    }
    if (variant === "contingency") {
      built.ledger[1].contingency_policy_ref = "cp1";
      approvals = [{ record: "contingency", key: "cp1", allowed_kinds: ["recovery-debug", "decision-turn"], origin_turn: "01",
        mode_policy: "m", effort_policy: "e", model_binding: "b", scope: "s", tool_constraints: "t", caps: "2 recovery cycles per turn" }];
      contingency = "allows recovery-debug, decision-turn; caps: 2 recovery cycles per turn";
    }
    if (variant === "contingency-missing") built.ledger[1].contingency_policy_ref = "cp9";
    if (variant === "contingency-no-file") built.ledger[1].contingency_policy_ref = "cp1";
    if (variant === "two-plans") {
      built.ledger.splice(2, 0, { record: "plan", id: "r1", replaces: "r0", after_turn: "01", approval_ref: "ap2", contingency_policy_ref: null });
    }
    if (variant === "item-without-turn") items[2].turns = [];
    if (variant === "interactive-with-turn") items[1].turns = ["02"];
    if (variant === "interactive-with-turn") items[2].turns = [];
    if (variant === "turn-without-item") items.pop();
    if (variant === "unknown-turn") items[3].turns = ["09"];
    if (variant === "turn-twice") items[3].turns = ["03", "01"];
    const proseOnly = {
      "pj-missing": ["taskflow-pj: proj; plan: r0; index: /p/index.md; rules: absent; turns: 01=session,02=session"],
      "pj-twice": ["taskflow-pj: proj; plan: r0; index: /p/index.md; rules: absent; turns: 01=session,02=session,03=session", "taskflow-pj: none; plan: r0; turns: 03=default"],
      "pj-unknown": ["taskflow-pj: proj; plan: r0; index: /p/index.md; rules: absent; turns: 01=session,02=session,03=session,09=session"],
      "pj-malformed": ["taskflow-pj: proj; plan: r0"],
      "groups-missing": ["groups: r0; 01; 02"],
      "groups-twice": ["groups: r0; 01,02; 02,03"],
      "groups-two-lines": ["groups: r0; 01; 02; 03", "groups: r0; 03; 02; 01"],
      "groups-malformed": ["groups: r0; 01; x2; 03"],
      "groups-unknown": ["groups: r0; 01; 02; 03; 09"],
    };
    if (proseOnly[variant]) prose.push(...proseOnly[variant]);
    const records = stamp(built.ledger.filter((r) => ["contract", "plan", "turn"].includes(r.record)));
    const find = (key) => records.find((r) => r.record === "turn" && r.key === key);
    if (variant === "missing-deadline") delete find("02").deadline;
    if (variant === "missing-effort-source") delete find("02").effort_source;
    if (variant === "missing-selection") delete find("02").selection.scope_ref;
    if (variant === "missing-thinking-state") find("02").selection.thinking = {};
    if (variant === "no-route") find("02").dispatch_plan = { args: { model: "sonnet" } };
    if (variant === "bad-deadline") find("02").deadline = 0;
    const table = { plan: variant === "foreign-table" ? "r9" : "r0", source, items };
    if (variant === "table-no-items") table.items = [];
    const index = prose.join("\n") + "\n\n```jsonl\n" + records.map((r) => JSON.stringify(r)).join("\n") + "\n```\n";
    fs.writeFileSync("index.md", index.replace(/\n/g, eol));
    if (variant !== "no-table") fs.writeFileSync("r0-task-sources.json", JSON.stringify(table));
    else fs.rmSync("r0-task-sources.json", { force: true });
    if (variant === "contingency-no-file") fs.rmSync("approvals.jsonl", { force: true });
    else writeJsonl("approvals.jsonl", approvals);
    if (variant === "table-exists") fs.writeFileSync("r0-table.md", "other content\n");
    for (const cells of rows) if (cells[3] === "general-purpose (skill)") cells[3] = defaultCell + defaultSuffix;
    rows.push(["04", "close: final report, each item done or open", `review-process / ${dash}`, defaultCell + defaultSuffix, "pro (policy-effort)",
      `sonnet [harness-ref] ${arrow} "(default profile)" (skill, close turn)`, "undisclosed", "native-subagent / 1800s", rows[rows.length - 1][8],
      String(Number(rows[rows.length - 1][9]) + 1)]);
    const lines = [
      "| # | Step | Mode / Role | Agent | Effort | Model | Thinking | Route / Deadline | Project | Group |",
      "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |",
      ...rows.map((cells) => `| ${cells.join(" | ")} |`), "",
      `Source: ${origin}`, "Same todolist: none", `Contingency: ${contingency}`, `Agents: ${agents}`, `Ignored metadata: ${ignored}`,
    ];
    if (stepsBlock !== null) lines.push("Steps:", ...stepsBlock);
    if (policyRecords !== null) writeJsonl("policy.jsonl", policyRecords);
    fs.writeFileSync("expected.md", lines.join("\n") + "\n");
  },
  "same-todolist"() {
    const variant = process.argv[3] || "one";
    const { execFileSync } = require("child_process");
    clearSiblings();
    process.argv[3] = variant === "taskflow" ? "next-steps" : variant.startsWith("from-") ? "steps" : "default";
    scenarios["plan-table"]();
    const bad = "d".repeat(63) + "e";
    let listed = [];
    let source = null;
    const fromOf = (sha256) => ({ file: "/x/todolist.md", heading_line: 0, sha256, items: 3, marks: [] });
    if (variant === "from-document") listed = [sibling("a-plain"), sibling("b-steps", { sha: "c".repeat(64), from: fromOf("d".repeat(64)) })].sort();
    if (variant === "from-own-sha") {
      listed = [sibling("a-plain")];
      sibling("x-steps-other-document", { sha: "e".repeat(64), from: fromOf(bad) });
      sibling("x-plain-with-the-steps-hash", { sha: "e".repeat(64) });
    }
    if (variant === "plain-vs-from") {
      listed = [sibling("a-steps", { sha: "c".repeat(64), from: fromOf("d".repeat(64)) })];
      sibling("x-steps-other-document", { sha: "d".repeat(64), from: fromOf(bad) });
    }
    if (variant === "one") listed = [sibling("a-approved")];
    if (variant === "sorted") listed = [sibling("b-second"), sibling("a-first"), sibling("c-third")].sort();
    if (variant === "amended") listed = [sibling("a-amended", { amended: true })];
    if (variant === "excluded") {
      sibling("x-unapproved", { approved: false });
      sibling("x-other-key", { approvalKey: "other" });
      sibling("x-other-sha", { sha: bad });
      sibling("x-no-table", { table: false });
      sibling("x-not-ledger", { ledger: "none" });
      sibling("x-v1", { ledger: "v1" });
      fs.mkdirSync(path.join(runsDir(), "x-no-index"));
      fs.writeFileSync(path.join(runsDir(), "x-file.txt"), "not a run directory\n");
    }
    if (variant === "self") {
      writeJsonl("approvals.jsonl", [{ record: "approval", key: "ap1", kind: "user-plan", event_ref: "user message: plan approved",
        parent_approval_ref: null, scope: "all steps" }]);
    }
    if (variant === "taskflow") {
      const ws = path.dirname(path.dirname(runsDir()));
      const project = path.join(ws, "_projects", "pj");
      const taskFile = path.join(project, "tasks", "1_in_progress", "t.md");
      fs.mkdirSync(path.join(ws, "_projects", "_state"), { recursive: true });
      fs.mkdirSync(path.dirname(taskFile), { recursive: true });
      fs.writeFileSync(path.join(project, "index.md"), "# pj\n");
      fs.writeFileSync(taskFile, "# t\n\n## Next Steps\n\n1. step one\n\n<!-- @log:begin -->\n- 2026-11-10T10:00:00+09:00 [s:abcdef012345]: linked\n<!-- @log:end -->\n");
      const resolve = () => JSON.parse(execFileSync(process.execPath, [path.join(process.env.MO_SCRIPTS_DIR, "taskflow_pj.js"), "--ws", ws,
        "--next-steps", "abcdef012345", "pj"], { encoding: "utf8" }));
      const first = resolve();
      const line = `taskflow-task: pj; file: ${first.task}; section: Next Steps; items: 1; sha256: ${first.sha256}`;
      const approvedOne = sibling("t-listed", { sha: first.sha256, taskflowLine: line });
      sibling("t-unapproved", { sha: first.sha256, taskflowLine: line, approved: false });
      const withoutLine = sibling("t-no-line", { sha: first.sha256 });
      const found = resolve();
      const want = (name) => `${runsDir().split(path.sep).join("/")}/${name}`;
      if (!found.prior_runs.includes(approvedOne) || !found.prior_runs.includes(want("t-unapproved")) || found.prior_runs.includes(withoutLine)) {
        process.stderr.write(`fixture precondition failed: prior_runs ${JSON.stringify(found.prior_runs)}\n`);
        process.exit(3);
      }
      listed = found.prior_runs.filter((run) => fs.existsSync(path.join(run, "approvals.jsonl"))).concat([withoutLine]).sort();
      fs.writeFileSync("next-steps.json", JSON.stringify(found));
      const table = JSON.parse(fs.readFileSync("r0-task-sources.json", "utf8"));
      table.source = { kind: "taskflow-next-steps", file: found.task, heading_line: null, sha256: found.sha256 };
      fs.writeFileSync("r0-task-sources.json", JSON.stringify(table));
      source = `Source: taskflow-next-steps ${found.task} (linked_at ${found.linked_at}; prior_runs: ${found.prior_runs.join(", ")})`;
    }
    let expected = fs.readFileSync("expected.md", "utf8");
    if (source !== null) expected = expected.replace(/^Source: .*$/m, () => source);
    expected = expected.replace("Same todolist: none\n", () => `Same todolist: ${listed.length === 0 ? "none" : listed.join(", ")}\n`);
    fs.writeFileSync("expected.md", expected);
  },
  "same-todolist-dispatch"() {
    const variant = process.argv[3] || "unshown";
    clearSiblings();
    const built = buildBase();
    if (variant !== "with-delegation") built.ledger = built.ledger.filter((r) => r.record !== "delegation" && r.record !== "attempt");
    if (variant === "auto") {
      built.evidence.approvals[0] = { ...built.evidence.approvals[0], kind: "auto-invocation", event_ref: "user message: run it --auto" };
    }
    emit(built);
    fs.rmSync("r0-task-sources.json", { force: true });
    fs.rmSync("r0-table.md", { force: true });
    if (variant !== "no-source-table") {
      const steps = variant.startsWith("from");
      fs.writeFileSync("r0-task-sources.json", JSON.stringify({ plan: "r0", source: { kind: "document", file: "/x/todolist.md", heading_line: 0, sha256: (steps ? "e" : "d").repeat(64),
        ...(steps ? { from: { file: "/x/todolist.md", heading_line: 0, sha256: "d".repeat(64), items: 3, marks: [] } } : {}) },
        items: [{ item: 1, text: "a", mode: "survey", turns: ["01", "02", "03"], source: "user", evidence: { approvalRef: "ap1" } }] }));
    }
    const sib = variant === "no-sibling" ? null : sibling("sib");
    const shown = {
      unshown: "none", shown: sib, auto: sib, from: "none", "from-shown": sib, "shown-other": `${runsDir().split(path.sep).join("/")}/other`, prefix: `${sib}-2`,
      "shown-among": `${runsDir().split(path.sep).join("/")}/aaa, ${sib}`, "with-delegation": "none", "no-source-table": "none", "no-sibling": "none",
    }[variant];
    if (variant !== "no-table") {
      fs.writeFileSync("r0-table.md", `| # |\n| --- |\n\nSource: document /x/todolist.md (heading line 0)\nSame todolist: ${shown}\nContingency: none\n`);
    }
  },
  "close-parent"() {
    const variant = process.argv[3] || "ok";
    const built = buildBase();
    const parent = findTurn(built.ledger, "03");
    delete parent.role;
    Object.assign(parent, { mode: null, effort: null, effort_source: null, selection: null, dispatch_plan: { route: "parent" }, deadline: null });
    built.evidence.resolutions = built.evidence.resolutions.filter((r) => r.key !== "res-03");
    const fresh = variant === "fresh" || variant === "fresh-null-mode-native";
    built.noCloses = fresh;
    if (fresh) built.ledger = built.ledger.filter((r) => ["contract", "plan", "turn"].includes(r.record));
    else built.ledger.push({ record: "attempt", turn: "03", attempt: 1, delegation_id: null, reported_status: null, effective_status: "ok", file: "03-parent.md" });
    if (variant === "parent-mode") parent.mode = "execute";
    if (variant === "shell") findTurn(built.ledger, "02").dispatch_plan.route = "shell";
    if (variant === "native-null-mode") findTurn(built.ledger, "02").mode = null;
    if (variant === "parent-delegated") {
      built.ledger.push({ record: "delegation", id: "d3", owner: "03", owner_kind: "turn", plan: "r0", approval_ref: "ap1",
        resolution_ref: "res-02", policy_ref: "rp1", route: "native-subagent", actual_selection_args: { model: "sonnet" },
        call_ref: "task-03", reported_model: null, reported_thinking: null });
    }
    if (variant === "parent-reported") built.ledger[built.ledger.length - 1].reported_status = "ok";
    if (variant === "dispatch-early") built.ledger = built.ledger.filter((r) => !(r.record === "attempt" && r.turn !== "01") && !(r.record === "delegation" && r.owner !== "01"));
    if (variant === "dispatch-stopped") Object.assign(findRecord(built, "attempt", "turn", "02"), { reported_status: "blocked", effective_status: "blocked" });
    if (variant === "dispatch-parent-failed") Object.assign(findRecord(built, "attempt", "turn", "03"), { effective_status: "failed" });
    if (!fresh) withCloses(built);
    const close = built.ledger.find((r) => r.record === "turn" && r.kind === "close");
    if (variant === "no-close") {
      built.ledger = built.ledger.filter((r) => r !== close);
      built.noCloses = true;
    }
    if (variant === "close-middle") {
      built.ledger = built.ledger.filter((r) => r !== close);
      built.ledger.splice(built.ledger.indexOf(parent), 0, close);
    }
    if (variant === "close-mode") close.mode = "execute";
    if (variant === "close-inputs") close.inputs = ["01"];
    emit(built);
    const row = (item, text, mode, turns) => ({ item, text, mode, turns, source: "user", evidence: { approvalRef: "ap1" } });
    fs.writeFileSync("r0-task-sources.json", JSON.stringify({ plan: "r0", source: { kind: "document", file: "/x/todolist.md", heading_line: 0, sha256: "d".repeat(64) },
      items: [row(1, "survey the module layout", "survey", ["01"]), row(2, "implement the fix", "execute", ["02"]),
        row(3, "commit the change", variant === "fresh-null-mode-native" ? "execute" : null, ["03"])] }));
    fs.rmSync("r0-table.md", { force: true });
    clearSiblings();
    if (fresh) {
      built.evidence.resolutions.push(closeResolution("04"));
      writeJsonl("resolutions.jsonl", built.evidence.resolutions);
      fs.writeFileSync("close-request.json", JSON.stringify(closeRequest("04")));
      fs.writeFileSync("index.md", "# Run index\n\n```jsonl\n" + stamp(built.ledger).map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
    }
  },
  "close-end"() {
    const variant = process.argv[3] || "ok";
    const built = buildCloseRun();
    if (variant === "not-run") built.ledger = built.ledger.filter((r) => !(r.record === "delegation" && r.id === "d4") && !(r.record === "attempt" && r.turn === "04"));
    if (variant === "stopped") Object.assign(findRecord(built, "attempt", "turn", "04"), { reported_status: "needs-human", effective_status: "needs-human" });
    built.ledger.push({ record: "decision", key: "04a", parent: "04", decider: "human", file: "04a-decision.md" });
    built.ledger.push({ record: "decision", key: "02a", parent: "02", decider: "human", file: "02a-decision.md" });
    if (variant === "after-amend" || variant.startsWith("amended")) {
      const planned = { ...deepCopy(findTurn(built.ledger, "02")), plan: "r1", key: "05", step: 1, inputs: ["04"],
        budget_refs: { recovery_owner: "05", decision_owner: "05", restart_owner: "05" }, amendment_ref: "amend-1", amendment_item: "1" };
      const close = { ...deepCopy(findTurn(built.ledger, "04")), plan: "r1", key: "06", inputs: ["01", "02", "03", "05"],
        budget_refs: { recovery_owner: "06", decision_owner: "06", restart_owner: "06" } };
      built.ledger.push({ record: "amendment", key: "amend-1", plan: "r1", replaces: "r0", after_turn: "04", parent: "04", cause: "todolist",
        source_file: "04-review-process-tail.md", source_sha256: "f".repeat(64), supersedes: variant.includes("superseded") ? ["02"] : [], replacements: [{ key: "05", amendment_item: "1" }] },
      { record: "plan", id: "r1", replaces: "r0", after_turn: "04", approval_ref: "ap-tail", contingency_policy_ref: null }, planned, close);
      if (variant.startsWith("amended")) {
        built.ledger.push({ record: "attempt", turn: "05", attempt: 1, delegation_id: null, reported_status: "ok", effective_status: "ok", file: "05-execute.md" },
          { record: "attempt", turn: "06", attempt: 1, delegation_id: null, reported_status: "ok", effective_status: "ok", file: "06-review-process.md" });
      }
    }
    emit(built);
    fs.writeFileSync("index.md", "# Run index\n\n```jsonl\n" + stamp(built.ledger).map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
    writeCloseSources();
    const report = { items: ["- 1: done", "- 2: open", "- 3: done"], open: ["- O1 [item 2] the fix lacks its test (evidence: 02-execute.md)",
      "- O2 [handed 02] the design note still says the change is unimplemented (evidence: 02-execute.md)", "- O3 [undecided] which reading the check takes"] };
    if (variant === "none") Object.assign(report, { items: ["- 1: done", "- 2: done", "- 3: done"], open: ["- none"] });
    if (variant === "none-mixed") report.open.push("- none");
    if (variant === "item-missing") report.items.pop();
    if (variant === "item-twice") report.items.push("- 1: done");
    if (variant === "item-word") report.items[0] = "- 1: finished";
    if (variant === "open-no-point") report.open.shift();
    if (variant === "duplicate-id") report.open[2] = report.open[2].replace("O3", "O1");
    if (variant === "unknown-item") report.open[0] = report.open[0].replace("[item 2]", "[item 9]") + "\n- O4 [item 2] the fix lacks its test";
    if (variant === "unknown-turn") report.open[1] = report.open[1].replace("handed 02", "handed 07");
    if (variant === "empty-open") report.open = [];
    const fenced = variant === "fenced" ? ["```", "## Items", "- 1: done", "```"] : [];
    fs.writeFileSync("04-review-process.md", ["# Final report of the run", "", ...fenced, "## Items", ...report.items, "## Open", ...report.open, "",
      "## Settled results", "- items 1 and 3 are done (evidence: 01-survey.md, 03-parent.md)", ""].join("\r\n"));
    if (variant.startsWith("amended")) {
      const ids = { amended: ["1", "2", "3", "r1.1"], "amended-old-only": ["r1.1"], "amended-superseded": ["1", "3", "r1.1"],
        "amended-superseded-listed": ["1", "2", "3", "r1.1"], "amended-bare-tail-id": ["1", "2", "3", "1"] }[variant];
      fs.writeFileSync("06-review-process.md", ["## Items", ...ids.map((id) => `- ${id}: done`), "## Open", "- none", ""].join("\n"));
    }
    if (variant === "after-amend" || variant.startsWith("amended")) {
      const tail = { item: 1, text: "finish the fix", mode: "execute", turns: ["05"], source: "model", evidence: { approvalRef: "ap-tail" } };
      fs.writeFileSync("r1-task-sources.json", JSON.stringify({ plan: "r1", source: { kind: "tail", file: "/x/04-review-process-tail.md", heading_line: null, sha256: "f".repeat(64) }, items: [tail] }));
    } else fs.rmSync("r1-task-sources.json", { force: true });
    fs.rmSync("04-review-process-tail.md", { force: true });
    if (variant === "tail") fs.writeFileSync("04-review-process-tail.md", "1. write the missing test\n");
    const action = { record: "direct-action", began: "2026-12-06T19:00:00+09:00", ended: "2026-12-06T19:01:00+09:00", designation: "context",
      words: null, repo: "C:/work/repo", head_before: "a".repeat(40), head_after: "b".repeat(40),
      files: [{ path: "notes/design.md", before: "c".repeat(40), after: "d".repeat(40) }], declared: [] };
    const unmarked = { ...action, designation: "explicit-mode", words: "do the change yourself, no subagent" };
    fs.writeFileSync("direct-actions.jsonl", [action, unmarked].map((r) => JSON.stringify(r)).join("\n") + "\n");
    const disposition = (open, by, ref) => JSON.stringify({ record: "disposition", close: "04", open, by, ref });
    const dispositions = {
      disposed: [disposition("O1", "parent", 1), disposition("O2", "parent", 1), disposition("O3", "user", "04a")],
      "after-amend": [disposition("O1", "parent", 1), disposition("O2", "parent", 1), disposition("O3", "user", "04a")],
      undisposed: [disposition("O1", "parent", 1), disposition("O2", "parent", 1)],
      "bad-ref": [disposition("O1", "parent", 5), disposition("O2", "parent", 1), disposition("O3", "user", "04a")],
      "bad-line-ref": [disposition("O1", "parent", 2), disposition("O2", "parent", 1), disposition("O3", "user", "04a")],
      "other-decision": [disposition("O1", "parent", 1), disposition("O2", "parent", 1), disposition("O3", "user", "02a")],
      double: [disposition("O1", "parent", 1), disposition("O1", "user", "04a"), disposition("O2", "parent", 1), disposition("O3", "user", "04a")],
      "unknown-point": [disposition("O1", "parent", 1), disposition("O2", "parent", 1), disposition("O3", "user", "04a"), disposition("O9", "parent", 1)],
      "other-close": [JSON.stringify({ record: "disposition", close: "99", open: "O1", by: "parent", ref: 1 })],
    }[variant];
    fs.rmSync("close-dispositions.jsonl", { force: true });
    if (dispositions) fs.writeFileSync("close-dispositions.jsonl", dispositions.join("\n") + "\n");
  },
  "close-tail"() {
    const variant = process.argv[3] || "first";
    if (variant === "first" || variant === "answer") {
      const built = buildCloseRun();
      if (variant === "answer") built.ledger.push({ record: "decision", key: "04a", parent: "04", decider: "human", file: "04a-decision.md" });
      for (const name of ["approvals", "resolutions", "policy"]) writeJsonl(`${name}.jsonl`, built.evidence[name]);
      fs.writeFileSync("index.md", "# Run index\n\n```jsonl\n" + stamp(built.ledger).map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
      writeCloseSources();
      for (const name of fs.readdirSync(".")) if (/^r[1-9]-task-sources\.json$/.test(name)) fs.rmSync(name);
      if (variant === "answer") closeAnswerRound("04", "r0", "r1", "amend-1", "05");
      else closeTailRound("04-review-process.md", "r0", "r1", "amend-1", "05");
      return;
    }
    const text = fs.readFileSync("index.md", "utf8");
    const records = text.split("\n").filter((line) => line.startsWith("{")).map((line) => JSON.parse(line));
    const plans = records.filter((r) => r.record === "plan");
    const plan = plans[plans.length - 1].id;
    const turns = records.filter((r) => r.record === "turn" && r.plan === plan);
    const appended = [];
    for (const turn of turns) {
      const file = `${turn.key}-${turn.kind === "close" ? "review-process" : "execute"}.md`;
      appended.push({ record: "delegation", id: `d${turn.key}`, owner: turn.key, owner_kind: "turn", plan, approval_ref: plans[plans.length - 1].approval_ref,
        resolution_ref: turn.selection.resolution_ref, policy_ref: "rp1", route: "native-subagent", actual_selection_args: { model: "sonnet" },
        call_ref: `task-${turn.key}`, reported_model: "sonnet", reported_thinking: null, deadline: 1800 },
      { record: "attempt", turn: turn.key, attempt: 1, delegation_id: `d${turn.key}`, reported_status: "ok", effective_status: "ok", file });
    }
    const close = turns.find((t) => t.kind === "close");
    if (variant === "answer-next") appended.push({ record: "decision", key: `${close.key}a`, parent: close.key, decider: "human", file: `${close.key}a-decision.md` });
    const fence = text.lastIndexOf("```");
    fs.writeFileSync("index.md", text.slice(0, fence) + appended.map((r) => JSON.stringify(r)).join("\n") + "\n" + text.slice(fence));
    const next = Number(plan.slice(1)) + 1;
    const key = String(Number(close.key) + 1).padStart(2, "0");
    if (variant === "answer-next") closeAnswerRound(close.key, plan, `r${next}`, `amend-${next}`, key);
    else closeTailRound(`${close.key}-review-process.md`, plan, `r${next}`, `amend-${next}`, key);
  },
  "md-v2-index"() {
    const built = buildBase();
    emit(built);
    fs.writeFileSync("index.md", "# Run index\n\nprose above the block; the fenced block below is the ledger\n\n```json\n" + stamp(built.ledger).map((r) => JSON.stringify(r)).join("\n") + "\n```\n");
  },
};

const scenario = process.argv[2];
if (!scenario || !scenarios[scenario]) {
  process.stderr.write(`unknown scenario: ${scenario}\n`);
  process.exit(64);
}
scenarios[scenario]();
EOF

EV=(--approvals "$tmp/approvals.jsonl" --resolutions "$tmp/resolutions.jsonl" --policy "$tmp/policy.jsonl")

build() {
  (cd "$tmp" && node mk.js "$@")
}

expect_ok() {
  local label=$1; shift
  local out status
  set +e
    out=$(cd "$tmp" && node "$script" "$@" 2>&1)
    status=$?
  set -e
  if [[ $status -ne 0 ]]; then
    printf 'FAIL %s: expected OK, got exit %s: %s\n' "$label" "$status" "$out" >&2
    exit 1
  fi
  if [[ "$out" != OK* ]]; then
    printf 'FAIL %s: expected an OK line: %s\n' "$label" "$out" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_refused() {
  local label=$1 expected=$2; shift 2
  local out status
  set +e
    out=$(cd "$tmp" && node "$script" "$@" 2>&1)
    status=$?
  set -e
  if [[ $status -eq 0 ]]; then
    printf 'FAIL %s: mutation control accepted\n' "$label" >&2
    exit 1
  fi
  if [[ $status -ne 1 || "$out" == *VIOLATION* || "$out" != *"$expected"* ]]; then
    printf 'FAIL %s: wrong refusal (exit %s): %s\n' "$label" "$status" "$out" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_out() {
  local label=$1 expected=$2; shift 2
  local out status
  set +e
    out=$(cd "$tmp" && node "$script" "$@" 2>&1)
    status=$?
  set -e
  if [[ $status -ne 0 || "$out" != OK*"$expected"* ]]; then
    printf 'FAIL %s: expected an OK line containing %s (exit %s): %s\n' "$label" "$expected" "$status" "$out" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_violation() {
  local label=$1 expected=$2; shift 2
  local out status
  set +e
    out=$(cd "$tmp" && node "$script" "$@" 2>&1)
    status=$?
  set -e
  if [[ $status -eq 0 ]]; then
    printf 'FAIL %s: mutation control accepted\n' "$label" >&2
    exit 1
  fi
  if [[ $status -ne 1 || "$out" != *VIOLATION* || "$out" != *"$expected"* ]]; then
    printf 'FAIL %s: mutation hit the wrong predicate (exit %s): %s\n' "$label" "$status" "$out" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_lacks() {
  local label=$1 expected=$2 unexpected=$3; shift 3
  local out status
  set +e
    out=$(cd "$tmp" && node "$script" "$@" 2>&1)
    status=$?
  set -e
  if [[ $status -ne 1 || "$out" != *"$expected"* || "$out" == *"$unexpected"* ]]; then
    printf 'FAIL %s: expected exit 1 with %s and without %s (exit %s): %s\n' "$label" "$expected" "$unexpected" "$status" "$out" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_usage() {
  local label=$1 expected=$2; shift 2
  local out status
  set +e
    out=$(cd "$tmp" && node "$script" "$@" 2>&1)
    status=$?
  set -e
  if [[ $status -ne 64 || "$out" == *VIOLATION* || "$out" != *"$expected"* ]]; then
    printf 'FAIL %s: expected a usage error (exit %s): %s\n' "$label" "$status" "$out" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_table() {
  local label=$1; shift
  local status
  set +e
    (cd "$tmp" && node "$script" "$@" > out.txt 2> err.txt)
    status=$?
  set -e
  if [[ $status -ne 0 ]]; then
    printf 'FAIL %s: expected a table, got exit %s: %s\n' "$label" "$status" "$(cat "$tmp/err.txt")" >&2
    exit 1
  fi
  if ! cmp -s "$tmp/out.txt" "$tmp/expected.md" || ! cmp -s "$tmp/r0-table.md" "$tmp/expected.md"; then
    printf 'FAIL %s: the table differs from the expected one\n' "$label" >&2
    diff "$tmp/expected.md" "$tmp/out.txt" >&2 || true
    exit 1
  fi
  pass=$((pass + 1))
}

expect_auto_stop() {
  local label=$1 expected=$2 count=$3; shift 3
  local status violations
  set +e
    (cd "$tmp" && node "$script" "$@" > out.txt 2> err.txt)
    status=$?
  set -e
  violations=$(grep -c '^VIOLATION auto-stop: ' "$tmp/out.txt" || true)
  if [[ $status -ne 1 || -s "$tmp/err.txt" || "$violations" != "$count" ]] || ! grep -qF "VIOLATION auto-stop: $expected" "$tmp/out.txt"; then
    printf 'FAIL %s: expected exit 1 with %s auto-stop line(s) including %s (exit %s, %s found): %s\n' "$label" "$count" "$expected" "$status" "$violations" "$(cat "$tmp/out.txt" "$tmp/err.txt")" >&2
    exit 1
  fi
  if ! head -c "$(wc -c < "$tmp/expected.md")" "$tmp/out.txt" | cmp -s - "$tmp/expected.md" || ! cmp -s "$tmp/r0-table.md" "$tmp/expected.md"; then
    printf 'FAIL %s: the table before the auto-stop lines differs from the expected one\n' "$label" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

with_calls() {
  local helper=$1 label=$2 expected=$3 turn=$4; shift 4
  "$helper" "$label: Pi call" "$expected" dispatch-check --file ledger.jsonl --turn "$turn" --call pi.json "$@"
  "$helper" "$label: Claude Code call" "$expected" dispatch-check --file ledger.jsonl --turn "$turn" --call cc.json --deadline 1800 "$@"
}

build base
expect_ok "validate positive with evidence" validate --file ledger.jsonl "${EV[@]}"
expect_ok "audit positive with evidence" audit --file ledger.jsonl "${EV[@]}"
expect_ok "dispatch-check positive: Pi call" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
expect_ok "dispatch-check positive: Claude Code call" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
expect_refused "dispatch-check refuses a turn the ledger lacks" "turn unresolved: 09" dispatch-check --file ledger.jsonl --turn 09 --call pi.json "${EV[@]}"
expect_violation "validate without evidence files fails closed" "approval evidence required" validate --file ledger.jsonl

build rebind
expect_ok "rebind positive passes audit" audit --file ledger.jsonl "${EV[@]}"
expect_ok "dispatch-check on the rebind's approved binding with its first turn's remaining file: Claude Code call" dispatch-check --file ledger.jsonl --turn 04b --call cc.json --deadline 1800 "${EV[@]}"
expect_ok "dispatch-check on the rebind's approved binding with its first turn's remaining file: Pi call" dispatch-check --file ledger.jsonl --turn 04b --call pi.json "${EV[@]}"

build "dispatch-no-remaining"
with_calls expect_refused "dispatch-check refuses a rebind whose first turn has no remaining file" "04a-remaining.md (the remaining-steps file of 04b's first turn 04a) is not a regular file in the run directory" 04b "${EV[@]}"
expect_lacks "the rebind refusal states the missing file and no next step" "04a-remaining.md (the remaining-steps file of 04b's first turn 04a) is not a regular file in the run directory" "run remaining-steps" dispatch-check --file ledger.jsonl --turn 04b --call cc.json --deadline 1800 "${EV[@]}"
expect_ok "dispatch-check needs no remaining file for the rebind of a planned turn" dispatch-check --file ledger.jsonl --turn 03b --call pi.json "${EV[@]}"

build "dispatch-own-remaining"
with_calls expect_refused "dispatch-check refuses a rebind whose only remaining file is named after its own key" "04a-remaining.md (the remaining-steps file of 04b's first turn 04a) is not a regular file in the run directory" 04b "${EV[@]}"

build "dispatch-remaining-dir"
expect_refused "dispatch-check refuses a first turn's remaining path that is not a regular file" "04a-remaining.md (the remaining-steps file of 04b's first turn 04a) is not a regular file" dispatch-check --file ledger.jsonl --turn 04b --call cc.json --deadline 1800 "${EV[@]}"

build rebind-chain 04a
expect_ok "a two-step rebind chain passes audit" audit --file ledger.jsonl "${EV[@]}"
with_calls expect_out "dispatch-check follows a two-step rebind chain to its first turn's remaining file" "dispatch-check turn=04c" 04c "${EV[@]}"

build rebind-chain 04b 04c
with_calls expect_refused "dispatch-check refuses a two-step rebind chain whose first turn has no remaining file" "04a-remaining.md (the remaining-steps file of 04c's first turn 04a) is not a regular file in the run directory" 04c "${EV[@]}"

build decision-remaining
with_calls expect_refused "dispatch-check refuses a first-appearance decision turn without its remaining file" "02a-remaining.md is not a regular file in the run directory" 02a "${EV[@]}"

build decision-remaining 02a
with_calls expect_out "dispatch-check accepts a first-appearance decision turn with its remaining file" "dispatch-check turn=02a" 02a "${EV[@]}"

build "dispatch-stale-old-key"
with_calls expect_refused "dispatch-check refuses the stale key" "is superseded by amend-1" 04a "${EV[@]}"

build "dispatch-stale-no-amendment"
with_calls expect_refused "dispatch-check refuses a stale key with no amendment yet" "stale-plan; replan and approval required" 04a "${EV[@]}"

build "dispatch-blocked"
with_calls expect_refused "dispatch-check refuses a blocked turn" "is blocked; no re-dispatch" 03 "${EV[@]}"

build "dispatch-calls"
expect_violation "a Pi call with an agent scope the plan did not approve is rejected" "dispatch agentScope differs from the approved one (project vs omitted)" dispatch-check --file ledger.jsonl --turn 03 --call call-pi-scope.json "${EV[@]}"
expect_violation "a Pi call naming an agent the legacy plan never approved is rejected" "dispatch agent differs from the approved one (reviewer vs general-purpose)" dispatch-check --file ledger.jsonl --turn 03 --call call-pi-other-agent.json "${EV[@]}"
expect_violation "a Claude Code call naming another agent type is rejected" "dispatch agent differs from the approved one (Explore vs general-purpose)" dispatch-check --file ledger.jsonl --turn 02 --call call-cc-type.json --deadline 1800 "${EV[@]}"
expect_usage "dispatch-check needs a turn key" "--turn is required" dispatch-check --file ledger.jsonl --call pi.json "${EV[@]}"
expect_usage "dispatch-check rejects a malformed turn key" "invalid turn key: 3" dispatch-check --file ledger.jsonl --turn 3 --call pi.json "${EV[@]}"
expect_usage "dispatch-check needs a call file" "--call is required" dispatch-check --file ledger.jsonl --turn 03 "${EV[@]}"
expect_usage "the dispatch description flag is no longer accepted" "unknown argument: --dispatch" dispatch-check --file ledger.jsonl --dispatch dispatch.json "${EV[@]}"
while IFS='|' read -r call reason what; do
  expect_usage "dispatch-check rejects $what" "$reason" dispatch-check --file ledger.jsonl --turn 03 --call "$call" "${EV[@]}"
done <<'CASES'
call-absent.json|cannot read the call file|a missing call file
call-not-json.json|the call file is not JSON|a call file that is not JSON
call-array.json|the call is not a JSON object|a call that is not an object
call-empty.json|the call matches no harness shape|an empty call
call-old.json|the call matches no harness shape|a call in the old dispatch description form
call-mixed.json|the call matches both harness shapes|a call mixing both harness shapes
call-pi-extra.json|unlisted turn|a Pi call with an unlisted field
call-pi-no-timeout.json|missing timeout|a Pi call without a timeout
call-pi-nested.json|field values do not match|a Pi call that allows nesting
call-pi-timeout-text.json|field values do not match|a Pi call whose timeout is text
call-pi-bad-scope.json|field values do not match|a Pi call with an unknown agent scope
call-cc-foreground.json|field values do not match|a Claude Code call in the foreground
call-cc-model-number.json|field values do not match|a Claude Code call whose model is not text
CASES

build "dispatch-agents"
expect_ok "a Pi call carrying the approved agent and scope passes" dispatch-check --file ledger.jsonl --turn 03 --call pi-reviewer-user.json "${EV[@]}"
expect_violation "a Pi call omitting the approved agentScope is rejected" "dispatch agentScope differs from the approved one (omitted vs user)" dispatch-check --file ledger.jsonl --turn 03 --call pi-reviewer.json "${EV[@]}"
expect_violation "a Pi call with another agentScope is rejected" "dispatch agentScope differs from the approved one (both vs user)" dispatch-check --file ledger.jsonl --turn 03 --call pi-reviewer-both.json "${EV[@]}"
expect_violation "a Pi call with the default agent against an approved agent is rejected" "dispatch agent differs from the approved one (general-purpose vs reviewer)" dispatch-check --file ledger.jsonl --turn 03 --call pi-default-user.json "${EV[@]}"
expect_ok "a Pi call carrying the approved agent and no scope passes" dispatch-check --file ledger.jsonl --turn 02 --call pi-reviewer.json "${EV[@]}"
expect_violation "a Pi call adding a scope the plan did not approve is rejected" "dispatch agentScope differs from the approved one (user vs omitted)" dispatch-check --file ledger.jsonl --turn 02 --call pi-reviewer-user.json "${EV[@]}"
expect_ok "a Claude Code call naming the approved agent type passes" dispatch-check --file ledger.jsonl --turn 02 --call cc-reviewer.json --deadline 1800 "${EV[@]}"
expect_violation "a Claude Code call naming the default type against an approved agent is rejected" "dispatch agent differs from the approved one (general-purpose vs reviewer)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
expect_violation "a Claude Code call against a plan that approved an agentScope is rejected" "a Claude Code call carries no agentScope; the plan approved user" dispatch-check --file ledger.jsonl --turn 03 --call cc-reviewer.json --deadline 1800 "${EV[@]}"

for variant in match pi-scope legacy-default; do
  build agent-records "$variant"
  expect_ok "$variant: validate accepts the recorded agent fields" validate --file ledger.jsonl "${EV[@]}"
  expect_ok "$variant: audit accepts the recorded agent fields" audit --file ledger.jsonl "${EV[@]}"
done
while IFS='|' read -r variant operation reason; do
  build agent-records "$variant"
  expect_violation "agent-records $variant is rejected" "$reason" "$operation" --file ledger.jsonl "${EV[@]}"
done <<'CASES'
mismatch|audit|delegation agent differs from the approved dispatch_plan agent (general-purpose vs reviewer)
delegation-omits|audit|delegation agent differs from the approved dispatch_plan agent (general-purpose vs reviewer)
delegation-other|audit|delegation agent differs from the approved dispatch_plan agent (reviewer vs general-purpose)
bad-plan-agent|validate|dispatch_plan.agent must be an agent name
bad-scope|validate|dispatch_plan.agent_scope not in user|project|both
bad-delegation-agent|validate|delegation.agent must be an agent name
CASES

for variant in found tools-inherited star-tools shell-with-specifier specifier-denial tools-unknown last-found; do
  build agent-status "$variant"
  expect_ok "agent-status $variant: validate accepts the agent record" validate --file ledger.jsonl "${EV[@]}"
  expect_ok "agent-status $variant: audit accepts the agent record" audit --file ledger.jsonl "${EV[@]}"
  expect_ok "agent-status $variant: dispatch-check passes a Pi call naming the agent" dispatch-check --file ledger.jsonl --turn 02 --call pi-reviewer.json "${EV[@]}"
  case "$variant" in
    tools-inherited) cc_reason="agent reviewer can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)" ;;
    star-tools) cc_reason="agent reviewer can start a subagent on Claude Code (its tools include Agent)" ;;
    tools-unknown) cc_reason="agent reviewer can start a subagent on Claude Code (its tools are unknown, so the exclusion of Agent cannot be shown)" ;;
    *) cc_reason= ;;
  esac
  if [ -z "$cc_reason" ]; then
    expect_ok "agent-status $variant: dispatch-check passes a Claude Code call naming the agent" dispatch-check --file ledger.jsonl --turn 02 --call cc-reviewer.json --deadline 1800 "${EV[@]}"
  else
    expect_violation "agent-status $variant: dispatch-check rejects a Claude Code call naming an agent that can delegate" "$cc_reason" dispatch-check --file ledger.jsonl --turn 02 --call cc-reviewer.json --deadline 1800 "${EV[@]}"
  fi
done
build agent-status default-found
expect_ok "a recorded built-in general-purpose passes validate" validate --file ledger.jsonl "${EV[@]}"
expect_ok "a recorded built-in general-purpose passes dispatch-check" dispatch-check --file ledger.jsonl --turn 02 --call pi.json "${EV[@]}"
while IFS='|' read -r variant reason; do
  build agent-status "$variant"
  expect_violation "agent-status $variant: validate rejects the plan" "$reason" validate --file ledger.jsonl "${EV[@]}"
  expect_violation "agent-status $variant: audit rejects the plan" "$reason" audit --file ledger.jsonl "${EV[@]}"
  expect_violation "agent-status $variant: dispatch-check rejects a Pi call" "$reason" dispatch-check --file ledger.jsonl --turn 02 --call pi-reviewer.json "${EV[@]}"
  expect_violation "agent-status $variant: dispatch-check rejects a Claude Code call" "$reason" dispatch-check --file ledger.jsonl --turn 02 --call cc-reviewer.json --deadline 1800 "${EV[@]}"
done <<'CASES'
not-found|agent reviewer was not found (scope omitted): a plan using it cannot be approved or dispatched
last-not-found|agent reviewer was not found (scope omitted): a plan using it cannot be approved or dispatched
no-record|agent reviewer has no agent record in the policy evidence (scope omitted)
read-only|agent reviewer cannot write the turn's deliverable: its tools hold no write tool or shell
empty-tools|agent reviewer cannot write the turn's deliverable: its tools hold no write tool or shell
denied-write|agent reviewer cannot write the turn's deliverable: its tools hold no write tool or shell
extension-write|agent reviewer cannot write the turn's deliverable: its tools hold no write tool or shell
inherited-all-denied|agent reviewer cannot write the turn's deliverable: its tools hold no write tool or shell
CASES
build agent-status default-read-only
with_calls expect_violation "a user general-purpose definition without a write tool is rejected like any other agent" "agent general-purpose cannot write the turn's deliverable" 02 "${EV[@]}"
while IFS='|' read -r variant reason; do
  build agent-status "$variant"
  expect_violation "agent-status $variant: validate rejects the record" "$reason" validate --file ledger.jsonl "${EV[@]}"
  expect_violation "agent-status $variant: audit rejects the record" "$reason" audit --file ledger.jsonl "${EV[@]}"
done <<'CASES'
bad-source|source not in user|project|built-in|plugin|null
bad-tools|tools must be a list of names or null
bad-model|model must be a list of names or null
bad-state|state not in found|not-found|tools-unknown
bad-scope|scope not in user|project|both|null
bad-trusted|project_trusted must be true, false or null
bad-description|description must be text or null
user-without-file|a user definition names its file
builtin-with-file|a built-in agent has no definition file
not-found-with-tools|a not-found record carries no definition (tools is not null)
unknown-with-tools|a tools-unknown record has null tools and disallowedTools
CASES
while IFS='|' read -r variant reason; do
  build agent-status "$variant"
  expect_refused "agent-status $variant: validate refuses the evidence file" "$reason" validate --file ledger.jsonl "${EV[@]}"
done <<'CASES'
missing-grounds|agent misses grounds
extra-key|agent has unlisted keys: digest
duplicate-key|duplicate agent key at line 4: agx
CASES
build agent-superseded
expect_ok "a superseded turn that names a not-found agent does not fail the audit" audit --file ledger.jsonl "${EV[@]}"

for variant in kept kept-default; do
  build rebind-agent "$variant"
  expect_ok "rebind-agent $variant: a rebind that keeps the agent and scope passes the audit" audit --file ledger.jsonl "${EV[@]}"
done
for variant in changed dropped scope-changed; do
  build rebind-agent "$variant"
  expect_violation "rebind-agent $variant: a rebind that changes the agent or scope is rejected" "rebind keeps the agent and agent scope" audit --file ledger.jsonl "${EV[@]}"
done

for variant in plain inherited inherited-scope debug-default; do
  build inserted-agents "$variant"
  expect_ok "inserted-agents $variant: validate accepts the inserted turns' agents" validate --file ledger.jsonl "${EV[@]}"
  expect_ok "inserted-agents $variant: audit accepts the inserted turns' agents" audit --file ledger.jsonl "${EV[@]}"
done
while IFS='|' read -r variant reason; do
  build inserted-agents "$variant"
  expect_violation "inserted-agents $variant: validate rejects it" "$reason" validate --file ledger.jsonl "${EV[@]}"
  expect_violation "inserted-agents $variant: audit rejects it" "$reason" audit --file ledger.jsonl "${EV[@]}"
done <<'CASES'
rerun-default|an inserted decision-rerun turn carries the agent of its origin turn 02 (general-purpose vs reviewer)
rerun-scope|an inserted decision-rerun turn carries the agent of its origin turn 02 (reviewer vs reviewer [user])
decision-turn-agent|an inserted decision-turn turn names general-purpose (got reviewer)
debug-agent|an inserted recovery-debug turn names general-purpose (got reviewer)
CASES
build inserted-agents rerun-default
expect_violation "dispatch-check rejects an inserted rerun whose agent is not its origin turn's" "an inserted decision-rerun turn carries the agent of its origin turn 02" dispatch-check --file ledger.jsonl --turn 02b --call pi.json "${EV[@]}"

for variant in ok listed-and-denied allowlist; do
  build cc-default "$variant"
  expect_ok "cc-default $variant: validate accepts the recorded default agent" validate --file ledger.jsonl "${EV[@]}"
  expect_ok "cc-default $variant: audit accepts the recorded default agent" audit --file ledger.jsonl "${EV[@]}"
  expect_ok "cc-default $variant: dispatch-check passes a Claude Code call naming the default agent" dispatch-check --file ledger.jsonl --turn 02 --call cc-default.json --deadline 1800 "${EV[@]}"
done
build cc-default ok
expect_violation "a Claude Code call naming general-purpose against a recorded default agent is rejected" "dispatch agent differs from the approved one (general-purpose vs orchestrator-turn)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
expect_violation "a Pi call naming general-purpose against a recorded default agent is rejected" "dispatch agent differs from the approved one (general-purpose vs orchestrator-turn)" dispatch-check --file ledger.jsonl --turn 02 --call pi.json "${EV[@]}"
while IFS='|' read -r variant reason; do
  build cc-default "$variant"
  expect_violation "cc-default $variant: validate rejects the recorded default agent" "$reason" validate --file ledger.jsonl "${EV[@]}"
  expect_violation "cc-default $variant: audit rejects the recorded default agent" "$reason" audit --file ledger.jsonl "${EV[@]}"
  expect_violation "cc-default $variant: dispatch-check rejects a Claude Code call naming it" "$reason" dispatch-check --file ledger.jsonl --turn 02 --call cc-default.json --deadline 1800 "${EV[@]}"
done <<'CASES'
inherits|agent orchestrator-turn can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)
skill-denied|agent orchestrator-turn can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)
specifier|agent orchestrator-turn can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)
task-denied|agent orchestrator-turn can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)
grants-agent|agent orchestrator-turn can start a subagent on Claude Code (its tools include Agent)
grants-task|agent orchestrator-turn can start a subagent on Claude Code (its tools include Agent)
unknown|agent orchestrator-turn can start a subagent on Claude Code (its tools are unknown, so the exclusion of Agent cannot be shown)
no-record|agent orchestrator-turn has no agent record in the policy evidence (scope omitted)
CASES
build cc-default bad-default
expect_violation "a contract default_agent that is not a name is rejected by validate" "contract.default_agent must be an agent name" validate --file ledger.jsonl "${EV[@]}"
expect_violation "a contract default_agent that is not a name is rejected by audit" "contract.default_agent must be an agent name" audit --file ledger.jsonl "${EV[@]}"

build cc-general-purpose none
expect_ok "a run recording no default agent still validates" validate --file ledger.jsonl "${EV[@]}"
expect_ok "a Pi call naming the built-in general-purpose passes without an agent record" dispatch-check --file ledger.jsonl --turn 02 --call pi.json "${EV[@]}"
expect_violation "a Claude Code call naming the built-in general-purpose is rejected: no record excludes Agent" "agent general-purpose can start a subagent on Claude Code (it has no agent record excluding Agent)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
build cc-general-purpose inherits
expect_ok "a Pi call naming a recorded general-purpose that inherits every tool passes" dispatch-check --file ledger.jsonl --turn 02 --call pi.json "${EV[@]}"
expect_violation "a Claude Code call naming a recorded general-purpose that inherits every tool is rejected" "agent general-purpose can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
build cc-general-purpose denied
expect_ok "a Claude Code call naming a recorded general-purpose with Agent excluded passes" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"

build inserted-agents plain
(cd "$tmp" && node -e '
  const fs = require("fs");
  const path = require("path");
  const sentence = require(process.argv[1]).lastReply;
  const here = process.cwd().split(path.sep).join("/");
  const base = JSON.parse(fs.readFileSync("pi.json", "utf8"));
  const named = (file) => sentence.replace("<last reply path>", file);
  fs.writeFileSync("02-review-last-reply.md", "reply: complete\n");
  fs.mkdirSync("elsewhere", { recursive: true });
  fs.writeFileSync("elsewhere/02-review-last-reply.md", "reply: complete\n");
  const write = (name, extra) => fs.writeFileSync(name, JSON.stringify({ ...base, ...extra }));
  write("pi-handoff.json", { contextMode: "handoff", handoff: named(`${here}/02-review-last-reply.md`) });
  write("pi-handoff-missing.json", { contextMode: "handoff", handoff: named(`${here}/absent-last-reply.md`) });
  write("pi-handoff-outside.json", { contextMode: "handoff", handoff: named(`${here}/elsewhere/02-review-last-reply.md`) });
  write("pi-handoff-free.json", { contextMode: "handoff", handoff: "Read the earlier reply first." });
  write("pi-handoff-half.json", { contextMode: "handoff" });
  write("pi-handoff-inherit.json", { contextMode: "inherit", handoff: named(`${here}/02-review-last-reply.md`) });
' "$(cd "$root/scripts" && (pwd -W 2>/dev/null || pwd))/prompt_fragments.json")
expect_ok "dispatch-check passes a decision-rerun whose handoff names a record in the run directory" dispatch-check --file ledger.jsonl --turn 02b --call pi-handoff.json "${EV[@]}"
expect_violation "dispatch-check refuses a handoff on a turn that is not a decision-rerun" "only a decision-rerun carries a handoff; 02 is planned" dispatch-check --file ledger.jsonl --turn 02 --call pi-handoff.json "${EV[@]}"
expect_violation "dispatch-check refuses a handoff naming a missing record" "absent-last-reply.md, which is not a regular file in the run directory" dispatch-check --file ledger.jsonl --turn 02b --call pi-handoff-missing.json "${EV[@]}"
expect_violation "dispatch-check refuses a handoff naming a record outside the run directory" "elsewhere/02-review-last-reply.md, which is not a regular file in the run directory" dispatch-check --file ledger.jsonl --turn 02b --call pi-handoff-outside.json "${EV[@]}"
expect_violation "dispatch-check refuses a handoff that is not the generated sentence" "the handoff is not the assemble_turn.js sentence" dispatch-check --file ledger.jsonl --turn 02b --call pi-handoff-free.json "${EV[@]}"
expect_usage "dispatch-check rejects contextMode without handoff" "pi call field values do not match" dispatch-check --file ledger.jsonl --turn 02b --call pi-handoff-half.json "${EV[@]}"
expect_usage "dispatch-check rejects a contextMode other than handoff" "pi call field values do not match" dispatch-check --file ledger.jsonl --turn 02b --call pi-handoff-inherit.json "${EV[@]}"

mutant_dir="$tmp/mutant"
mkdir -p "$mutant_dir"
for name in delegation_plan gate_util amend_todolist task_sources taskflow_pj parent_step; do
  cp "$root/scripts/$name.js" "$mutant_dir/$name.js"
done
real_script=$script
while IFS='|' read -r label original replacement call scoped reason; do
  cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
  (cd "$tmp" && node -e '
    const fs = require("fs");
    const [file, original, replacement] = process.argv.slice(1);
    const source = fs.readFileSync(file, "utf8");
    if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
    fs.writeFileSync(file, source.replace(original, replacement));
  ' "$mutant_dir/delegation_plan.js" "$original" "$replacement")
  build dispatch-agents
  script="$mutant_dir/delegation_plan.js"
  expect_ok "control: a dispatch-check without the $label comparison passes $call" dispatch-check --file ledger.jsonl --turn 03 --call "$call" "${EV[@]}"
  script=$real_script
  expect_violation "the revised dispatch-check rejects $call" "$reason" dispatch-check --file ledger.jsonl --turn 03 --call "$call" "${EV[@]}"
done <<'CASES'
agent|checker.check(call.agent === approvedAgent,|checker.check(true,|pi-default-user.json||dispatch agent differs from the approved one (general-purpose vs reviewer)
agentScope|checker.check(call.agentScope === plan.agent_scope,|checker.check(true,|pi-reviewer-both.json||dispatch agentScope differs from the approved one (both vs user)
CASES
while IFS='|' read -r label original replacement variant turn call reason; do
  cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
  (cd "$tmp" && node -e '
    const fs = require("fs");
    const [file, original, replacement] = process.argv.slice(1);
    const source = fs.readFileSync(file, "utf8");
    if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
    fs.writeFileSync(file, source.replace(original, replacement));
  ' "$mutant_dir/delegation_plan.js" "$original" "$replacement")
  build $variant
  script="$mutant_dir/delegation_plan.js"
  expect_ok "control: a dispatch-check without the $label check passes $call" dispatch-check --file ledger.jsonl --turn "$turn" --call "$call" "${EV[@]}"
  script=$real_script
  expect_violation "the revised dispatch-check rejects $call" "$reason" dispatch-check --file ledger.jsonl --turn "$turn" --call "$call" "${EV[@]}"
done <<'CASES'
not-found agent|this.check(record.state !== "not-found",|this.check(true,|agent-status not-found|02|pi-reviewer.json|agent reviewer was not found
unwritable agent|this.check(!agentCannotWrite(record),|this.check(true,|agent-status read-only|02|pi-reviewer.json|agent reviewer cannot write the turn's deliverable
missing agent record|this.check(name === DEFAULT_AGENT, where, `agent ${name} has no agent record|this.check(true, where, `agent ${name} has no agent record|agent-status no-record|02|pi-reviewer.json|agent reviewer has no agent record
inserted agent|this.check(own.name === inherited.name && own.scope === inherited.scope,|this.check(true,|inserted-agents rerun-default|02b|pi.json|an inserted decision-rerun turn carries the agent of its origin turn 02
CASES
while IFS='|' read -r label original replacement family variant call reason; do
  cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
  (cd "$tmp" && node -e '
    const fs = require("fs");
    const [file, original, replacement] = process.argv.slice(1);
    const source = fs.readFileSync(file, "utf8");
    if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
    fs.writeFileSync(file, source.replace(original, replacement));
  ' "$mutant_dir/delegation_plan.js" "$original" "$replacement")
  build "$family" "$variant"
  script="$mutant_dir/delegation_plan.js"
  expect_ok "control: a dispatch-check without the $label passes $call" dispatch-check --file ledger.jsonl --turn 02 --call "$call" --deadline 1800 "${EV[@]}"
  script=$real_script
  expect_violation "the revised dispatch-check rejects $call under $label" "$reason" dispatch-check --file ledger.jsonl --turn 02 --call "$call" --deadline 1800 "${EV[@]}"
done <<'CASES'
delegation grant check|this.check(reason === null, where,|this.check(true, where,|cc-default|grants-agent|cc-default.json|agent orchestrator-turn can start a subagent on Claude Code (its tools include Agent)
built-in default record check|if (name === DEFAULT_AGENT && this.onClaudeCode) {|if (false) {|cc-general-purpose|none|cc.json|agent general-purpose can start a subagent on Claude Code (it has no agent record excluding Agent)
run default comparison|? checker.runDefault : plan.agent;|? DEFAULT_AGENT : plan.agent;|cc-default|ok|cc.json|dispatch agent differs from the approved one (general-purpose vs orchestrator-turn)
call-shape trigger|checker.ccCall = call.harness === "cc";|checker.ccCall = false;|cc-general-purpose|inherits|cc.json|agent general-purpose can start a subagent on Claude Code (its record shows every tool inherited and no exclusion of Agent)
CASES
build plan-table cc-default-delegates
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
(cd "$tmp" && node -e '
  const fs = require("fs");
  const file = process.argv[1];
  const source = fs.readFileSync(file, "utf8");
  const original = "if (status !== \"\" || delegates !== \"\") autoStops.push";
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, "if (status !== \"\") autoStops.push"));
' "$mutant_dir/delegation_plan.js")
script="$mutant_dir/delegation_plan.js"
expect_table "control: a plan-table without the can-delegate auto-stop passes a delegating default agent under --auto" plan-table --file index.md --auto
script=$real_script
build "dispatch-calls"
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
(cd "$tmp" && node -e '
  const fs = require("fs");
  const file = process.argv[1];
  const source = fs.readFileSync(file, "utf8");
  const original = "checker.check(call.agent === approvedAgent,";
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, "checker.check(true,"));
' "$mutant_dir/delegation_plan.js")
script="$mutant_dir/delegation_plan.js"
expect_ok "control: a dispatch-check without the agent comparison passes a Pi call naming another agent than the legacy plan's" dispatch-check --file ledger.jsonl --turn 03 --call call-pi-other-agent.json "${EV[@]}"
script=$real_script

build rebind-agent changed
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
(cd "$tmp" && node -e '
  const fs = require("fs");
  const file = process.argv[1];
  const source = fs.readFileSync(file, "utf8");
  const original = "this.check((entry.dispatch_plan?.agent ?? this.runDefault) === (old.dispatch_plan?.agent ?? this.runDefault)";
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, "this.check(true || (entry.dispatch_plan?.agent ?? this.runDefault) === (old.dispatch_plan?.agent ?? this.runDefault)"));
' "$mutant_dir/delegation_plan.js")
script="$mutant_dir/delegation_plan.js"
expect_ok "control: an audit without the rebind agent comparison passes a rebind that changes the agent" audit --file ledger.jsonl "${EV[@]}"
build rebind-agent scope-changed
expect_ok "control: an audit without the rebind agent comparison passes a rebind that changes the scope" audit --file ledger.jsonl "${EV[@]}"
script=$real_script

build "v1-ledger"
expect_refused "v1 ledger is refused" "not a mo-delegation-v2 ledger" validate --file ledger.jsonl "${EV[@]}"

build corrupt
expect_refused "unparseable ledger line is refused" "unparseable ledger line" validate --file ledger.jsonl "${EV[@]}"

build "extra-key"
expect_violation "unlisted turn key is rejected" "unlisted key: model" validate --file ledger.jsonl "${EV[@]}"

build "missing-key"
expect_violation "missing required key is rejected" "missing key: effort_source" validate --file ledger.jsonl "${EV[@]}"

build "rebind-kind"
expect_violation "rebind kind change is rejected" "rebind keeps kind" audit --file ledger.jsonl "${EV[@]}"

build "rebind-budget"
expect_violation "rebind budget_refs change is rejected" "rebind keeps budget_refs" audit --file ledger.jsonl "${EV[@]}"

build "rebind-parent"
expect_violation "rebind loop parent change is rejected" "rebind keeps the loop parent" audit --file ledger.jsonl "${EV[@]}"

build "rebind-cycle"
expect_violation "rebind cycle is rejected" "rebinds chain is cyclic" audit --file ledger.jsonl "${EV[@]}"
expect_refused "dispatch-check stops at a rebind cycle on the last turn reached" "90b-remaining.md (the remaining-steps file of 90a's first turn 90b) is not a regular file in the run directory" dispatch-check --file ledger.jsonl --turn 90a --call cc.json --deadline 1800 "${EV[@]}"

build "rebind-branch"
expect_violation "branching rebinds are rejected" "branching successors rebind one target" audit --file ledger.jsonl "${EV[@]}"

build "decision-rerun-human-parent"
expect_ok "decision-rerun may name the human decision record as parent and input" validate --file ledger.jsonl "${EV[@]}"
expect_ok "audit accepts a decision-rerun under a human decision record" audit --file ledger.jsonl "${EV[@]}"
expect_ok "dispatch-check needs no remaining file for a decision-rerun" dispatch-check --file ledger.jsonl --turn 02b --call cc.json --deadline 1800 "${EV[@]}"

build "decision-parent-reexecute"
expect_ok "recovery-reexecute may name the human decision record as parent and input" validate --file ledger.jsonl "${EV[@]}"
expect_ok "audit accepts a recovery-reexecute under a human decision record" audit --file ledger.jsonl "${EV[@]}"

build "decision-parent-wrong-kind"
expect_violation "a recovery-debug may not have a decision record as parent" "parent reference unresolved: 02a" validate --file ledger.jsonl "${EV[@]}"

build "decision-input-planned"
expect_ok "a planned turn may list a decision record in inputs" validate --file ledger.jsonl "${EV[@]}"

build "decision-rerun-inherits-decision"
expect_violation "inherits stays a turn reference on a decision-rerun" "inherits reference unresolved: 02a" validate --file ledger.jsonl "${EV[@]}"

build "planned-parent"
expect_violation "planned turn with a parent is rejected" "planned turn has null parent" validate --file ledger.jsonl "${EV[@]}"

build "dynamic-orphan"
expect_violation "dynamic turn without a parent is rejected" "dynamic turn needs its loop parent" validate --file ledger.jsonl "${EV[@]}"

build "recorded-digest-fields"
expect_ok "digest fields of a recorded run are read and not inspected" validate --file ledger.jsonl "${EV[@]}"

build "auto-alias"
expect_violation "auto-invocation over a non-exact match is rejected" "auto-invocation needs exact resolution" validate --file ledger.jsonl "${EV[@]}"

build "auto-exact-ok"
expect_ok "auto-invocation over exact matches passes" validate --file ledger.jsonl "${EV[@]}"

build "auto-no-flag"
expect_violation "auto-invocation whose event_ref has no --auto is rejected" "must contain the invocation's --auto" validate --file ledger.jsonl "${EV[@]}"

build "auto-other-flag"
expect_violation "a longer flag does not count as --auto" "must contain the invocation's --auto" validate --file ledger.jsonl "${EV[@]}"

build "env-invalid"
expect_violation "skill default over an invalid environment state is rejected" "skill default requires environment state" validate --file ledger.jsonl "${EV[@]}"

build "stale-reported"
expect_violation "stale-plan with a reported status is rejected" "effective-only" audit --file ledger.jsonl "${EV[@]}"

build "stale-retry"
expect_violation "attempt after stale-plan on the same key is rejected" "no attempt after stale-plan" audit --file ledger.jsonl "${EV[@]}"

build "stale-successor"
expect_violation "dynamic successor of a stale turn without an amendment is rejected" "without an amendment superseding it" audit --file ledger.jsonl "${EV[@]}"

build "contradiction-ok"
expect_violation "reported model contradiction without blocked is rejected" "turn must be blocked" audit --file ledger.jsonl "${EV[@]}"
build "contradiction-ok" blocked
expect_ok "audit accepts a correctly blocked model contradiction" audit --file ledger.jsonl "${EV[@]}"

build "delegation-orphan"
expect_violation "delegation without an attempt is rejected" "at least one attempt" audit --file ledger.jsonl "${EV[@]}"

build "judge-attempt"
expect_violation "judge delegation with an attempt is rejected" "a judge delegation creates no attempt" audit --file ledger.jsonl "${EV[@]}"

build "null-ok"
expect_violation "reported_status null on a classified turn is rejected" "unstarted paths" audit --file ledger.jsonl "${EV[@]}"

build "steered"
expect_ok "audit accepts a reported ok read as effective needs-human" audit --file ledger.jsonl "${EV[@]}"
build "steered" null
expect_violation "reported_status null with effective needs-human is rejected" "unstarted paths (got needs-human)" audit --file ledger.jsonl "${EV[@]}"

build "both-args"
expect_violation "model and effort together are rejected" "exactly one of model|effort|resolution_ref" audit --file ledger.jsonl "${EV[@]}"

build "route-mismatch"
expect_violation "delegation route disagreement is rejected" "delegation route agrees with dispatch_plan" audit --file ledger.jsonl "${EV[@]}"

build "superseded-attempt"
expect_violation "attempt for a superseded turn is rejected" "attempt for a superseded turn" audit --file ledger.jsonl "${EV[@]}"

build "incomplete-supersedes"
expect_violation "incomplete tail supersedes is rejected" "is not superseded" audit --file ledger.jsonl "${EV[@]}"

build "todolist-parent"
expect_violation "amendment-derived planned turn with a parent is rejected" "planned turn has null parent" audit --file ledger.jsonl "${EV[@]}"

for variant in model human complete retain split observed-input human-continue model-human-approval split-item literal-escape; do
  build amend-command "$variant"
  expect_ok "$variant writes audited replacement records" amend-todolist --file index.md --input proposal.json "${EV[@]}"
  expect_ok "$variant published ledger audits" audit --file index.md "${EV[@]}"
  (cd "$tmp" && node -e '
    const fs = require("node:fs"), assert = require("node:assert/strict");
    const before = fs.readFileSync("before.md", "utf8"), after = fs.readFileSync("index.md", "utf8");
    const close = before.indexOf("\r\n```\r\n") + 2;
    assert.ok(after.startsWith(before.slice(0, close)) && after.endsWith(before.slice(close)));
    const rows = after.slice(close, after.indexOf("```\r\n", close)).trim().split("\r\n").map(JSON.parse);
    const [amend, plan, ...turns] = rows;
    const closeTurn = turns.pop();
    assert.deepEqual([closeTurn.kind, closeTurn.key, closeTurn.plan], ["close", "09", "r1"], "amend-todolist appends the new plan its close turn last");
    assert.deepEqual(closeTurn.inputs, ["01", "02", ...turns.map(t => t.key)]);
    assert.deepEqual(amend.supersedes, ["03", "08"]);
    assert.equal(plan.contingency_policy_ref, "cp1");
    assert.deepEqual(amend.replacements, turns.map(t => ({ key: t.key, amendment_item: t.amendment_item })));
    assert.deepEqual(turns.map(t => t.amendment_item), process.argv[1] === "split" ? ["1", "1", "2"] : ["1", "2"]);
    assert.deepEqual(turns.map(t => t.step), process.argv[1] === "split" ? [1, 1, 2] : [1, 2], "each replacement turn carries its item number as step");
    const variant = process.argv[1];
    const table = JSON.parse(fs.readFileSync("r1-task-sources.json"));
    const request = JSON.parse(fs.readFileSync("proposal.json"));
    assert.deepEqual(Object.keys(table), ["plan", "source", "items"]);
    assert.equal(table.plan, "r1");
    assert.deepEqual(table.source, { kind: "tail", file: require("node:path").resolve(request.source_file),
      heading_line: null, sha256: request.source_sha256 });
    const sourceRows = table.items;
    assert.deepEqual(sourceRows.map(row => row.text), ["write the generator 日本語",
      variant === "literal-escape" ? "make a fresh fixture; run local-review" + String.fromCharCode(92) + "n" : "make a fresh fixture"]);
    assert.deepEqual(sourceRows.map(row => row.turns), variant === "split" ? [["04", "06"], ["05"]] : [["04"], ["05"]]);
    const approved = ["human", "human-continue", "model-human-approval"].includes(variant);
    assert.equal(sourceRows[0].source, approved ? "user" : "model");
    assert.equal(sourceRows[1].source, "user");
    assert.deepEqual(sourceRows[1].evidence, approved ? { approvalRef: "da2" }
      : { plan: "r0", item: variant === "split-item" ? 2 : 3 });
  ' "$variant")
  expect_refused "$variant cannot be applied twice" "stale or duplicate amendment" amend-todolist --file index.md --input proposal.json "${EV[@]}"
  (cd "$tmp" && node -e 'require("node:fs").unlinkSync("r1-task-sources.json")')
done

for variant in interactive interactive-prior; do
  rm -f "$tmp/r1-task-sources.json"
  build amend-command "$variant"
  expect_ok "$variant writes audited replacement records" amend-todolist --file index.md --input proposal.json "${EV[@]}"
  expect_ok "$variant published ledger audits" audit --file index.md "${EV[@]}"
  (cd "$tmp" && node -e '
    const fs = require("node:fs"), assert = require("node:assert/strict");
    const variant = process.argv[1];
    const table = JSON.parse(fs.readFileSync("r1-task-sources.json", "utf8"));
    assert.deepEqual(table.items.map(row => [row.item, row.text, row.turns]),
      [[1, "write the generator 日本語", ["04"]], [2, "discuss the options", []], [3, "make a fresh fixture", ["05"]]]);
    assert.equal(table.items[1].mode, "discuss");
    assert.deepEqual([table.items[1].source, table.items[1].evidence],
      variant === "interactive-prior" ? ["user", { plan: "r0", item: 4 }] : ["model", { approvalRef: "da2" }]);
    assert.deepEqual([table.items[2].source, table.items[2].evidence], ["user", { plan: "r0", item: 3 }]);
    const published = fs.readFileSync("index.md", "utf8");
    const turns = published.split(/\r?\n/).filter(line => line.startsWith("{")).map(line => JSON.parse(line))
      .filter(record => record.record === "turn" && record.plan === "r1" && record.kind === "planned");
    assert.deepEqual(turns.map(turn => [turn.step, turn.amendment_item]), [[1, "1"], [3, "3"]]);
  ' "$variant")
  expect_refused "$variant cannot be applied twice" "stale or duplicate amendment" amend-todolist --file index.md --input proposal.json "${EV[@]}"
done

rm -f "$tmp/r1-task-sources.json"
build amend-command deadline-missing
expect_usage "an amendment request whose replacement turn lacks a deadline is a usage error" "replacement turn" amend-todolist --file index.md --input proposal.json "${EV[@]}"

rm -f "$tmp/r1-task-sources.json"
build amend-command model
expect_ok "an amendment publishes turns and a source table that audit together" amend-todolist --file index.md --input proposal.json "${EV[@]}"
(cd "$tmp" && node -e '
  const fs = require("node:fs");
  const table = JSON.parse(fs.readFileSync("r1-task-sources.json", "utf8"));
  const [first, second] = table.items.map(row => row.turns);
  table.items[0].turns = second;
  table.items[1].turns = first;
  fs.writeFileSync("r1-task-sources.json", JSON.stringify(table));
')
expect_violation "audit rejects an amended plan whose source table lists its turns under other items" "step 1 does not match r1-task-sources.json (items listing 04: 2)" audit --file index.md "${EV[@]}"
rm -f "$tmp/r1-task-sources.json"

while IFS='|' read -r variant reason; do
  rm -f "$tmp/r1-task-sources.json"
  build amend-command "$variant"
  expect_refused "$variant refuses without publication" "$reason" amend-todolist --file index.md --input proposal.json "${EV[@]}"
  (cd "$tmp" && cmp before.md index.md)
  if [[ $variant != publication-conflict && -e "$tmp/r1-task-sources.json" ]]; then
    printf 'FAIL %s: a refused amendment left a source table\n' "$variant" >&2
    exit 1
  fi
done <<'CASES'
missing-evidence|unique evidence
missing-item|omit a tail item
old-input|unavailable old work
changed-tail|changed since approval
wrong-parent|not the successful adjudication
wrong-boundary|not the last recorded attempt
unapproved|lacks the bound derived approval
original-approval|already approves plan r0
reused-approval|already approves plan r0
unbound-human-approval|lacks the bound derived approval
human-unbound|human approval naming this decision
human-continue-replace|replaces the raising turn
started-tail|started or unresolved attempt
turn-key-in-ledger|replacement turn key already in the ledger: 03
model-approved-items|explicitly approved items need the human approval of this tail
table-no-turns|previous source table lacks turns
table-no-source|previous source table lacks turns
turn-in-no-item|superseded turn 03 belongs to no item
turn-in-two-items|superseded turn 03 belongs to more than one item
publication-conflict|cannot publish plan
CASES

while IFS='|' read -r variant reason; do
  rm -f "$tmp/r1-task-sources.json"
  build amend-command "$variant"
  expect_usage "$variant is a usage error without publication" "$reason" amend-todolist --file index.md --input proposal.json "${EV[@]}"
  (cd "$tmp" && cmp before.md index.md)
  (cd "$tmp" && cmp before-sources.json r0-task-sources.json)
  if [[ -e "$tmp/r1-task-sources.json" ]]; then
    printf 'FAIL %s: a rejected request left a source table\n' "$variant" >&2
    exit 1
  fi
done <<'CASES'
request-missing|cannot read proposal.json
request-not-json|malformed JSON: proposal.json
request-not-object|the request is not a JSON object
old-remaining|remaining and items[].text are derived by the helper
old-item-text|remaining and items[].text are derived by the helper
extra-field|invalid request fields
bad-plan-key|invalid plan or amendment key
bad-disposition|invalid disposition
tail-path-type|invalid tail path
item-no-mode|invalid planned items
empty-turns|missing replacement turns
duplicate|duplicate or out-of-order
turn-inputs-type|replacement turn inputs must be an array
auto-mode|auto mode differs from its source item
approved-unknown-item|invalid explicitly approved items
tail-outside-run|tail source must be in the run directory
request-step|turns[].step is derived by the helper (the item number); remove it from the request
request-step-item|turns[].step is derived by the helper (the item number); remove it from the request
interactive-turn|item 2 is interactive and runs no turn
CASES

rm -f "$tmp/r1-task-sources.json"
build amend-command input-outside-run
expect_usage "a request outside the run directory is a usage error" "input must be in the run directory" amend-todolist --file index.md --input sub/proposal.json "${EV[@]}"
expect_usage "a ledger file other than the run index is a usage error" "expected the run's index.md" amend-todolist --file before.md --input proposal.json "${EV[@]}"
(cd "$tmp" && cmp before.md index.md)
if [[ -e "$tmp/r1-task-sources.json" ]]; then
  printf 'FAIL %s: a rejected request left a source table\n' input-outside-run >&2
  exit 1
fi

build "decision-amend-actual-shape"
expect_violation "string replacement and numeric item records are rejected" "FAILED 4 violation(s)" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-stands"
expect_ok "an amendment parented by a decision turn whose option stood validates" validate --file ledger.jsonl "${EV[@]}"
expect_ok "audit accepts an amendment parented by a decision turn whose option stood" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-rerun"
expect_ok "an amendment parented by a decision turn after a decision-rerun validates" validate --file ledger.jsonl "${EV[@]}"
expect_ok "audit accepts an amendment parented by a decision turn after a decision-rerun" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-parent-missing"
expect_violation "an amendment whose parent names no record is rejected" "parent unresolved: 02z" validate --file ledger.jsonl "${EV[@]}"

build "decision-amend-human-parent"
expect_ok "audit accepts an amendment parented by a human decision record under a bound user-plan approval" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-approval-replaced"
expect_violation "a tail plan approved by the replaced plan's own approval is rejected" "is also the approval of plan r0" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-approval-reused-bound"
expect_violation "a tail approval that another plan already uses is rejected even when its event_ref is bound" "is also the approval of plan r0" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-approval-no-sha"
expect_violation "a tail approval whose event_ref omits the source_sha256 is rejected" "does not name the amendment source_sha256" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-approval-no-parent"
expect_violation "a tail approval whose event_ref omits the parent key is rejected" "does not name the amendment parent" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-approval-other-root"
expect_violation "a derived tail approval not rooted at the replaced plan's approval is rejected" "decision-turn parent needs" audit --file ledger.jsonl "${EV[@]}"

build "decision-amend-human-derived"
expect_violation "a derived tail approval under a human decision parent is rejected" "human decision parent needs a user-plan approval" audit --file ledger.jsonl "${EV[@]}"

build "dispatch-model"
expect_violation "a Claude Code call model on a turn with no approved model is rejected" "dispatch model differs from the approved resolution (opus vs null)" dispatch-check --file ledger.jsonl --turn 03 --call cc.json --deadline 1800 "${EV[@]}"
expect_violation "a Claude Code call model off the approved resolution is rejected" "dispatch model differs from the approved resolution (opus vs sonnet)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"

build "dispatch-unavailable"
expect_violation "a Pi call on an unavailable native route is rejected" "launch blocked: native route native-subagent unavailable" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
expect_violation "a Claude Code call on an unavailable native route is rejected" "launch blocked: native route native-subagent unavailable" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
expect_violation "delegation on an unavailable native route is rejected" "delegation only on an available native route" audit --file ledger.jsonl "${EV[@]}"

build "dispatch-plan-native"
expect_violation "a Pi call on a turn planned for another native route name is rejected" "route differs from the approved dispatch_plan (native-subagent vs native)" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
expect_violation "a Claude Code call on a turn planned for another native route name is rejected" "route differs from the approved dispatch_plan (native-subagent vs native)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"

build "delegation-cli-route"
expect_violation "a delegation on the CLI route is rejected" "a v2 delegation goes only through a native route" audit --file ledger.jsonl "${EV[@]}"

build "policy-cli-route"
expect_violation "a current-vocabulary route-policy naming the CLI is rejected" "route-policy names a non-native route" audit --file ledger.jsonl "${EV[@]}"

build "route-state-unknown-word"
expect_violation "an unrecognized route-policy state is rejected" "route-policy state not recognized: maybe" audit --file ledger.jsonl "${EV[@]}"

build "legacy-ref-cli-route"
expect_violation "a CLI delegation pointing at an old permission record is rejected" "a v2 delegation goes only through a native route" audit --file ledger.jsonl "${EV[@]}"

build "shell-route"
expect_violation "a delegation on a shell route without cli in its name is rejected" "a v2 delegation goes only through a native route" audit --file ledger.jsonl "${EV[@]}"

build "plan-cli-route"
expect_violation "a CLI dispatch_plan is rejected at validate" "a v2 dispatch_plan goes only through a native route" validate --file ledger.jsonl "${EV[@]}"

build "policy-ref-env"
expect_violation "a policy_ref naming an env-model-setting record is rejected" "policy_ref must name a route-policy record" audit --file ledger.jsonl "${EV[@]}"

build "dispatch-no-route-policy"
expect_violation "a Pi call with no route-policy record for its route is rejected" "launch blocked: no available route-policy record for native-subagent" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
expect_violation "a Claude Code call with no route-policy record for its route is rejected" "launch blocked: no available route-policy record for native-subagent" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"

build "dispatch-newer-available"
expect_ok "dispatch passes when the latest route-policy record is available" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

build "recorded-native-allow"
expect_ok "a run recorded with route native and state allow is read" audit --file ledger.jsonl "${EV[@]}"
expect_ok "a run recorded with route native and state allow validates" validate --file ledger.jsonl "${EV[@]}"

build "legacy-run"
expect_ok "a run recorded with permission records and old route states is read" audit --file ledger.jsonl "${EV[@]}"
expect_ok "a recorded old-vocabulary run still validates" validate --file ledger.jsonl "${EV[@]}"
expect_ok "dispatch-check skips route-policy records in the old state vocabulary" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

build "dispatch-superseded"
with_calls expect_refused "dispatch-check refuses a superseded key" "is superseded by amend-1" 03 "${EV[@]}"

build deadlines ok
expect_ok "a ledger recording a deadline on every turn and delegation validates" validate --file ledger.jsonl "${EV[@]}"
expect_ok "a ledger recording a deadline on every turn and delegation audits" audit --file ledger.jsonl "${EV[@]}"
expect_ok "a Pi call whose timeout is the approved deadline passes dispatch-check" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
expect_ok "a Pi call passes when --deadline repeats its timeout" dispatch-check --file ledger.jsonl --turn 03 --call pi.json --deadline 1800 "${EV[@]}"
expect_violation "a Pi call is refused when --deadline is not its timeout" "--deadline (900) differs from the call's timeout (1800)" dispatch-check --file ledger.jsonl --turn 03 --call pi.json --deadline 900 "${EV[@]}"
expect_usage "--deadline must be a whole number of seconds" "--deadline must be a whole number" dispatch-check --file ledger.jsonl --turn 03 --call cc.json --deadline abc "${EV[@]}"
expect_violation "a re-run shorter than the previous attempt is refused at dispatch" "a re-run's deadline (1200) must equal the previous attempt's (1800)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1200 "${EV[@]}"
expect_ok "a re-run with the previous attempt's deadline passes dispatch-check" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
expect_violation "a re-run longer than the previous attempt is refused at dispatch" "a re-run's deadline (2400) must equal the previous attempt's (1800)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 2400 "${EV[@]}"

build deadlines fresh
expect_ok "a first Claude Code call carrying the approved deadline passes dispatch-check" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
expect_violation "a first Claude Code call without --deadline is refused" "a Claude Code call carries no deadline" dispatch-check --file ledger.jsonl --turn 02 --call cc.json "${EV[@]}"
expect_violation "a first Claude Code call with another deadline is refused" "the call's deadline (900) must equal the turn's approved deadline (1800)" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 900 "${EV[@]}"

build deadlines partial
expect_violation "a turn without a deadline is rejected" "missing key: deadline" validate --file ledger.jsonl "${EV[@]}"
expect_violation "dispatch-check names the turn that lacks a deadline" "turn 02 records no deadline" dispatch-check --file ledger.jsonl --turn 02 --call pi.json "${EV[@]}"

build deadlines partial-delegation
expect_violation "a delegation without a deadline is rejected" "missing key: deadline" validate --file ledger.jsonl "${EV[@]}"

build deadlines none
expect_violation "a ledger with no deadline anywhere is rejected" "missing key: deadline" validate --file ledger.jsonl "${EV[@]}"
expect_violation "dispatch-check refuses a turn of a ledger with no deadline" "turn 03 records no deadline" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

build deadlines differs
expect_violation "a first attempt whose delegation deadline differs from the approved one is rejected" "the first attempt's deadline (900) must equal the turn's approved deadline (1800)" validate --file ledger.jsonl "${EV[@]}"

build deadlines not-integer
expect_violation "a deadline written as text is rejected" "deadline must be a whole number of seconds from 1 to 2147483" validate --file ledger.jsonl "${EV[@]}"

build deadlines zero
expect_violation "a zero deadline is rejected" "deadline must be a whole number of seconds from 1 to 2147483" validate --file ledger.jsonl "${EV[@]}"

build deadlines plan-differs
expect_violation "a Pi call whose timeout differs from the turn's approved deadline is refused" "the call's deadline (1800) must equal the turn's approved deadline (900)" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

build deadlines rerun
expect_ok "a re-run that keeps the previous deadline audits" audit --file ledger.jsonl "${EV[@]}"
build deadlines rerun-longer
expect_violation "a re-run with a longer deadline is rejected by audit" "a re-run's deadline (2400) must equal the previous attempt's (1800)" audit --file ledger.jsonl "${EV[@]}"
build deadlines rerun-shorter
expect_violation "a re-run with a shorter deadline is rejected by audit" "a re-run's deadline (1200) must equal the previous attempt's (1800)" audit --file ledger.jsonl "${EV[@]}"

build deadlines rerun-gap
expect_lacks "a delegation without a deadline does not turn the next attempt into a first attempt" "missing key: deadline" "must equal the turn's approved deadline" validate --file ledger.jsonl "${EV[@]}"

build deadlines partial-delegation
expect_violation "dispatch-check refuses a re-run when the previous attempt's delegation records no deadline" "records no deadline to compare a re-run with" dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"


build "insertion-unapproved"
expect_violation "unapproved dynamic insertion is rejected" "dynamic insertion requires the plan's approved contingency policy" validate --file ledger.jsonl "${EV[@]}"

build "insertion-kind"
expect_violation "insertion kind outside the contingency policy is rejected" "insertion kind not allowed" validate --file ledger.jsonl "${EV[@]}"

build "derived-other-policy"
expect_violation "derived approval bound to another policy is rejected" "carries the covering derived approval" audit --file ledger.jsonl "${EV[@]}"

build "host-ref-ok"
expect_ok "a host reference that differs from the resolutions key passes audit" audit --file ledger.jsonl "${EV[@]}"
expect_ok "a host reference that differs from the resolutions key passes dispatch-check" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

for variant in runtime skill legacy; do
  build "fixed-thinking" "$variant"
  expect_ok "audit accepts fixed thinking ($variant) with a pinned ref" audit --file ledger.jsonl "${EV[@]}"
  expect_ok "dispatch accepts fixed thinking ($variant) with a pinned ref" dispatch-check --file ledger.jsonl --turn 01 --call pi.json "${EV[@]}"
done
build "fixed-thinking" legacy '"high"'
expect_ok "audit accepts a matching string thinking report in legacy v2" audit --file ledger.jsonl "${EV[@]}"
build "fixed-thinking" runtime null unstarted
expect_ok "audit does not treat an unstarted call without a thinking report as a contradiction" audit --file ledger.jsonl "${EV[@]}"
for report in '"low"' '{"state":"fixed","value":"low"}'; do
  build "fixed-thinking" runtime "$report"
  expect_violation "audit rejects an ok attempt with contradictory thinking ($report)" "reported thinking contradicts the approved fixed thinking" audit --file ledger.jsonl "${EV[@]}"
  build "fixed-thinking" runtime "$report" blocked
  expect_ok "audit accepts a correctly blocked thinking contradiction ($report)" audit --file ledger.jsonl "${EV[@]}"
done
build "fixed-thinking" runtime '"low"' retry
expect_violation "audit rejects a later attempt after a blocked thinking contradiction" "reported thinking contradiction: later attempt" audit --file ledger.jsonl "${EV[@]}"
build "fixed-thinking" runtime
expect_violation "dispatch refuses a model call for fixed runtime thinking" "call args must carry resolution_ref for fixed runtime thinking" dispatch-check --file ledger.jsonl --turn 01 --call cc.json --deadline 1800 "${EV[@]}"
build "fixed-thinking" plan-model
expect_violation "validation refuses a model plan for fixed runtime thinking" "dispatch_plan.args must carry resolution_ref for fixed runtime thinking" validate --file ledger.jsonl "${EV[@]}"
expect_violation "dispatch refuses a model plan for fixed runtime thinking" "dispatch_plan.args must carry resolution_ref for fixed runtime thinking" dispatch-check --file ledger.jsonl --turn 01 --call pi.json "${EV[@]}"
build "fixed-thinking" actual-model
expect_violation "audit refuses an actual model argument for fixed runtime thinking" "actual_selection_args must carry resolution_ref for fixed runtime thinking" audit --file ledger.jsonl "${EV[@]}"
while IFS='|' read -r variant reason; do
  build "fixed-thinking" "$variant"
  expect_violation "validation refuses fixed thinking with $variant" "$reason" validate --file ledger.jsonl "${EV[@]}"
done <<'CASES'
bad-source|selection.thinking.source not in
empty-request|selection.thinking.request must be nonempty wording
bad-level|selection.thinking.value not in
CASES

build "host-ref-other"
expect_violation "an actual reference other than the planned one is rejected" "actual resolution_ref must equal the planned one" audit --file ledger.jsonl "${EV[@]}"
expect_violation "a Pi call reference other than the planned one is rejected" "dispatch resolution_ref differs from the planned one" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

build "host-ref-unplanned"
expect_ok "a reference is not compared when the plan carried none: audit" audit --file ledger.jsonl "${EV[@]}"
expect_ok "a reference is not compared when the plan carried none: dispatch-check" dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"

build "insertion-no-delegation"
expect_ok "an insertion that was never launched needs no derived approval" validate --file ledger.jsonl "${EV[@]}"

build "insertion-delegation"
expect_violation "insertion delegation without the covering approval is rejected" "carries the covering derived approval" audit --file ledger.jsonl "${EV[@]}"

build "derived-cycle"
expect_violation "cyclic derived approval chain is rejected" "derived approval chain is cyclic" validate --file ledger.jsonl "${EV[@]}"

build "md-v1-index"
expect_refused "v1 contract inside an .md index is refused" "not a mo-delegation-v2 ledger" validate --file index.md "${EV[@]}"

build "role-absent"
expect_ok "a turn without role validates" validate --file ledger.jsonl "${EV[@]}"

build "md-v2-index"
expect_ok "v2 ledger inside an .md index validates" validate --file index.md "${EV[@]}"

build step-sources match
expect_ok "audit accepts integer steps that name the source item of each planned turn" audit --file ledger.jsonl "${EV[@]}"
with_calls expect_out "dispatch-check accepts a turn whose step matches its source table and amendment item" "dispatch-check turn=04" 04 "${EV[@]}"

build step-sources other-item
expect_violation "audit rejects a step that names another item" "line 20 (turn 05): step 1 does not match r1-task-sources.json (items listing 05: 2)" audit --file ledger.jsonl "${EV[@]}"
expect_ok "validate does not read the source tables" validate --file ledger.jsonl "${EV[@]}"

build step-sources no-item
expect_violation "audit rejects a planned turn that no item lists" "step 2 does not match r1-task-sources.json (items listing 05: none)" audit --file ledger.jsonl "${EV[@]}"

build step-sources two-items
expect_violation "audit rejects a planned turn listed under two items" "step 1 does not match r0-task-sources.json (items listing 01: 1, 3)" audit --file ledger.jsonl "${EV[@]}"
with_calls expect_violation "dispatch-check rejects a planned turn whose step differs from its source table" "(turn 01): step 1 does not match r0-task-sources.json (items listing 01: 1, 3)" 01 "${EV[@]}"
with_calls expect_out "dispatch-check of another turn ignores a planned turn's source table mismatch" "dispatch-check turn=02" 02 "${EV[@]}"

build step-sources beside-ledger
expect_violation "audit reads the source table beside the ledger file" "step 1 does not match r1-task-sources.json (items listing 04: 2)" audit --file beside/ledger.jsonl "${EV[@]}"

while IFS='|' read -r variant what; do
  build step-sources "$variant"
  expect_ok "audit skips the step check for $what" audit --file ledger.jsonl "${EV[@]}"
done <<'CASES'
no-table|a plan without a source table
not-json|a source table that is not JSON
table-dir|a source table that cannot be read
table-array|a source table that is not an object
items-object|a source table whose items are not an array
item-null|a source table with an item that is not an object
turns-missing|a source table with an item without a turns array
string-steps|planned turns whose steps are text
dynamic-steps|inserted turns with integer steps
CASES

while IFS='|' read -r scenario variant turn what; do
  build "$scenario" "$variant"
  expect_out "dispatch-check skips the step checks for $what" "dispatch-check turn=$turn" dispatch-check --file ledger.jsonl --turn "$turn" --call cc.json --deadline 1800 "${EV[@]}"
done <<'CASES'
step-sources|no-table|04|a plan without a source table
step-sources|not-json|04|a source table that is not JSON
step-sources|table-dir|04|a source table that cannot be read
step-sources|string-steps|04|a planned turn whose step is text
step-agree|all-text|02b|a dynamic turn whose step is text
step-agree|dyn-origin-text|02b|an origin turn whose step is text
CASES

build step-agree match
expect_ok "audit accepts dynamic and replacement steps that agree with their origin turns and amendment items" audit --file ledger.jsonl "${EV[@]}"
with_calls expect_out "dispatch-check accepts a dynamic turn whose step equals its origin turn's" "dispatch-check turn=02b" 02b "${EV[@]}"

build step-agree dyn-02a
expect_violation "audit rejects a decision-turn whose step differs from its origin turn" "(turn 02a): step 3 does not match origin turn 02 (step 2)" audit --file ledger.jsonl "${EV[@]}"
expect_ok "validate does not compare a dynamic turn's step with its origin" validate --file ledger.jsonl "${EV[@]}"
expect_ok "dispatch-check of another turn ignores a dynamic turn's step mismatch" dispatch-check --file ledger.jsonl --turn 05 --call pi.json "${EV[@]}"

build step-agree dyn-key-number
expect_violation "audit reports a dynamic turn whose key is not text through the key shape check" "turn key shape: 7" audit --file ledger.jsonl "${EV[@]}"

build step-agree dyn-02b
expect_violation "audit rejects a decision-rerun whose step differs from its origin turn" "(turn 02b): step 5 does not match origin turn 02 (step 2)" audit --file ledger.jsonl "${EV[@]}"
with_calls expect_violation "dispatch-check rejects a decision-rerun whose step differs from its origin turn" "(turn 02b): step 5 does not match origin turn 02 (step 2)" 02b "${EV[@]}"

for kind in recovery-debug recovery-reexecute decision-turn decision-rerun; do
  build step-agree dyn-extra-match "$kind"
  expect_ok "audit accepts an inserted $kind turn whose step equals its origin's" audit --file ledger.jsonl "${EV[@]}"
  build step-agree dyn-extra-mismatch "$kind"
  expect_violation "audit rejects an inserted $kind turn whose step differs from its origin's" "(turn 05a): step 4 does not match origin turn 05 (step 2)" audit --file ledger.jsonl "${EV[@]}"
done

build step-agree dyn-origin-superseded
expect_violation "audit compares an inserted turn with an origin that its amendment superseded" "(turn 03a): step 4 does not match origin turn 03 (step 3)" audit --file ledger.jsonl "${EV[@]}"
build step-agree dyn-origin-superseded-match
expect_ok "audit accepts an inserted turn whose step equals that of a superseded origin" audit --file ledger.jsonl "${EV[@]}"

build rebind-steps match
expect_ok "audit accepts a rebound chain whose steps equal the origin turn's" audit --file ledger.jsonl "${EV[@]}"
build rebind-steps mismatch
expect_violation "audit compares a rebound turn of the later plan with its origin turn of the earlier plan" "(turn 04b): step 5 does not match origin turn 04 (step 4)" audit --file ledger.jsonl "${EV[@]}"

while IFS='|' read -r variant what; do
  build step-agree "$variant"
  expect_ok "audit skips the dynamic step comparison for $what" audit --file ledger.jsonl "${EV[@]}"
done <<'CASES'
dyn-text|a dynamic turn whose step is text
dyn-origin-text|an origin turn whose step is text
all-text|turns whose steps are all text
dyn-origin-missing|a dynamic turn whose origin turn is not in the ledger
planned-suffix|a planned turn with a suffixed key
CASES

build step-agree repl-step
expect_violation "audit rejects a replacement turn whose step differs from its amendment_item" "(turn 04): step 2 does not match amendment_item \"1\"" audit --file ledger.jsonl "${EV[@]}"
expect_ok "validate does not compare a replacement turn's step with its amendment_item" validate --file ledger.jsonl "${EV[@]}"
expect_ok "dispatch-check of another turn ignores a replacement turn's step mismatch" dispatch-check --file ledger.jsonl --turn 05 --call pi.json "${EV[@]}"
with_calls expect_violation "dispatch-check rejects a replacement turn whose step differs from its amendment_item" "(turn 04): step 2 does not match amendment_item \"1\"" 04 "${EV[@]}"

build step-agree repl-item
expect_violation "audit rejects a replacement turn whose amendment_item differs from its step" "(turn 04): step 1 does not match amendment_item \"2\"" audit --file ledger.jsonl "${EV[@]}"
expect_ok "validate does not compare a replacement turn's amendment_item with its step" validate --file ledger.jsonl "${EV[@]}"
expect_violation "dispatch-check rejects a replacement turn whose amendment_item differs from its step" "(turn 04): step 1 does not match amendment_item \"2\"" dispatch-check --file ledger.jsonl --turn 04 --call cc.json --deadline 1800 "${EV[@]}"

for cause in model-resolution policy user-revision; do
  build step-agree repl-cause "$cause"
  expect_ok "audit skips the amendment_item comparison for a $cause amendment" audit --file ledger.jsonl "${EV[@]}"
done

while IFS='|' read -r variant what; do
  build step-agree "$variant"
  expect_ok "audit skips the amendment_item comparison for $what" audit --file ledger.jsonl "${EV[@]}"
done <<'CASES'
repl-text|replacement turns whose steps are text
repl-rebind|a replacement turn that rebinds a superseded turn
CASES

build step-agree repl-no-amendment
expect_lacks "audit reports a missing amendment through the reference check only" "amendment_ref unresolved: amend-9" "does not match amendment_item" audit --file ledger.jsonl "${EV[@]}"

for variant in step item; do
  rm -f "$tmp/r1-task-sources.json"
  build amend-command model
  expect_ok "an amendment publishes replacement turns before their $variant is retyped" amend-todolist --file index.md --input proposal.json "${EV[@]}"
  build break-index "$variant"
  if [[ $variant == step ]]; then
    expect_violation "audit rejects a published replacement turn whose step was retyped" "(turn 04): step 2 does not match amendment_item \"1\"" audit --file index.md "${EV[@]}"
  else
    expect_violation "audit rejects a published replacement turn whose amendment_item was retyped" "(turn 04): step 1 does not match amendment_item \"2\"" audit --file index.md "${EV[@]}"
  fi
done
rm -f "$tmp/r1-task-sources.json"

clean_remaining() {
  rm -f "$tmp"/*-remaining.md "$tmp"/*-task-sources.json
}

clean_remaining
build remaining-steps main
expect_ok "the remaining-steps fixture ledger audits" audit --file index.md "${EV[@]}"
expect_out "remaining-steps writes the unexecuted items" "03a-remaining.md items=3" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp expected.md 03a-remaining.md)
(cd "$tmp" && node -e 'require("node:fs").utimesSync("03a-remaining.md", 1e9, 1e9)')
expect_out "remaining-steps accepts an identical re-run without writing" "03a-remaining.md items=3" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp expected.md 03a-remaining.md)
(cd "$tmp" && node -e 'require("node:assert/strict").equal(require("node:fs").statSync("03a-remaining.md").mtimeMs, 1e12, "an identical re-run leaves the file unwritten")')
expect_out "remaining-steps writes the file for a key the ledger already holds" "02a-remaining.md items=3" remaining-steps --file index.md --key 02a
(cd "$tmp" && cmp expected.md 02a-remaining.md)
for key in 02 03A 03a1 a; do
  expect_usage "remaining-steps rejects the key $key" "invalid decision turn key: $key" remaining-steps --file index.md --key "$key"
done
expect_usage "remaining-steps needs a key" "--key is required" remaining-steps --file index.md
(cd "$tmp" && printf 'another list\n' > 02a-remaining.md && cp 02a-remaining.md 02a-other.md)
expect_refused "remaining-steps refuses an existing file with other content" "02a-remaining.md already exists" remaining-steps --file index.md --key 02a
(cd "$tmp" && cmp 02a-other.md 02a-remaining.md)
(cd "$tmp" && mkdir 04a-remaining.md)
expect_refused "remaining-steps refuses a directory at its path" "04a-remaining.md already exists" remaining-steps --file index.md --key 04a
if [[ ! -d "$tmp/04a-remaining.md" ]]; then
  printf 'FAIL %s: a refused remaining-steps replaced the directory at its path\n' directory >&2
  exit 1
fi
rm -rf "$tmp/04a-remaining.md"
(cd "$tmp" && cp 03a-remaining.md 03a-before.md)
build remaining-steps done-files
expect_refused "remaining-steps refuses a re-run after the run state changed" "03a-remaining.md already exists" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp 03a-before.md 03a-remaining.md)

clean_remaining
build remaining-steps steered
expect_ok "the steered remaining-steps fixture ledger audits" audit --file index.md "${EV[@]}"
expect_out "remaining-steps keeps a reported ok that was read as needs-human among the unexecuted items" "03a-remaining.md items=3" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp expected.md 03a-remaining.md)
if grep -q "06-execute.md" "$tmp/03a-remaining.md"; then
  printf 'FAIL %s: a turn read as needs-human is listed as already done\n' steered >&2
  exit 1
fi

clean_remaining
build remaining-steps done-files
expect_out "remaining-steps names every done deliverable of a partly done item" "03a-remaining.md items=2" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp expected.md 03a-remaining.md)

clean_remaining
build remaining-steps interactive
expect_out "remaining-steps lists an interactive item without turns as unexecuted beside a done item" "03a-remaining.md items=2" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp expected.md 03a-remaining.md)

clean_remaining
build remaining-steps only-interactive
expect_out "remaining-steps lists a table of interactive items only" "03a-remaining.md items=2" remaining-steps --file index.md --key 03a
(cd "$tmp" && cmp expected.md 03a-remaining.md)

while IFS='|' read -r variant reason; do
  clean_remaining
  build remaining-steps "$variant"
  expect_refused "remaining-steps refuses $variant" "$reason" remaining-steps --file index.md --key 03a
  if [[ -e "$tmp/03a-remaining.md" ]]; then
    printf 'FAIL %s: a refused remaining-steps wrote its file\n' "$variant" >&2
    exit 1
  fi
done <<'CASES'
no-table|r0-task-sources.json is missing
broken-table|cannot read r0-task-sources.json
foreign-table|does not name plan r0
no-turns|lacks turns
unknown-turn|not a planned turn of plan r0
stale-table|does not name plan r1
all-done|no remaining step
CASES

for variant in default pj split agents agents-model agents-model-level agents-not-found agents-cannot-write agents-tools-empty agents-tools-unknown agents-default-record agents-last-wins cc-default cc-default-delegates cc-named-delegates thinking crlf next-steps next-steps-prior ignored ignored-other-file steps steps-one steps-delivered steps-carried contingency; do
  build plan-table "$variant"
  expect_table "plan-table draws the $variant plan before any approval record exists" plan-table --file index.md
  expect_table "plan-table draws the $variant plan again with the same bytes" plan-table --file index.md
done

build plan-table default
(cd "$tmp" && node "$script" plan-table --file index.md > /dev/null && sed 's/| none (default) | 1 |/| none (default) | 9 |/' expected.md > altered.md)
if cmp -s "$tmp/r0-table.md" "$tmp/altered.md" || ! cmp -s "$tmp/r0-table.md" "$tmp/expected.md"; then
  printf 'FAIL control: the table comparison did not tell a changed cell from the drawn table\n' >&2
  exit 1
fi
pass=$((pass + 1))

for variant in default agents agents-model-level agents-tools-unknown agents-default-record agents-last-wins cc-default; do
  build plan-table "$variant"
  expect_table "plan-table --auto draws the $variant plan and stops nothing" plan-table --file index.md --auto
done
build plan-table agents-model
expect_auto_stop "plan-table --auto stops on a declared model the turn did not resolve, and not on an effort-bound one" "WARNING turn 02 resolved sonnet, not among the declared opus" 1 plan-table --file index.md --auto
build plan-table agents-not-found
expect_auto_stop "plan-table --auto stops on a not-found agent" "turn 02 Agent: reviewer (runtime) [user] — not found" 1 plan-table --file index.md --auto
build plan-table agents-cannot-write
expect_auto_stop "plan-table --auto stops on an agent without a write tool" "turn 02 Agent: reviewer (runtime) [user] — cannot write deliverable" 1 plan-table --file index.md --auto
build plan-table agents-tools-empty
expect_auto_stop "plan-table --auto stops on an agent with no tools" "turn 02 Agent: reviewer (runtime) [user] — cannot write deliverable" 1 plan-table --file index.md --auto
build plan-table cc-default-delegates
expect_auto_stop "plan-table --auto stops on a Claude Code default agent that can start a subagent" "turn 01 Agent: orchestrator-turn (skill) — can delegate" 4 plan-table --file index.md --auto
build plan-table cc-named-delegates
expect_auto_stop "plan-table --auto stops on a named agent that can start a subagent on Claude Code" "turn 02 Agent: reviewer (runtime) [user] — can delegate" 1 plan-table --file index.md --auto
build plan-table cc-default-no-record
expect_refused "plan-table refuses a recorded default agent that has no agent record" "turn 01 names agent orchestrator-turn (scope omitted) but policy.jsonl has no agent record for it" plan-table --file index.md
build plan-table agents-not-found
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
(cd "$tmp" && node -e '
  const fs = require("fs");
  const file = process.argv[1];
  const source = fs.readFileSync(file, "utf8");
  const original = "if (auto && autoStops.length > 0) {";
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, "if (false && autoStops.length > 0) {"));
' "$mutant_dir/delegation_plan.js")
script="$mutant_dir/delegation_plan.js"
expect_table "control: a plan-table without the auto-stop passes a plan naming a not-found agent under --auto" plan-table --file index.md --auto
script=$real_script

while IFS='|' read -r variant reason; do
  build plan-table "$variant"
  expect_refused "plan-table refuses $variant" "$reason" plan-table --file index.md
  if [[ $variant != table-exists && -e "$tmp/r0-table.md" ]]; then
    printf 'FAIL %s: a refused plan-table wrote its file\n' "$variant" >&2
    exit 1
  fi
done <<'CASES'
missing-deadline|turn 02 misses deadline
missing-effort-source|turn 02 misses effort_source
missing-selection|turn 02 selection misses scope_ref
missing-thinking-state|turn 02 selection.thinking has no state
no-route|turn 02 dispatch_plan has no route
bad-deadline|turn 02 deadline is not a number of seconds
item-without-turn|item 3 is neither an interactive item nor listed by any turn
interactive-with-turn|item 2 is the interactive mode discuss but lists turns
turn-without-item|planned turn 03 belongs to no item
unknown-turn|lists turn 09, which is not a planned turn of plan r0
turn-twice|turn 01 appears under items 1 and 4
pj-missing|taskflow-pj lines name turn 03 0 times
pj-twice|taskflow-pj lines name turn 03 2 times
pj-unknown|taskflow-pj lines name 09, which is not a planned turn
pj-malformed|malformed taskflow-pj line
groups-missing|groups lines name turn 03 0 times
groups-twice|groups lines name turn 02 2 times
groups-two-lines|more than one groups line for plan r0
groups-malformed|malformed groups line
groups-unknown|groups lines name 09, which is not a planned turn
no-table|r0-task-sources.json is missing or unreadable
foreign-table|r0-task-sources.json does not name plan r0
table-no-items|r0-task-sources.json lacks items
two-plans|the ledger must hold the initial plan alone
agent-no-policy|turn 02 names agent reviewer (scope user) but policy.jsonl has no agent record for it
agent-no-record|turn 02 names agent reviewer (scope user) but policy.jsonl has no agent record for it
agent-bad-record|state not in found|not-found|tools-unknown
agent-incomplete-record|agent misses grounds
contingency-missing|contingency policy cp9 is not a contingency record
contingency-no-file|cannot read approvals.jsonl
next-steps-missing|next-steps.json is missing or unreadable
next-steps-other-sha|next-steps.json does not describe
steps-malformed|has a source.from that lacks file, heading_line, sha256, items and marks
steps-malformed-mark|has a source.from that lacks file, heading_line, sha256, items and marks
table-exists|r0-table.md already exists with other content
CASES
if ! grep -q "other content" "$tmp/r0-table.md"; then
  printf 'FAIL table-exists: a refused plan-table replaced the existing table\n' >&2
  exit 1
fi
build plan-table agent-no-record
expect_refused "plan-table --auto refuses what plan-table refuses" "turn 02 names agent reviewer (scope user) but policy.jsonl has no agent record for it" plan-table --file index.md --auto
expect_usage "plan-table --auto still needs --file" "--file is required" plan-table --auto
expect_usage "plan-table needs --file" "--file is required" plan-table
expect_usage "plan-table needs the run's index.md" "--file must be the run's index.md" plan-table --file ledger.jsonl

expect_not_table() {
  local label=$1; shift
  (cd "$tmp" && node "$script" "$@" > out.txt 2> err.txt) || true
  if cmp -s "$tmp/out.txt" "$tmp/expected.md"; then
    printf 'FAIL %s: the mutated helper still drew the expected table\n' "$label" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_same_todolist() {
  local label=$1 count=$2 name=$3; shift 3
  local status found
  set +e
    (cd "$tmp" && node "$script" "$@" > out.txt 2> err.txt)
    status=$?
  set -e
  found=$(grep -c '^VIOLATION same-todolist: ' "$tmp/out.txt" || true)
  if [[ $count -eq 0 ]]; then
    if [[ $status -ne 0 || $found -ne 0 || "$(head -c 2 "$tmp/out.txt")" != OK ]]; then
      printf 'FAIL %s: expected OK without a same-todolist line (exit %s): %s\n' "$label" "$status" "$(cat "$tmp/out.txt" "$tmp/err.txt")" >&2
      exit 1
    fi
  elif [[ $status -ne 1 || $found -ne $count ]] || ! grep -q "^VIOLATION same-todolist: .*/ws/$runs_rel/$name\$" "$tmp/out.txt"; then
    printf 'FAIL %s: expected exit 1 with %s same-todolist line(s) ending in %s (exit %s, %s found): %s\n' "$label" "$count" "$name" "$status" "$found" "$(cat "$tmp/out.txt" "$tmp/err.txt")" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

mutate() {
  cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
  (cd "$tmp" && node -e '
    const fs = require("fs");
    const [file, original, replacement] = process.argv.slice(1);
    const source = fs.readFileSync(file, "utf8");
    if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
    fs.writeFileSync(file, source.replace(original, () => replacement));
  ' "$mutant_dir/delegation_plan.js" "$1" "$2")
}

for variant in one sorted amended excluded self taskflow from-document from-own-sha plain-vs-from; do
  build same-todolist "$variant"
  expect_table "plan-table lists the approved runs of the same todolist: $variant" plan-table --file index.md
  expect_table "plan-table lists them again with the same bytes: $variant" plan-table --file index.md
done
build same-todolist one
if grep -q 'Same todolist: none' "$tmp/expected.md"; then
  printf 'FAIL control: the one-run fixture expects no listed run\n' >&2
  exit 1
fi
build plan-table default
expect_table "plan-table shows none when no run of the same todolist exists" plan-table --file index.md

for variant in steps steps-delivered steps-carried; do
  build plan-table "$variant"
  expect_table "plan-table --auto draws the $variant plan and stops nothing" plan-table --file index.md --auto
done
build plan-table steps
mutate 'for (const item of table.items) lines.push(`${item.item}. ${item.text}`);' ''
script=$mutant_dir/delegation_plan.js
expect_not_table "control: without the step texts the Steps block does not show the steps" plan-table --file index.md
script=$real_script
build plan-table steps
mutate 'const shown = from.marks.filter(({ mark }) => delivered || !carried.has(mark));' 'const shown = from.marks;'
script=$mutant_dir/delegation_plan.js
expect_not_table "control: without the carried filter a mark the steps kept is shown as ignored" plan-table --file index.md
script=$real_script
build same-todolist from-document
mutate 'return isObject(source.from) && isText(source.from.sha256) ? source.from.sha256 : source.sha256;' 'return source.sha256;'
script=$mutant_dir/delegation_plan.js
expect_not_table "control: keyed on the steps.md hash a steps run does not list the runs of its document" plan-table --file index.md
script=$real_script
build same-todolist plain-vs-from
mutate 'return isObject(source.from) && isText(source.from.sha256) ? source.from.sha256 : source.sha256;' 'return source.sha256;'
script=$mutant_dir/delegation_plan.js
expect_not_table "control: keyed on the own hash a document run does not list a steps run from the same document" plan-table --file index.md
script=$real_script

build same-todolist excluded
mutate 'if (table === null || table.plan !== plan.id || !isObject(table.source) || todolistKey(table.source) !== sha256) return false;' 'if (table === null || table.plan !== plan.id || !isObject(table.source)) return false;'
script=$mutant_dir/delegation_plan.js
expect_not_table "control: without the sha256 match a run of another todolist is listed" plan-table --file index.md
script=$real_script
mutate 'entry.record === "approval" && entry.key === approvalRef' 'true'
script=$mutant_dir/delegation_plan.js
expect_not_table "control: without the approval key match a run approved under another key is listed" plan-table --file index.md
script=$real_script
build same-todolist self
mutate 'if (util.samePath(other, run)) continue;' ''
script=$mutant_dir/delegation_plan.js
expect_not_table "control: without the self exclusion the run lists itself" plan-table --file index.md
script=$real_script

build same-todolist-dispatch unshown
expect_same_todolist "dispatch-check stops at a run of the same todolist the table did not show: Pi call" 1 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
expect_same_todolist "dispatch-check stops at a run of the same todolist the table did not show: Claude Code call" 1 sib dispatch-check --file ledger.jsonl --turn 02 --call cc.json --deadline 1800 "${EV[@]}"
for variant in shown shown-among no-sibling no-source-table with-delegation; do
  build same-todolist-dispatch "$variant"
  expect_same_todolist "dispatch-check passes: $variant" 0 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
done
for variant in shown-other prefix no-table auto; do
  build same-todolist-dispatch "$variant"
  expect_same_todolist "dispatch-check stops: $variant" 1 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
done
build same-todolist-dispatch shown
expect_same_todolist "dispatch-check does not count the table when the approval kind cannot be read" 1 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json

build same-todolist-dispatch from
expect_same_todolist "dispatch-check keys the stop on the document of a steps.md run: a run of that document the table did not show" 1 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
build same-todolist-dispatch from-shown
expect_same_todolist "dispatch-check passes a steps.md run whose table shows the run of its document" 0 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
build same-todolist-dispatch from
mutate 'return isObject(source.from) && isText(source.from.sha256) ? source.from.sha256 : source.sha256;' 'return source.sha256;'
script=$mutant_dir/delegation_plan.js
expect_same_todolist "control: keyed on the steps.md hash the dispatch passes with the run of its document unshown" 0 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
script=$real_script

build same-todolist-dispatch unshown
mutate 'if (ledger.delegations.length === 0) sameTodolistCheck(' 'if (false) sameTodolistCheck('
script=$mutant_dir/delegation_plan.js
expect_same_todolist "control: without the check an unshown run of the same todolist lets the dispatch pass" 0 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
script=$real_script
build same-todolist-dispatch auto
mutate 'approval !== undefined && approval.kind !== "auto-invocation" ?' 'approval !== undefined ?'
script=$mutant_dir/delegation_plan.js
expect_same_todolist "control: without the auto-invocation rule a shown run passes under --auto" 0 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
script=$real_script
build same-todolist-dispatch with-delegation
mutate 'if (ledger.delegations.length === 0) sameTodolistCheck(' 'sameTodolistCheck('
script=$mutant_dir/delegation_plan.js
expect_same_todolist "control: a check that ignores the first-delegation condition stops a later dispatch" 1 sib dispatch-check --file ledger.jsonl --turn 03 --call pi.json "${EV[@]}"
script=$real_script
build plan-table default

build close-parent fresh
expect_violation "validate rejects a plan without its close turn" "plan r0 has 0 close turns; it ends with exactly one" validate --file index.md "${EV[@]}"
expect_refused "plan-table refuses a plan without its close turn" "plan r0 has no close turn: run append-close before plan-table" plan-table --file index.md
expect_out "append-close appends the close after the planned turns, the route-parent step included" "append-close plan=r0 turn=04" append-close --file index.md --input close-request.json
expect_ok "the appended ledger validates, route-parent step and close included" validate --file index.md "${EV[@]}"
expect_out "append-close run again with the same state changes nothing" "append-close plan=r0 turn=04 unchanged" append-close --file index.md --input close-request.json
(cd "$tmp" && node -e '
  const fs = require("node:fs"), assert = require("node:assert/strict");
  const turns = fs.readFileSync("index.md", "utf8").split("\n").filter((l) => l.startsWith("{")).map(JSON.parse).filter((r) => r.record === "turn");
  const close = turns[turns.length - 1];
  assert.deepEqual([close.key, close.kind, close.step, close.mode, close.effort, close.effort_source, close.inputs],
    ["04", "close", null, "review-process", "pro", "policy-effort", ["01", "02", "03"]]);
  assert.equal(turns.filter((t) => t.kind === "close").length, 1);
')
pass=$((pass + 1))
(cd "$tmp" && node "$script" plan-table --file index.md > out.txt 2> err.txt) || { printf 'FAIL plan-table after append-close: %s\n' "$(cat "$tmp/err.txt")" >&2; exit 1; }
for row in '| 03 | 3: commit the change | — / — | — | — | — | — | parent / — | none (default) | 3 |' \
  '| 04 | close: final report, each item done or open | review-process / — | general-purpose (skill) | pro (policy-effort) |'; do
  if ! grep -qF -- "$row" "$tmp/out.txt"; then printf 'FAIL plan-table row missing: %s\n%s\n' "$row" "$(cat "$tmp/out.txt")" >&2; exit 1; fi
  pass=$((pass + 1))
done
if [[ "$(grep -c '^| ' "$tmp/out.txt")" != 6 ]] || ! tail -n +3 "$tmp/out.txt" | grep '^| ' | tail -1 | grep -q '^| 04 | close:'; then
  printf 'FAIL plan-table draws the close as the last row\n' >&2; exit 1
fi
pass=$((pass + 1))
(cd "$tmp" && node -e 'const fs=require("node:fs"); const r=JSON.parse(fs.readFileSync("close-request.json","utf8")); r.deadline=2400; fs.writeFileSync("close-request.json", JSON.stringify(r));')
expect_refused "append-close refuses a second, different close" "plan r0 holds a close turn already" append-close --file index.md --input close-request.json
build close-parent fresh
(cd "$tmp" && node -e 'const fs=require("node:fs"); const r=JSON.parse(fs.readFileSync("close-request.json","utf8")); r.dispatch_plan.agent="reviewer"; fs.writeFileSync("close-request.json", JSON.stringify(r));')
expect_usage "append-close refuses a close request that names an agent" "a close names no agent and no agent scope" append-close --file index.md --input close-request.json
build close-parent fresh-null-mode-native
expect_out "append-close appends the close whatever the item modes" "append-close plan=r0 turn=04" append-close --file index.md --input close-request.json
expect_refused "plan-table refuses an item carried by route-parent steps alone that names a mode" "item 3 is carried by route-parent steps alone, so its mode is null (got execute)" plan-table --file index.md

build close-parent fresh
mutate 'const candidate = text.slice(0, fence) + JSON.stringify(record) + eol + text.slice(fence);' 'const candidate = text;'
script=$mutant_dir/delegation_plan.js
expect_out "control: a helper without the close append still reports OK" "append-close plan=r0 turn=04" append-close --file index.md --input close-request.json
script=$real_script
expect_violation "control: without the append the ledger fails validate" "plan r0 has 0 close turns" validate --file index.md "${EV[@]}"

build close-parent ok
expect_ok "a route-parent step with null mode, its parent attempt and the close pass audit" audit --file ledger.jsonl "${EV[@]}"
while IFS='|' read -r variant reason; do
  build close-parent "$variant"
  expect_violation "close-parent $variant is rejected" "$reason" audit --file ledger.jsonl "${EV[@]}"
done <<'CASES'
parent-mode|a route-parent turn has null mode (got "execute")
shell|a v2 dispatch_plan goes only through a native route (got shell)
native-null-mode|a turn on a native route has a mode
parent-delegated|turn 03 is a route-parent step: the parent does it itself and never delegates it
parent-reported|a route-parent attempt has no child report
no-close|plan r0 has 0 close turns
close-middle|the close turn of plan r0 is not its last turn
close-mode|a close turn has mode "review-process" (got "execute")
close-inputs|a close turn's inputs are the planned turns before it that no amendment superseded
CASES

build close-parent ok
with_calls expect_out "dispatch-check passes the close once every planned turn has run" "dispatch-check turn=04" 04 "${EV[@]}"
with_calls expect_refused "dispatch-check never dispatches a route-parent step" "03 is a route-parent step: the parent does it itself and it is never dispatched" 03 "${EV[@]}"
build close-parent dispatch-early
with_calls expect_violation "dispatch-check holds the close while a planned turn has not run" "close 04 cannot run yet: turn 02 of plan r0 has not run" 04 "${EV[@]}"
build close-parent dispatch-stopped
with_calls expect_violation "dispatch-check does not run the close of a stopped run" "close 04 cannot run yet: the run stopped at turn 02 (blocked)" 04 "${EV[@]}"
build close-parent dispatch-parent-failed
with_calls expect_violation "dispatch-check does not run the close after a route-parent step that did not end ok" "close 04 cannot run yet: the run stopped at turn 03 (failed)" 04 "${EV[@]}"
mutate '|| (isParentTurn(turn) && entry.effective_status !== "ok");' '|| false;'
script=$mutant_dir/delegation_plan.js
with_calls expect_out "control: without the route-parent clause the close of that run is dispatched" "dispatch-check turn=04" 04 "${EV[@]}"
script=$real_script

rm -f "$tmp/r1-task-sources.json"
build amend-command model
cp "$root/scripts/amend_todolist.js" "$mutant_dir/amend_todolist.js"
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
(cd "$tmp" && node -e '
  const fs = require("fs"), file = process.argv[1], original = "  appended.push(closeTurn);";
  const source = fs.readFileSync(file, "utf8");
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, ""));
' "$mutant_dir/amend_todolist.js")
script=$mutant_dir/delegation_plan.js
expect_lacks "control: amend-todolist without the close re-append fails its own audit" "plan r1 has 0 close turns" "OK amend-todolist" amend-todolist --file index.md --input proposal.json "${EV[@]}"
script=$real_script
cp "$root/scripts/amend_todolist.js" "$mutant_dir/amend_todolist.js"
rm -f "$tmp/r1-task-sources.json"

build close-end ok
expect_out "close-check passes a report that covers every item and a close: line that agrees with it" "close-check turn=04 attempt=1 items=3 open=3 tail=none" close-check --file index.md --line "close: open=3; tail=none"
expect_ok "audit does not read direct-actions.jsonl or close-dispositions.jsonl" audit --file index.md "${EV[@]}"
build close-end none
expect_out "close-check passes a report with no open point" "items=3 open=0 tail=none" close-check --file index.md --line "close: open=0; tail=none"
build close-end tail
expect_out "close-check passes tail=written when the tail file exists" "open=3 tail=written" close-check --file index.md --line "close: open=3; tail=written"
build close-end fenced
expect_out "close-check reads no heading inside a code fence" "items=3 open=3" close-check --file index.md --line "close: open=3; tail=none"
build close-end amended
expect_out "close-check passes a report that lists the items of every plan of an amended run" "close-check turn=06 attempt=1 items=4 open=0 tail=none" close-check --file index.md --line "close: open=0; tail=none"
expect_out "end-check passes the last close of an amended run" "end-check close=06 open=0 disposed=0" end-check --file index.md
build close-end amended-superseded
expect_out "close-check leaves out an item whose turn an amendment superseded" "close-check turn=06 attempt=1 items=3 open=0 tail=none" close-check --file index.md --line "close: open=0; tail=none"
while IFS='|' read -r variant line reason; do
  build close-end "$variant"
  expect_violation "close-check rejects $variant" "$reason" close-check --file index.md --line "$line"
done <<'CASES'
item-missing|close: open=3; tail=none|item 3 is listed 0 times under ## Items
item-twice|close: open=3; tail=none|item 1 is listed 2 times under ## Items
item-word|close: open=3; tail=none|report line 4 under ## Items is not
open-no-point|close: open=2; tail=none|item 2 is open but no point under ## Open is [item 2]
duplicate-id|close: open=3; tail=none|point id O1 is used twice under ## Open
unknown-item|close: open=4; tail=none|point O1 names item 9, which the todolist does not have
amended-old-only|close: open=0; tail=none|item 1 is listed 0 times under ## Items
amended-superseded-listed|close: open=0; tail=none|## Items lists item 2, which is not an item to list
amended-bare-tail-id|close: open=0; tail=none|item r1.1 is listed 0 times under ## Items
unknown-turn|close: open=3; tail=none|point O2 names turn 07, which the ledger does not have
none-mixed|close: open=3; tail=none|`- none` is the only line of `## Open`
empty-open|close: open=0; tail=none|`## Open` is empty
ok|close: open=2; tail=none|the close: line says open=2 but ## Open has 3 points
ok|close: open=3; tail=written|the close: line says tail=written but 04-review-process-tail.md does not exist
tail|close: open=3; tail=none|the close: line says tail=none but 04-review-process-tail.md exists
ok||the close: line is not `close: open=<n>; tail=<written|none>`
CASES
build close-end not-run
expect_refused "close-check refuses a close that has not run" "close 04 has not ended ok (no attempt)" close-check --file index.md --line "close: open=3; tail=none"
build close-end stopped
expect_refused "close-check refuses a close that did not end ok" "close 04 has not ended ok (needs-human)" close-check --file index.md --line "close: open=3; tail=none"
expect_usage "close-check needs the close: line" "--line is required" close-check --file index.md

while IFS='|' read -r variant line original replacement; do
  build close-end "$variant"
  mutate "$original" "$replacement"
  script=$mutant_dir/delegation_plan.js
  expect_out "control: close-check without the check passes $variant" "close-check turn=0" close-check --file index.md --line "$line"
  script=$real_script
done <<'CASES'
item-missing|close: open=3; tail=none|if (states.length !== 1) problems.push(|if (false) problems.push(
open-no-point|close: open=2; tail=none|if (states.includes("open") && !report.points.some((point) => point.item === item)) {|if (false) {
duplicate-id|close: open=3; tail=none|if (seen.has(point.id)) problems.push(|if (false) problems.push(
tail|close: open=3; tail=none|else checker.check((tail === "written") === exists, where,|else checker.check(true, where,
amended-old-only|close: open=0; tail=none|for (const { entry: plan } of ledger.plans) {|for (const { entry: plan } of ledger.plans.slice(-1)) {
amended-superseded-listed|close: open=0; tail=none|if (Array.isArray(row.turns) && row.turns.some((key) => superseded.has(key))) continue;|
CASES

build close-end ok
expect_out "dispose records the parent's disposition of a point" "dispose close=04 open=O1 by=parent ref=1" dispose --file index.md --open O1 --by parent --ref 1
expect_out "dispose run again with the same disposition changes nothing" "dispose close=04 open=O1 by=parent ref=1 unchanged" dispose --file index.md --open O1 --by parent --ref 1
expect_refused "dispose refuses a second, different disposition of a point" "point O1 of close 04 is disposed of already" dispose --file index.md --open O1 --by user --ref 04a
expect_refused "dispose refuses a point the report does not have" "close 04 has no open point O9" dispose --file index.md --open O9 --by parent --ref 1
expect_refused "dispose refuses a direct-actions line that does not exist" "direct-actions.jsonl has no line 7" dispose --file index.md --open O2 --by parent --ref 7
expect_refused "dispose refuses an explicit-mode line whose words hold no mode" "the words of an explicit-mode action hold mode: and an autonomous mode's name" dispose --file index.md --open O2 --by parent --ref 2
expect_refused "dispose refuses a decision key the ledger lacks" "the ledger has no decision record \"04b\"" dispose --file index.md --open O3 --by user --ref 04b
expect_usage "dispose takes parent or user only" "--by must be parent or user" dispose --file index.md --open O3 --by session --ref 1
expect_usage "dispose takes a point id" "--open must be a point id" dispose --file index.md --open 3 --by parent --ref 1
expect_usage "a parent disposition takes a line number" "takes the direct-actions.jsonl line number" dispose --file index.md --open O2 --by parent --ref 04a
expect_violation "end-check holds the end while points are undisposed" "open point O2 has no disposition" end-check --file index.md
expect_out "dispose records the user's disposition of a point" "dispose close=04 open=O3 by=user ref=04a" dispose --file index.md --open O3 --by user --ref 04a
expect_out "dispose records the second parent disposition" "dispose close=04 open=O2 by=parent ref=1" dispose --file index.md --open O2 --by parent --ref 1
expect_out "end-check passes once every point has one disposition" "end-check close=04 open=3 disposed=3" end-check --file index.md
(cd "$tmp" && node -e '
  const fs = require("node:fs"), assert = require("node:assert/strict");
  const rows = fs.readFileSync("close-dispositions.jsonl", "utf8").trim().split("\n").map(JSON.parse);
  assert.deepEqual(rows, [{ record: "disposition", close: "04", open: "O1", by: "parent", ref: 1 },
    { record: "disposition", close: "04", open: "O3", by: "user", ref: "04a" },
    { record: "disposition", close: "04", open: "O2", by: "parent", ref: 1 }]);
')
pass=$((pass + 1))
build close-end ok
expect_out "dispose takes a human decision record of the run that answers another turn" "dispose close=04 open=O3 by=user ref=02a" dispose --file index.md --open O3 --by user --ref 02a
mutate 'return decision.decider === "human" ? null : `decision ${ref} was not made by a human`;' 'return decision.parent === close.key ? null : `decision ${ref} answers turn ${decision.parent}, not the close ${close.key}`;'
script=$mutant_dir/delegation_plan.js
expect_refused "control: a reference limited to the close's own decision records refuses it" "decision 02a answers turn 02, not the close 04" dispose --file index.md --open O2 --by user --ref 02a
script=$real_script
build close-end item-missing
expect_refused "dispose refuses a report that fails close-check" "the report of close 04 fails close-check" dispose --file index.md --open O1 --by parent --ref 1

build close-end disposed
expect_out "end-check passes when each open point has one disposition" "end-check close=04 open=3 disposed=3" end-check --file index.md
build close-end other-decision
expect_out "end-check passes a point disposed of with a human decision record that answers another turn" "end-check close=04 open=3 disposed=3" end-check --file index.md
build close-end none
expect_out "end-check passes a close with no open point and no disposition" "end-check close=04 open=0 disposed=0" end-check --file index.md
while IFS='|' read -r variant reason; do
  build close-end "$variant"
  expect_violation "end-check rejects $variant" "$reason" end-check --file index.md
done <<'CASES'
undisposed|open point O3 has no disposition
bad-ref|direct-actions.jsonl has no line 5
bad-line-ref|direct-actions.jsonl line 2 is not a direct-action record
double|open point O1 has 2 dispositions
unknown-point|close 04 has no open point O9
other-close|open point O1 has no disposition
not-run|close 04 of plan r0 has not run: the run has not reached its end
stopped|close 04 ended needs-human, not ok
after-amend|close 06 of plan r1 has not run: the run has not reached its end
item-missing|item 3 is listed 0 times under ## Items
CASES

while IFS='|' read -r variant original replacement; do
  build close-end "$variant"
  mutate "$original" "$replacement"
  script=$mutant_dir/delegation_plan.js
  expect_out "control: end-check without the check passes $variant" "end-check close=04" end-check --file index.md
  script=$real_script
done <<'CASES'
undisposed|checker.check(count === 1, where,|checker.check(true, where,
bad-ref|    if (refProblem !== null) checker.violation(at, refProblem);|
after-amend|const plan = ledger.plans.length > 0 ? ledger.plans[ledger.plans.length - 1].entry : undefined;|const plan = ledger.plans.length > 0 ? ledger.plans[0].entry : undefined;
CASES

build close-tail first
expect_out "amend-todolist turns a close's tail into a plan under a derived approval" "amend-todolist plan=r1 first=05 close=06" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
expect_ok "the plan amended from a close tail audits" audit --file index.md "${EV[@]}"
(cd "$tmp" && node -e '
  const fs = require("node:fs"), assert = require("node:assert/strict");
  const rows = fs.readFileSync("index.md", "utf8").split("\n").filter((l) => l.startsWith("{")).map(JSON.parse);
  const amendment = rows.find((r) => r.record === "amendment");
  assert.deepEqual([amendment.parent, amendment.after_turn, amendment.supersedes, amendment.source_file.split(/[\\/]/).pop()],
    ["04", "04", [], "04-review-process-tail.md"]);
  const close = rows.filter((r) => r.record === "turn").pop();
  assert.deepEqual([close.key, close.kind, close.plan, close.inputs], ["06", "close", "r1", ["01", "02", "03", "05"]]);
  const table = JSON.parse(fs.readFileSync("r1-task-sources.json", "utf8"));
  assert.deepEqual(table.items.map((row) => [row.item, row.source, row.turns]), [[1, "model", ["05"]]]);
')
pass=$((pass + 1))
expect_violation "end-check after a close-tail amendment waits for the new close" "close 06 of plan r1 has not run" end-check --file index.md
build close-tail next
expect_out "a second close tail is amended" "amend-todolist plan=r2 first=07 close=08" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
build close-tail next
expect_refused "a third model tail is past the per-run cap close tails share with decision-turn tails" "amendment cap reached" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
cp "$root/scripts/amend_todolist.js" "$mutant_dir/amend_todolist.js"
(cd "$tmp" && node -e '
  const fs = require("fs"), file = process.argv[1];
  const original = "[\"decision-turn\", \"close\"].includes(old.get(entry.parent)?.kind)";
  const source = fs.readFileSync(file, "utf8");
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, "old.get(entry.parent)?.kind === \"decision-turn\""));
' "$mutant_dir/amend_todolist.js")
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
script=$mutant_dir/delegation_plan.js
expect_out "control: a cap that counts decision-turn tails alone lets the third close tail through" "amend-todolist plan=r3 first=09 close=10" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
script=$real_script
cp "$root/scripts/amend_todolist.js" "$mutant_dir/amend_todolist.js"
rm -f "$tmp"/r[1-9]-task-sources.json

while IFS='|' read -r variant reason; do
  build close-tail first
  (cd "$tmp" && node -e '
    const fs = require("node:fs"), variant = process.argv[1];
    const request = JSON.parse(fs.readFileSync("close-tail-request.json", "utf8"));
    if (variant === "raising") request.raising = "02";
    if (variant === "replace") request.disposition = "replace";
    if (variant === "adjudication") request.adjudication_line = "adjudication: work-state=complete; option=listed; tail=written";
    if (variant === "line-none") request.close_line = "close: open=1; tail=none";
    if (variant === "line-missing") delete request.close_line;
    if (variant === "tail-other") request.source_file = "02-execute-tail.md";
    fs.writeFileSync("close-tail-request.json", JSON.stringify(request));
    if (variant === "tail-other") fs.writeFileSync("02-execute-tail.md", fs.readFileSync("04-review-process-tail.md"));
  ' "$variant")
  if [[ $variant == raising || $variant == replace || $variant == adjudication ]]; then
    expect_usage "a close-tail request with $variant is a usage error" "$reason" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
  else
    expect_refused "a close-tail request with $variant is refused" "$reason" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
  fi
  if [[ -e "$tmp/r1-task-sources.json" ]]; then printf 'FAIL %s: a rejected close tail left a source table\n' "$variant" >&2; exit 1; fi
done <<'CASES'
raising|a close tail has no raising turn
replace|a close tail has no raising turn
adjudication|a close tail has no raising turn
line-none|invalid close: line for this tail
line-missing|invalid close: line for this tail
tail-other|tail source does not belong to the adjudication
CASES
build close-tail first
(cd "$tmp" && node -e '
  const fs = require("node:fs");
  const request = JSON.parse(fs.readFileSync("close-tail-request.json", "utf8"));
  request.parent = "02"; request.raising = "02"; request.after_turn = "04";
  fs.writeFileSync("close-tail-request.json", JSON.stringify(request));
')
expect_usage "close_line on a request whose parent is not a close is a usage error" "close_line belongs to a close tail only" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
rm -f "$tmp"/r[1-9]-task-sources.json

build close-tail answer
expect_out "amend-todolist turns a human answer on a close into a plan under the user's approval" "amend-todolist plan=r1 first=05 close=06" amend-todolist --file index.md --input close-answer-request.json "${EV[@]}"
expect_ok "the plan amended from a human answer on a close audits" audit --file index.md "${EV[@]}"
(cd "$tmp" && node -e '
  const fs = require("node:fs"), assert = require("node:assert/strict");
  const rows = fs.readFileSync("index.md", "utf8").split("\n").filter((l) => l.startsWith("{")).map(JSON.parse);
  const amendment = rows.find((r) => r.record === "amendment");
  assert.deepEqual([amendment.parent, amendment.after_turn, amendment.supersedes, amendment.source_file.split(/[\\/]/).pop()],
    ["04a", "04", [], "04a-decision.md"]);
  const close = rows.filter((r) => r.record === "turn").pop();
  assert.deepEqual([close.key, close.kind, close.plan], ["06", "close", "r1"]);
')
pass=$((pass + 1))
rm -f "$tmp"/r[1-9]-task-sources.json
build close-tail answer
cp "$root/scripts/amend_todolist.js" "$mutant_dir/amend_todolist.js"
(cd "$tmp" && node -e '
  const fs = require("fs"), file = process.argv[1];
  const original = "const closeAnswer = asked?.record === \"turn\" && asked.kind === \"close\";";
  const source = fs.readFileSync(file, "utf8");
  if (!source.includes(original)) { process.stderr.write("mutation target absent\n"); process.exit(2); }
  fs.writeFileSync(file, source.replace(original, "const closeAnswer = false;"));
' "$mutant_dir/amend_todolist.js")
cp "$root/scripts/delegation_plan.js" "$mutant_dir/delegation_plan.js"
script=$mutant_dir/delegation_plan.js
expect_refused "control: without the close-answer path the same request is refused" "raising turn has no effective decision request" amend-todolist --file index.md --input close-answer-request.json "${EV[@]}"
script=$real_script
cp "$root/scripts/amend_todolist.js" "$mutant_dir/amend_todolist.js"
rm -f "$tmp"/r[1-9]-task-sources.json
while IFS='|' read -r variant reason; do
  build close-tail answer
  (cd "$tmp" && node -e '
    const fs = require("node:fs"), variant = process.argv[1];
    const request = JSON.parse(fs.readFileSync("close-answer-request.json", "utf8"));
    if (variant === "raising") request.raising = "02";
    if (variant === "close-line") request.close_line = "close: open=1; tail=written";
    if (variant === "work-state") request.work_state = "complete";
    if (variant === "derived") {
      const rows = fs.readFileSync("approvals.jsonl", "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l));
      Object.assign(rows[rows.length - 1], { kind: "derived", parent_approval_ref: "ap1" });
      fs.writeFileSync("approvals.jsonl", rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
    }
    fs.writeFileSync("close-answer-request.json", JSON.stringify(request));
  ' "$variant")
  if [[ $variant == raising || $variant == close-line || $variant == work-state ]]; then
    expect_usage "a close-answer request with $variant is a usage error" "$reason" amend-todolist --file index.md --input close-answer-request.json "${EV[@]}"
  else
    expect_refused "a close-answer request with $variant is refused" "$reason" amend-todolist --file index.md --input close-answer-request.json "${EV[@]}"
  fi
  if [[ -e "$tmp/r1-task-sources.json" ]]; then printf 'FAIL %s: a rejected close answer left a source table\n' "$variant" >&2; exit 1; fi
done <<'CASES'
raising|an answer on a close has no raising turn
close-line|an answer on a close has no raising turn
work-state|an answer on a close has no raising turn
derived|tail requires a human approval naming this decision and the tail sha256
CASES
build close-tail first
expect_out "cap setup: the first model close tail" "amend-todolist plan=r1 first=05 close=06" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
build close-tail next
expect_out "cap setup: the second model close tail" "amend-todolist plan=r2 first=07 close=08" amend-todolist --file index.md --input close-tail-request.json "${EV[@]}"
build close-tail answer-next
expect_out "a human answer on a close is applied past the cap that model tails share" "amend-todolist plan=r3 first=09 close=10" amend-todolist --file index.md --input close-answer-request.json "${EV[@]}"
expect_ok "the run holding two model close tails and a human answer audits" audit --file index.md "${EV[@]}"
rm -f "$tmp"/r[1-9]-task-sources.json

case $(uname -s) in
  MINGW*|MSYS*)
    build base
    native_script=$script
    script=$(cygpath -m "$script")
    export MSYS_NO_PATHCONV=1
    msys_path() { local m d; m=$(cygpath -m "$tmp/$1"); d=${m:0:1}; printf '/%s%s\n' "${d,,}" "${m:2}"; }
    MEV=(--approvals "$(msys_path approvals.jsonl)" --resolutions "$(msys_path resolutions.jsonl)" --policy "$(msys_path policy.jsonl)")
    expect_ok "validate reads MSYS-form ledger and evidence paths" validate --file "$(msys_path ledger.jsonl)" "${MEV[@]}"
    expect_ok "audit reads MSYS-form ledger and evidence paths" audit --file "$(msys_path ledger.jsonl)" "${MEV[@]}"
    expect_ok "dispatch-check reads MSYS-form ledger, call and evidence paths: Pi call" dispatch-check --file "$(msys_path ledger.jsonl)" --turn 03 --call "$(msys_path pi.json)" "${MEV[@]}"
    expect_ok "dispatch-check reads MSYS-form ledger, call and evidence paths: Claude Code call" dispatch-check --file "$(msys_path ledger.jsonl)" --turn 02 --call "$(msys_path cc.json)" --deadline 1800 "${MEV[@]}"
    expect_refused "an unreadable MSYS-form ledger path is reported as written" "$(msys_path absent.jsonl): cannot read" validate --file "$(msys_path absent.jsonl)" "${MEV[@]}"
    unset MSYS_NO_PATHCONV
    script=$native_script
    ;;
esac

printf 'delegation_plan_test: %s cases passed\n' "$pass"
