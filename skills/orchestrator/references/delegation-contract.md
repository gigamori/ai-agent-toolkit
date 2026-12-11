# Delegation contract — `mo-delegation-v2`

The normative definitions for how orchestrator delegates without giving a
child more authority than the parent, adopts a model request, resolves and
approves it, pins it at launch, and records the run. `SKILL.md` and both harness
references point here instead of restating structures; this file is the one
place each structure is defined. Concepts are named here, not any host's API:
where a host does not publish the observation route, the run stops before
delegation (see §1).

Node helper: `scripts/delegation_plan.js` validates the data this file
defines (`validate`, `dispatch-check`, `audit`). It proves the integrity of
the data handed to it and nothing more: not the truth of a host's evidence,
not the authenticity of an approval event, and it cannot stop a shell that
bypasses it. Enforcement lives at the host's launch entry.

## 1. Route availability and the invariant

**A delegation never gives a child more authority than the parent session
has.** This is not a state read before the call: a refusal is decided per
call at the host's call boundary (a `tool_call` handler or tool
replacement on Pi; the permission rules and PreToolUse hooks on Claude Code)
and cannot be read ahead. It holds because of the **route**: the native
subagent route carries the host's mandatory guards into the child, so a
parent doing the same work itself is under the same guards. A permission
state is therefore not computed, and the presence of a handler, a load error
or an extension never decides whether to delegate. A refusal that does occur
is classified afterwards (§6). The guarantee is of the route, for the agent the
skill runs by default: a named agent's own definition can change the child's
environment, and §2.2 says what the table does and does not show of it.

The only route question asked before the first delegation, and again at the launch
entry, is whether the **native route is available**, with its published
constraints and reason. It is asked once per run: a follow-up run (`SKILL.md`,
Follow-up runs) asks it again for itself, since a route's availability can
change between runs. It is read through the route the harness reference
names — structured startup information or a read-only query the host
publishes. The skill never searches a private settings file for it, and never
launches a real agent to discover it.

| observed | run behavior |
|---|---|
| native `available` | plan and run within the published constraints |
| native `unavailable` (delegation off, profile invalid, tool absent) | `blocked` before delegation, quoting the host's reason string. No CLI detour |
| no observation route (a build before the contract) | the model cannot be fixed: `blocked` before delegation, naming the old build |
| extension load error, presence of `tool_call` handlers | not a delegation input. The parent doing the work itself is in the same state |

What a call reveals — the model-fixing field, recursion suppression, the
evidence lines — is not checked before delegating. Every call
carries the approved binding, and recursion off where the host publishes per-call recursion suppression; a shortfall is classified
from the call's result (§6).

A v2 run never starts a child through the CLI or a free shell, the judge
included. The existence of a shell, a CLI binary or skill text is never
grounds for delegation, and a refused or disabled capability is not
re-created by a CLI that could run it.

One route is not a delegation: `parent`, a planned step the parent session
does itself (§5). It starts no child and carries no model, so nothing in this
section applies to it, and it is never a way to delegate: work handed to
another session goes through the native route.

Constraint comparisons that may be coded: allowed-tools subsets, non-growth of
recursion caps, launch counts and deadlines, fixed cwd equality. The meaning
of an arbitrary hook or policy sentence is not
generally comparable in code.

Recursion and skills: a child never re-delegates. The call carries the host's
per-call recursion suppression (a `nested: false` equivalent) where the host
publishes one. A child may load skills: skill disablement, whether host-fixed,
call-specified or published as a constraint, is neither required nor checked,
and is not a recursion guard. The orchestrator is not restarted from a child:
`SKILL.md` Step -1 stops when the host marks the session as a child (its child
check) and when `ORCHESTRATOR_DEPTH` is set. A host that publishes neither a
child mark nor per-call recursion suppression has neither stop; its harness
reference says so. The child check is the skill's own prompt-level stop; the
host does not know the skill's name. Per-call recursion suppression covers
only the native route: a fresh CLI process that a child starts from its shell,
directly or through a skill that does, is outside both that suppression and
the child check. This is accepted, not guarded. `ORCHESTRATOR_DEPTH` stays as
the defense of the CLI mechanics that remain only for stop observation, not as
a delegation ground. A refused operation is not retried in another shape; a withdrawn permission
stops the run. Only an ordinary transient launch failure feeds the existing
not-started/`aborted` rules.

Taskflow's project-notes scan denial reaches a Pi child of a taskflow-enabled
session. The denial judges the `grep` tool only, in the parent and the child
alike, and is not something the run works around.

## 2. Model request sources

Priority: **runtime prompt → the environment's child-agent model setting →
skill default**.

- `runtime` — a request made at execution time: whole-run, per-step, or
  per-effort, spoken in the launch prompt or normalized from a `(model:
  VALUE)` in the input document the user designated for this run. The original
  wording and its scope are preserved verbatim into each turn's selection.
  Quotations inside the document, past-run records, and artifact mentions are
  not requests. A direct launch-prompt specification outranks a normalized
  document one on conflict. Two requests from the same source that conflict
  without a readable target are confirmed with the user, never averaged.
  - The `--model=<ultra>,<pro>,<basic>` launch option is another way to write
    the launch prompt's request, not a source of its own: each slot is the
    same request as that text in free text, matched, approved and carried by
    `--auto` under the rules of this file unchanged. Three values are
    per-effort requests by position; one value is a whole-run request; a
    zero-length slot is no request for that effort. `selection.source` is
    `runtime`, `selection.request` the slot's text exactly as written, and
    `scope_ref` `invocation:--model:<effort>` (three values; the effort the
    turn's own effort rule decided picks the slot) or `invocation:--model:run`
    (one value, `effort: null` as for any whole-run request). A step whose
    own `(model:)` loses to it still gets its effort in the usual order.
  - A `--model` option together with a free-text model request in one launch
    prompt is not a conflict to confirm: the run is `blocked` before plan
    approval, whether or not their targets overlap.
  - A follow-up run (`SKILL.md`, Follow-up runs) carries the original launch
    prompt's model request, flag and free text alike; one in the follow-up
    input replaces it for that run. Its `scope_ref` is
    `carried:<the original scope_ref>` or `followup:<its scope>`, and the
    original wording stays in `request`. The `blocked` rule above covers one
    launch prompt, never a carried request against a follow-up's.
- `environment` — the setting by which the environment chooses models for
  child-agent calls, including any per-work-class or per-effort mapping. Its
  observed state is `configured` / `absent` (the host publishes no such
  setting) / `unset` (exists, nothing selected) / `invalid` /
  `unobservable` / `ambiguous` / `unresolved`. Only `absent` and `unset` fall
  through to the skill default; any other state stops — it is never silently
  replaced by a lower source. An agent definition or parent-model inheritance
  counts as this source only when the environment publishes it as an explicit
  selection rule that can be pre-resolved.
- `skill` — `references/execution-profiles.md`, the mandatory default. Its
  rows are `basic` / `pro` / `ultra`, with one bare model token in each of
  `CC` and `Pi`. Each `Pi thinking` cell is one level from §2.1 or `-` (no
  request). A malformed profile is `blocked`; a higher source never hides a
  broken profile. No cross-effort fallback.

An explicit model that makes effort unnecessary records `effort: null`.
"Everything with X" in a runtime request is not overridden by a mode name or
an inferred effort. Mode, role and effort are work classifications; a model
name, a thinking setting and a source are not identified with them.

### 2.1 Thinking request sources

Choose runtime thinking independently of the model source. Use the model
request rules above for whole-run, per-effort and per-step scope, direct
launch wording over designated document metadata, conflict clarification,
and exclusion of quotations, prior runs and artifact mentions. Keep the
winning wording verbatim and its scope in the resolution's `grounds` as
well as the thinking provenance in §5. Do not infer a request from the work's
mode, effort or difficulty.

The level vocabulary is `off|minimal|low|medium|high|xhigh|max`. Step
metadata requires one exact level token. At launch, a natural-language
request can be resolved to this vocabulary, but mark it `nl-interpret`, not
`exact`; show the original wording, scope and proposed level for approval (§4).

A model request of the launch prompt (a `--model` slot or free text) whose
text after its last `:` equals one token of the vocabulary exactly is two
requests: the text before that `:` is the model, and the token is a runtime
thinking request, match kind `exact`, with the model request's scope
(`gpt-6.2-sol:xhigh` is the model `gpt-6.2-sol` at `xhigh`). Any other `:`
belongs to the model name (`gpt-6:beta` is one model name). The wording
kept verbatim for both is the whole text, and the thinking request competes
with any other runtime thinking request under the rules above. Where the
harness cannot realize a runtime thinking request, the request stops the
plan as its reference says.

Without a runtime thinking request, take thinking only from the selected
model source: the host's selected environment candidate carries its own
thinking; the skill's Pi model pairs with that row's `Pi thinking` cell; a
runtime model does not take thinking from either lower source. See the harness
reference for realization, including when a request must stop the plan.
Thinking follows the same binding through recovery, decision and retry as its
model; any resolution made anew, a plan made again included, applies these
same rules.

### 2.2 Agent request sources

The agent a turn's child runs as is chosen apart from its model and thinking,
by the same priority: **runtime prompt → the environment's child-agent
setting → skill default**.

- `runtime` — an agent named at execution time: in the launch prompt (free
  text, for the whole run or for a step), or normalized from an `(agent: NAME)`
  in the input document the user designated for this run. A direct
  launch-prompt naming outranks a document one. Two conflicting namings from
  the same source with no readable target are confirmed with the user. Quotations,
  past-run records and artifact mentions are not requests. There is no
  `--agent` option. A follow-up run carries the original launch prompt's agent
  request, and one in the follow-up input replaces it for that run.
- `environment` — no host publishes a setting that selects a child's agent, so
  its state is `absent`: it is not looked for, and no file is scanned to find
  one.
- `skill` — the run's default agent: `general-purpose`, or the agent the
  contract record's `default_agent` names. A Claude Code run names the bundled
  `orchestrator-turn` there (`references/harness-cc.md`, Agent selection); a Pi
  run names none.

A turn whose agent is the run's default agent records neither
`dispatch_plan.agent` nor `agent_scope`. When `default_agent` names an agent
other than `general-purpose`, that agent has an `agent` record like any other,
written before the plan is presented. Where the host's published evidence shows that
`general-purpose` is a user's or a project's own definition rather than the
built-in (Pi: the model resolve returns its `agent` with that `source`), the
run also holds one `agent` record for it, `scope` `null` where none was
passed; `validate`, `audit` and `plan-table` check that record like any other. For any other agent the turn record carries `agent` (and
`agent_scope` where the harness has scopes), and `policy.jsonl` holds an
`agent` record (§5) for that name and scope, written before the plan is
presented. The record says only what the host publishes; the harness reference
names that evidence and how it maps onto the record. A skill-side read of agent
files or settings is not evidence. The model binding is resolved without the
agent: a resolution reference does not pin the agent.

What the plan table and the approval do with the record:

- `not-found`: the table says so and the plan cannot be approved;
  `dispatch-check` refuses its turns. The user's answer (another agent, or the
  default) changes the plan before approval, so it is written into a new run
  directory.
- An agent whose known tools hold no write tool and no shell cannot write the
  turn's deliverable: the same treatment. An agent whose tools are unknown is a
  warning only.
- On a Claude Code run (one whose contract record has `default_agent`, or a
  call of the Claude Code shape at `dispatch-check`), an agent whose record
  does not show `Agent` withheld can start a subagent: the same treatment, the
  table marking it `— can delegate`, and an agent with no record at all (the
  built-in `general-purpose`) shows nothing withheld. Whether a record shows
  `Agent` withheld is the harness reference's reading of its `tools` and
  `disallowedTools`. Pi has no such check.
- A declared `model:` is shown, with a warning when it is not the turn's
  resolved model. It never changes how the model is chosen: the call carries
  the approved binding.
- Under `--auto` no table is presented, so `plan-table --auto` (§8) decides:
  a not-found agent, an agent that cannot write the deliverable, a Claude
  Code agent that can start a subagent and a declared-model mismatch make it
  exit 1 with `VIOLATION auto-stop:` lines, and
  the run stops before any turn is delegated, as `needs-human`.
- `agent` and `agent_scope` ride the approval: a call naming another agent or
  scope is refused (§8). The record is a copy made at planning; a definition
  that changes before the call is not detected.
- A definition can also change the child's own environment (permission mode,
  hooks, added servers or extensions). What the host's published evidence does
  not show, the table cannot show and the approval does not cover; the harness
  reference says what its host shows.

Inserted turns: `recovery-debug` and `decision-turn` run as the run's default
agent.
`recovery-reexecute` and `decision-rerun` carry the agent and scope of the turn
they re-run, never a new choice. The restart judge keeps its dedicated launch
and takes no agent. `(agent:)` is restricted metadata like `(model:)`,
`(thinking:)`, `(pj:)` and auto-*: a plan made again takes one only from the
step of the remaining-steps file that carries it (`SKILL.md` Execution 7.4),
and a document an earlier run produced does not request one (`SKILL.md`,
Follow-up runs).

## 3. Resolution

Resolution starts only after the source is chosen. Existence grounds are the
target host's published candidates, public aliases, or resolver results —
never a model recalled from an LLM's memory. Matching order and ambiguity
handling follow the harness reference's published resolver rules; no
cross-harness fuzzy matcher and no unconditional always-newest /
never-newest rule applies.

- Resolution granularity is recorded explicitly: `provider-model` (a provider
  plus an existing model id) or `harness-ref` (a model reference name the
  environment publishes). A `harness-ref` is never recorded as physically
  resolved.
- Thinking is recorded separately from effort, with state `fixed` (a value) /
  `host-inherited` / `undisclosed`. No value is invented for an undisclosed
  state. A request for thinking whose realization cannot be confirmed is not
  recorded as satisfied. Record the host's confirmed effective binding;
  a request the harness cannot carry or confirm is `blocked` before approval.
- On a route change, the model name is not the only thing carried: effective
  thinking, tool constraints and cwd are maintained too. A
  route that inherits parent thinking under an explicit model is not treated
  as equal to a route applying an effort's thinking.
- A model id resolved from natural language is not streamed into an existing
  tool contract that passes the user's words verbatim. A route whose host
  accepts only verbatim user text is not counted as supporting resolved
  values until the host publishes a contract that accepts the adopted
  resolution.

## 4. Approval evidence

Approval ties a plan to a user event. Three kinds:

- `user-plan` — the user approved a presented plan. Carries a reference to
  the original event, and the scope. A message that asks for a change to a
  presented plan and approves in the same breath approves the revised plan only
  when the revised plan keeps the `Source:` todolist and every row's `Step`
  text and differs from the presented one by nothing but the requested change
  and what follows from it (renumbered turns (`#`), regrouped `Group` cells,
  each turn's `Constraints:`). The revised plan is a new plan in a new run
  directory; its table is presented with one sentence saying what changed, and
  that message, quoted as `event_ref`, is its `user-plan` approval. Any other
  difference (a new `Warnings:`, a new run on the `Same todolist:` line, a
  model or thinking resolution that is not an `exact` match, a row or a cell
  nobody asked for, a table that cannot be approved) is shown and waits. A
  change to the steps asked for in words never rides the same message: the
  step-design child writes the new run directory's `steps.md`, shown in full
  by the table's `Steps:` block, and the plan waits for the user's next
  message. A `steps.md` the user edited is copied into a new run directory;
  when `plan-compare` (§8) finds its turns differing from the presented ones
  only in their text, the message that asked to run it is its approval. A
  discarded version has no approval record.
  The approving message is an execution command (`SKILL.md`, Turn plan): a
  reply to the presentation or a re-showing, a later message of the same
  session asking to run the plan, or a message of another session naming its
  run directory. A launch with `--auto` for an input whose plan waits
  presented is also one, with that launch as `event_ref`: the plan runs as
  `user-plan`, and the `auto-invocation` conditions below are not checked
  again. `start-run` (§8) refuses a `user-plan` start for a plan that was
  never presented, or whose document or `steps.md` changed since it was
  drawn. Apart from `plan-compare`, the helper does not compare two versions,
  and it cannot tell that the message was an approval (§8). A plan that rides
  `--auto` is not covered: nothing is presented.
- `auto-invocation` — the user's actual `--auto[=N]` invocation instruction;
  its `event_ref` quotes that text, `--auto` included. It approves the
  invocation's first plan, and a plan made again for which `plan-change`
  answered `auto=yes` (§7); steps the step-design child wrote ride it too.
  `start-run` refuses an `auto-invocation` start for a plan that was
  presented. Code counts the plans made again unapproved,
  across the runs of the invocation, up to `N` (`--auto` alone is 2,
  `--auto=0` is none); a plan made again because a resolution changed is
  never one of them.
  Legal only when every resolution the plan uses is `exact`: the
  model resolution qualifies as exact and any runtime thinking is an exact
  level token, with no semantic interpretation. A non-exact match on either
  axis makes the combined resolution non-exact. A mechanical or unique resolution is
  not a user approval; neither is an LLM-written `approved: true`. Under
  `--auto`, a resolution derived from natural language, an abbreviation, an
  alias, a prefix, or a series still requires an explicit approval of scope
  and target; a non-interactive run stops before starting, as `needs-human`,
  showing the resolution and the concrete approval request.
- `derived` — a kind an earlier build wrote, for an insertion or an
  amendment under the plan's contingency policy. A run this build writes
  records none, and no `contingency` record either: every plan's
  `contingency_policy_ref` is null. Reading a ledger an earlier build wrote,
  `validate` still checks that a plan approved by a `derived` approval names
  a parent approval that resolves, and that a non-null
  `contingency_policy_ref` names a `contingency` record.

A plan's approval covers its route-parent steps (§5) and every turn the
recovery and decision loops insert into it, as it covers its other turns: an
inserted turn's delegation carries the plan's own `approval_ref`.

Match kinds recorded in resolution evidence: `exact`, `alias`, `prefix`,
`series`, `nl-interpret`. Only `exact` may ride `auto-invocation`. When the
scope's reading or the match kind cannot be confirmed, approval is not
skipped.

## 5. Ledger — run-directory record structures

New runs use `contract.version: ` `` `mo-delegation-v2` ``. The previous
`adaptive-effort-v1` stays readable and read-only: no v2 record is ever
appended to a v1 run, and a new run or plan is made from v1 artifacts rather
than extending them. One JSONL block per run index, one record per line,
fields exactly as tabled here — an unlisted key is rejected. Line order is
the ledger's time order; nothing in a record carries a clock.

Evidence lives in three append-only JSONL files beside `index.md` in the run
directory, referenced by `*_ref` fields — never inlined into the index:

- `approvals.jsonl` — `approval` records (`key`, `kind`, `event_ref`,
  `parent_approval_ref` — each null where it does not apply — `scope`,
  optional `contingency_ref` on a `derived` approval)
  and `contingency` records (`key`, `allowed_kinds`, `origin_turn`,
  `mode_policy`, `effort_policy`, `model_binding`, `scope`, `tool_constraints`,
  `caps`). A run this build writes holds `user-plan` and `auto-invocation`
  approvals only (§4); the rest are read in a ledger an earlier build wrote.
- `resolutions.jsonl` — `resolution` records: `key`, `turn`, `request`,
  `source`, `observed_state`, `candidates`, `match`, `resolved_model`,
  `granularity`, `thinking` (`{state, value?}`), `grounds` (include thinking
  source, original wording and scope when requested or fixed).
  Before dispatching a new recovery or decision insertion, append a resolution
  record with a fresh `key` and the inserted turn's own `turn` key. Carry over
  the approved model and thinking binding without changing the host dispatch
  arguments or resolving again. Use the new evidence key in both
  `turn.selection.resolution_ref` and `delegation.resolution_ref`, not the
  inherited turn's evidence key. A retry of the same turn reuses its record.
  `observed_state` is the state of the environment's child-agent model
  setting, carried by an `environment` source (`configured`) or a `skill`
  source (`absent` or `unset`); a harness that has no such setting records
  `absent`. For a `runtime` source it is null: the validator requires the
  field but checks its value only for `environment` and `skill` sources.
- `policy.jsonl` — `route-policy` records (`key`, `route`, `state`,
  `constraints`, `grounds`) with `state` `available | unavailable`, and
  `env-model-setting` records (`key`, `state`, `per_effort`, `grounds`), and
  `agent` records for the agents of §2.2 (below). A
  new run writes no `permission` record. A recorded run may still carry
  `permission` records and the route states `permitted | unsupported |
  denied | unknown | allow | deny`: they are read, resolved by `policy_ref`
  and not inspected. So are `plan.digest`, `target_digest` and
  `snapshot_keys` in a recorded run; a new run writes none of them.

Two more files beside `index.md` are written only by a helper and never by
hand. `validate` and `audit` never read them, and no `*_ref` field names
them:

- `direct-actions.jsonl` — one `direct-action` line per piece of work the
  parent did on the target itself, appended by `scripts/parent_step.js end`:
  `record`, `began` and `ended` (offset-aware ISO 8601 times), `designation`
  (`context` — the parent's own context called for it; `explicit-mode` — the
  user's own message named an autonomous mode as `mode:<name>`;
  `explicit-nl` — the user's own words said the parent does it itself),
  `words` (the user's words verbatim for an `explicit-*` designation, null for
  `context`; an `explicit-mode` line's words hold `mode:` followed by one of
  the ten autonomous mode names), `repo` (the git work tree), `head_before`
  and `head_after`, `files` (`{path, before, after}` for each file whose git
  blob id changed between `begin` and `end`: tracked files and untracked files
  no ignore rule hides, a committed change included; `null` where no file was)
  and `declared` (`{path, before, after}` sha256 values, `null` for no file, of
  each absolute path the parent declared at `begin`). It lives in the run
  directory the parent names: the session's latest one. It records and never
  refuses: whether the work was the parent's to do is not checked. A write
  under an ignore rule that was not declared, and work not wrapped in
  `begin`/`end`, are not seen. `parent_step.js begin --run <run dir> --input
  <run dir>/<request.json>` takes `{repo, designation, words, declare}`, saves
  the work tree's state in `<run dir>/.parent-step.json` and refuses a second
  `begin` before `end`; `end --run <run dir>` appends the line and prints
  `OK parent-step end line=<n> …`, `<n>` being its line number. Exit 64: the
  command line or the request is wrong (a designation outside the vocabulary,
  missing or unwanted words, an `explicit-mode` without the mode token, a
  relative or directory path) and nothing was saved; exit 1: refused (no git
  work tree, no commit, a step already open or none open); exit 70: a defect.
- `plan-change.json` — the mark that the run's plan changed (`SKILL.md`
  Execution 7.4), written once by `delegation_plan.js plan-change` (§8): one
  JSON line `{"record":"plan-change","cause":<key>,"cause_kind":<"human-decision"|"llm-decision"|"stale-plan">,"limit":<N>,"used":<u>,"granted":<true|false>,"remaining":"<key>-remaining.md"}`.
  `limit` and `used` are the invocation's count of plans made again
  unapproved when the mark was written, and `granted` whether the next plan
  may go ahead unapproved. `dispatch-check` refuses every turn of a run that
  holds it and reads the mark of the run a run's `continues:` names before
  that run's first dispatch; `auto-budget` and `plan-change` read it to carry
  the count; `end-report` reports a run that holds it as `stopped`.
- Route names: a new run writes `native-subagent` for the native route in
  `dispatch_plan.route`, `delegation.route`, the route `dispatch-check` derives
  and its `route-policy`. Recorded runs also used `native` and `subagent`; those three
  are the native routes, and any other route — CLI, shell, anything else — is
  rejected on every turn, delegation and dispatch, whatever the policy record
  says. The one exception is `parent` in a `turn`'s `dispatch_plan` (below):
  it is not a delegation route, and no delegation, dispatch or `route-policy`
  names it. A delegation's `policy_ref` names a `route-policy` (or, in a recorded
  run, a `permission`) record; a current-vocabulary one must be `available`.
  `dispatch-check` takes the last current-vocabulary `route-policy` record for
  the dispatch route in file order and requires it to be `available`; no such
  record refuses the dispatch.

No secrets, credentials or unneeded configuration go into any of these. The
ledger is inspection evidence, not a resumable scheduler; the status
vocabulary children return is unchanged.

The initial plan's records are written before the user approves it, so that
the plan table can be drawn from them: the plan's `approval_ref` and its
source table's `approvalRef` name an approval record that is appended only
when the plan is approved, and `validate` and `audit` are run once it exists.
A run holds one plan. A follow-up run (`SKILL.md`, Follow-up runs) and a run
that makes a plan again (`SKILL.md` Execution 7.4) each have a ledger of
their own with their own `r0` and approval; nothing is appended to an earlier
run's ledger, and the prose line `continues: <earlier run directory>` is the
only link.

| record | fields besides `record` |
|---|---|
| `contract` | `version` = `mo-delegation-v2`; must be the block's first line; `default_agent` optional: the agent a turn runs as when its `dispatch_plan` names none (absent: `general-purpose`) |
| `plan` | `id`, `replaces`, `after_turn`, `approval_ref`, `contingency_policy_ref` — a run this build writes sets `replaces`, `after_turn` and `contingency_policy_ref` null |
| `turn` | `key`, `plan`, `kind`, `step`, `parent`, `inherits`, `inputs`, `mode`, `effort`, `effort_source`, `budget_refs`, `rebinds`, `amendment_ref`, `selection`, `dispatch_plan`, `deadline`; `role` optional; `amendment_item` required when `amendment_ref` is non-null — a run this build writes sets `rebinds` and `amendment_ref` null |
| `delegation` | `id`, `owner`, `owner_kind`, `plan`, `approval_ref`, `resolution_ref`, `policy_ref`, `route`, `actual_selection_args`, `call_ref`, `reported_model`, `reported_thinking`, `deadline`; `agent` optional |
| `attempt` | `turn`, `attempt`, `delegation_id` (null for a route-parent turn), `reported_status`, `effective_status`, `file` |
| `decision` | `key`, `parent`, `decider`, `file` — a human's answer only, as before |
| `amendment` | `key`, `plan`, `replaces`, `after_turn`, `parent`, `cause`, `source_file`, `source_sha256`, `supersedes`, `replacements` — written by an earlier build only (§7) |

- `step`: for a planned turn, the number of its source item (an integer),
  never the item's text, which stays in the plan's `<plan>-task-sources.json`.
  `audit` compares it with that table when the
  table sits beside the ledger: the turn must be listed under exactly that
  item. An interactive item (mode `ask`, `discuss`, `brainstorm`, `organize` or
  `explain`) is a source-table row with an empty `turns` list and has no turn;
  `remaining-steps` lists it as unexecuted and the plan table shows it as `not
  run`. `dispatch-check` makes the same comparisons for the turn it is about
  to send, and for that turn only. The `step` of a dynamic turn
  (`recovery-debug`, `recovery-reexecute`, `decision-turn`, `decision-rerun`)
  is the `step` of its originating turn (its key without the suffix letters),
  copied, never retyped from the todolist; `audit` compares an integer one with
  it. A string `step` is not checked, nor is a rebind turn's.
- Close turn (`kind: close`): a kind an earlier build wrote as each plan's
  last turn. A run this build writes has none, and no helper writes one. A
  ledger that holds one is read: `validate` and `audit` take its record as a
  turn's, `dispatch-check` refuses it, and `end-report` does not count it.
- Route-parent turn (`dispatch_plan` exactly `{"route": "parent"}`): a
  planned step of a source item that the parent session does itself, not a
  delegation. Its `mode`, `effort`, `effort_source`, `selection` and
  `deadline` are null and it has no `role`; a turn on a native route always
  has a mode. An item that only route-parent turns carry has `mode: null` in
  the source table, and an item with a mode has a turn on a native route. A
  route-parent turn has no `delegation` record and no `dispatch-check`; its
  `attempt` has `delegation_id: null`, `reported_status: null` (no child
  reported), an `effective_status` of `ok`, `failed`, `blocked` or
  `needs-human`, and `file` its report in the run directory. It takes no
  inserted turn: no recovery, decision or re-run has it as its originating
  turn, and an attempt other than `ok` stops the run.
- `selection`: `source` (`runtime` / `environment` / `skill`), `request`
  (original wording), `scope_ref` (origin and scope reference),
  `resolution_ref` (resolutions.jsonl key), `resolved_model`,
  `granularity`, `thinking` (`{state, value?, source?, request?}`). For new
  runs a `fixed` selection has both `source` (`runtime|environment|skill`)
  and `request`: the verbatim runtime wording, the published candidate
  setting, or `(default profile)` respectively. The thinking source can differ
  from the model source. A recorded v2 run can lack these two nested fields;
  the checker validates them when present. An `environment` selection's
  `observed_state` lives in its resolution record.
- `dispatch_plan`: `route` and the planned selection arguments (`args`), the
  same one-of shape as `actual_selection_args`; optionally `agent` (a name)
  and, on Pi, `agent_scope` (`user|project|both`).
- `agent`, `agent_scope`: the agent the call is approved to name, and on Pi
  the scope it is approved to pass. A `dispatch_plan` without `agent` approves
  the run's default agent (`general-purpose` unless the contract record's
  `default_agent` names another); one without `agent_scope` approves no scope, so a Pi call
  that carries `agentScope` is refused against it, and a Claude Code call
  (which has none) is refused against a plan that records one. A
  `delegation`'s optional `agent` is the agent its call actually named, read
  as the run's default agent when absent; `audit` compares it with the plan's.
  A run recorded without these fields reads as `general-purpose` throughout.
- `agent` record (`policy.jsonl`), one per agent name and scope the plan uses
  other than `general-purpose` (the run's default agent included, when it is
  another), the last of the same name and scope winning:
  `key`, `name`, `scope` (the requested scope; `null` where none was passed or
  the harness has none), `effective_scope`, `project_trusted`, `source`
  (`user|project|built-in|plugin`), `file`, `tools`, `disallowedTools`,
  `model`, `description`, `state` (`found|not-found|tools-unknown`), `grounds`
  (the evidence it was written from). Every field is present; one the host did
  not publish is `null`, and `description` is `null` for both harnesses.
  `tools: null` is every tool inherited, `tools: []` no tool, otherwise the
  declared entries as written. `model` is the declared list or `null`.
  `not-found` has `null` in each of `effective_scope`,
  `project_trusted`, `source`, `file`, `tools`, `disallowedTools`, `model` and
  `description`. `tools-unknown` carries `null` `tools` and `disallowedTools`,
  where `null` means "not published", not "inherits everything". A `user` or
  `project` source names its `file`; `built-in` has none. `validate` and
  `audit` check these values; a plan that uses the agent needs the record, and
  `general-purpose` needs none unless a record exists, in which case it is
  checked the same way (a user's own `general-purpose.md` is not the built-in).
- `actual_selection_args`: what the call actually carried — `model` only,
  `effort` only, or a published fixed resolution reference (`resolution_ref`
  only: the host's reference, not the resolutions.jsonl key). Never back-filled from a planned value. `model` and `effort` are
  never sent together. Fixed thinking of source `runtime` or `skill` requires
  a `resolution_ref` in both `dispatch_plan.args` and `actual_selection_args`.
- `deadline`: seconds, a whole number from 1 to 2147483. A turn's is its
  approved deadline; a delegation's is what the call actually carried: the
  call's `timeout` on Pi, the turn watchdog's `--deadline` on Claude Code, the
  timeout `judge_gate.js issue` prints for a judge. Every turn and delegation
  carries it. A turn's first attempt carries the turn's deadline, and every
  re-run carries the previous attempt's.
- `effort_source`: `step-model` / `step-effort` / `workflow-effort` /
  `inferred-effort` / `policy-effort` / `inherited`. Model provenance lives in
  `selection`; no `planned_override` / `actual_override` carries effort or a
  planned model.
- `budget_refs`: `recovery_owner`, `decision_owner`, `restart_owner`. An
  initial turn owns all three itself. A dynamic turn's first two are its
  existing originating turn; its `restart_owner` is the dynamic turn itself.
  A restart aggregates under the original `restart_owner`; in a ledger an
  earlier build wrote, a rebind keeps all three from the origin turn and
  insertions and cycles are counted at the first appearance along `rebinds`
  (§7). Judges create none of these caps.
- `rebinds` and `amendment_ref` are null in a run this build writes; in a
  ledger an earlier build wrote they carry a rebind's previous turn key and
  the amendment that approved a replacement (§7). The loop relations
  `parent` / `inherits` never carry amendment lineage.
- `reported_model` / `reported_thinking` are the child's report; undisclosed
  or missing reads `null` (`unknown`). `audit` compares a supported thinking
  level string or a `fixed` report object with the approved fixed level. A
  contradiction requires the associated attempt to be `blocked` with no later
  attempt on that turn key. This compares recorded values, not the physical
  model. `reported_status` never carries `stale-plan` — that value exists
  only in `effective_status`.
- A delegation record is appended from the call's outcome or the host's
  evidence. `owner_kind` is `turn` or `restart-judge`; a judge's `owner` is
  the identifier derived from the existing attempt stem and creates no turn,
  attempt or cap. No call → no delegation, no attempt: a pre-launch refusal
  is prose in the run index. A call that never started still appends its
  delegation record with the actual call evidence; `call_ref` names the start
  state and its classification grounds.
- `call_ref` of a call that started on Pi contains exactly one `run=<id>`
  token, `<id>` being the run id the host reported for that call; any other
  characters in it are ignored by whoever reads it. A `call_ref` with no
  `run=` token, or with two or more, cannot be matched to a call. A call that
  never started carries its start state and classification grounds and no
  `run=` token. Claude Code's `call_ref` is a reference to the call or its
  transcript and keeps its own form. `audit` does not inspect `call_ref`: the
  ledger holds no host record to compare it with, so a missing `run=` is
  found only by an observer reading the host's own record.

## 6. Host result → run control

At the launch entry, the approved resolution is pinned — the approved resolution
reference, or arguments fixing the same effective model and thinking, are what
the call carries — and the host verifies, before the first model request, that
the current policy still matches the approved result. A settings revision that
changed while the effective result stays semantically the same needs no
re-approval; only the data proves it. A pre-launch re-read alone does not beat
the gap between check and call: pinning to the approved result or an atomic
entry check is what does, and a revision written into JSON is not by itself a
guarantee.

For ordinary turns and their recovery, decision and re-run turns. The
restart-judge has its own rules below — it owns no turn or attempt.

| observed result | records / run behavior | retry budget |
|---|---|---|
| native `unavailable`, invalidity or an absent observation route before any call | no delegation, no attempt; the host's reason in prose. Run `blocked`; a question is presented only when a concrete human choice is required | none consumed. No detour, no retry |
| called, then refused at the host call boundary, never started | delegation + attempt, `effective_status: blocked`. The refusal and not-started evidence saved; run stops | none. Not fed to the existing not-started direct re-run |
| called, resolution changed, never started | delegation + attempt, `reported_status: null`, `effective_status: stale-plan`. The run stops; its plan is made again in a new run that waits for the required approval (§7) | call number recorded; restart / recovery / decision budgets not consumed. Re-sending the same plan without approval is forbidden |
| transient launch failure, not-started confirmed | delegation + attempt, `effective_status: aborted`. Existing not-started direct re-run rules only | the existing once-per-turn-key restart budget. No plan or model change |
| start state unknown, or timeout / drop after start | delegation + attempt, `effective_status: aborted`. Existing stop observation and judge | existing budgets, only where the existing gate allows |
| started; reported model/thinking contradicts the approved result | actual report and child `reported_status` kept, `effective_status: blocked`. Run stops; existing stop means handle the remainder. Side effects are not undone | no automatic re-run, no recovery. Reported as a contract violation for investigation |
| started; a steer the host accepted was sent to the attempt, and it reports `ok`, `failed` or `needs-decision` | actual report and child `reported_status` kept, `effective_status: needs-human`. Run stops; the deliverable's recorded progress is the human's input. A reported `blocked` or `needs-human` stays as reported | no automatic re-run, no recovery, no decision insertion. The steer is recorded in index prose only; the ledger carries no field for it |
| started, consistent with the resolution, or only undisclosed-from-the-start range unobserved | the child's ordinary status classification | existing rules |

`stale-plan` is run-control vocabulary only — never offered to a child, never
counted as a task failure. The run stops and its plan is made again (§7):
the new run's table shows the user the resolution that changed and waits for
approval; `--auto` never approves a new resolution on its own, and the plan
made again is not one of the plans `--auto` counts. A run that cannot
continue unattended ends `needs-human` showing what needs approval. Evidence of a value declared pinned before launch that comes back
missing is not re-read as "undisclosed from the start" — the contract cannot
be confirmed, so the run stops. When the host cannot prove not-started, the
run does not re-inject on a zero-effect guess.

**Restart-judge rules.** Before `issue`: if native availability, model and
thinking resolution, approval or launch preparation cannot be completed, do not issue — stop.
Policy or capability shortfall is `blocked`; a concrete human decision wait is
`needs-human`. After `issue`: the actual call is tracked by its delegation
record (`owner_kind: restart-judge`) and prose in the existing judge record;
no turn or attempt is created. A policy denial, or a violation of the approved
model or constraints, after issue is `blocked`. A resolution gone stale, a
transient not-started, a timeout or an unreadable outcome make the judge
unsuccessful: stop `needs-human` under the existing contract — never a
stale-plan replan, never a not-started direct re-run. The judge is never
re-issued, its record never deleted or reused, no restart budget is grown,
and the origin turn is not re-injected without the judge's ALLOW. A setting
re-read after issue never re-resolves or re-approves. The judge's own reply
still passes the existing deadline, record, citation and end-marker checks;
the 900-second issue deadline and one-judge-per-attempt apply independently
of any host-side stale prevention.

**The step-design child.** The delegation that decides a plan's steps, in
the situations `SKILL.md` Step design names (`--plan` among them; without it
the input's list is taken as written), is planning, not a turn: no `turn`, `delegation` or
`attempt` record, no approval in front of it, and `validate`, `audit` and
`dispatch-check` do not see it. Its record is the `step-design:` line
`scripts/step_design.js` prints, copied into index prose, and the files it
writes (`step-design-<n>.json`, `step-design-<n>-reply.md`). Its model is
effort `ultra` (policy), resolved before the launch as a turn's is; a
resolution that is not `exact` needs the user's approval first, `--auto`
included. Its agent is the bundled read-only `orchestrator-step-design`, never
`general-purpose`. It is launched at most twice per run directory. The helper
takes a reply only after reading, from the child's own record, that it held
read tools alone, and launches the child again only after the first reply
was read and passed that check. That its model and deadline were the ones
recorded is not checked by code.

## 7. Making a plan again; ledgers an earlier build wrote

A run holds one plan. When an answer to a decision changes the remaining
steps, or a turn is left `stale-plan` (§6), the plan is neither amended nor
rebound inside the run: `plan-change` (§8) marks the run, which then
delegates nothing more, and the next plan is made in a new run directory whose
index prose names the marked run on `continues:` (`SKILL.md` Execution 7.4).
Its todolist is the remaining-steps file `plan-change` writes; its ledger,
source table and approval are its own, as a follow-up run's are. Nothing is
appended to the marked run's ledger, and none of its turns is rebound or
replaced. The new plan's approval is `auto-invocation` only where
`plan-change` answered `auto=yes` and §4 lets the plan ride `--auto`;
otherwise it is `user-plan`. A `stale-plan` cause is always `auto=no`. A
successor plan that is not approved launches nothing, and re-planning never
lifts a refusal at the call boundary — that stops the run. Started or
start-unknown work is never re-read as unstarted.

**Ledgers an earlier build wrote.** An earlier build changed a run's plan
inside the run. An `amendment` record replaced the complete unexecuted tail
under a new plan: `replaces` naming the old plan, `after_turn` the last
executed boundary, `cause` `todolist` / `model-resolution` / `policy` /
`user-revision`, `source_file` and `source_sha256` for the tail it came from,
`supersedes` the replaced turns in order and `replacements` the ordered
`{key, amendment_item}` objects, each replacement turn carrying
`amendment_ref` and the same `amendment_item`. A one-to-one model/route rebind
carried `rebinds: <previous key>` on the new turn, keeping its kind, mode,
role, `step`, loop relations (`parent` / `inherits`), agent and scope, and
the charging identity of the first-appearance turn found by walking `rebinds`
back. A run this build writes holds none of these: no `amendment` record,
`rebinds` and `amendment_ref` null, no `amendment_item`, one plan.

Reading such a ledger, the helper checks each record's shape (§8) and no longer
how the amendments and rebinds relate: it does not check that `supersedes`
names the unexecuted turns of the replaced plan, that a replacement turn
carries its amendment, that no attempt runs a superseded turn, that a rebind
chain is acyclic and keeps what it kept, that a `todolist` amendment's plan
approval is fresh, or that a replacement turn's `step` equals its
`amendment_item`, and `dispatch-check` does not refuse a superseded turn. It
still reads `supersedes`: `remaining-steps`, `end-report` and the plan table
leave a superseded turn out of the steps, and the agent check skips it. Amendment lineage and loop
lineage stay separate fields there too: `parent` / `inherits` never carry an
amendment key.

## 8. What the helper checks — and what it cannot

`scripts/delegation_plan.js` reads only the data named above; `audit` also
reads the run directory's `<plan>-task-sources.json` files, read-only, when
present. `end-report`, `auto-budget` and `plan-change` (below) also read the
source tables, the index prose's `auto:` and `continues:` lines and
`plan-change.json` marks. `plan-table`
(`--file <run>/index.md`, with `--auto` for a plan that rides `--auto`) reads beyond that too: it draws the initial plan's
table from the ledger, the source table, the saved `next-steps.json` and the
prose lines `taskflow-pj:` and `groups:`, and the other run directories beside
the run (below); it needs no approval record, writes
`<plan id>-table.md` and prints the same text. Its eleventh column, `Split
reason`, shows each item's boundary reason from the source table, and
`Mode / Role` adds a turn's `mode_source` in brackets. Drawn without
`--auto`, a table it writes new also gets the presented mark
`<plan id>-presented`; drawn without `--auto` where a table with the same
bytes but no mark exists (one drawn with `--auto`), it refuses (exit 1), so a
table drawn with `--auto` is never marked presented afterwards. It refuses (exit 1) a turn record missing a field the
table needs, a source item that neither is interactive nor owns a turn, a
planned turn in no item or in two, a `taskflow-pj:` or `groups:` line that
names a planned turn 0 or two or more times, and a turn that names an agent
other than `general-purpose` for which `policy.jsonl` has no `agent` record or a
malformed one. It draws a not-found, write-incapable or (on a Claude Code run)
delegating agent into the table instead of refusing it; with `--auto` it also
prints one `VIOLATION auto-stop:
<text>` line per turn whose `Agent` cell says `not found`, `cannot write
deliverable` or `can delegate` and per declared-model `WARNING`, and exits 1 (table written and
printed first; no such line, exit 0). It checks that the data names
each turn once, not that the mode or the model was well chosen. A route-parent turn's row has `— / —` for mode and role, `—` in
the agent, effort, model and thinking cells, and `parent / —` under
`Route / Deadline`. It refuses an item with no mode that lists a turn on a
native route, and an item with a mode that only route-parent turns carry.

Below the table `plan-table` prints `Source:`, `Same todolist:`,
`Agents:` and `Ignored metadata:`, and last, when the source table records `from`
(steps the step-design child wrote as `steps.md`), a `Steps:` block with the
block common to every step, when the table has one, and every step in full,
or, when it records a block common to every step but no `from` (a document's),
`Common to every step:` and that block. `Source:` then adds the document the steps were written from and
its numbered-line count, and `Ignored metadata:` lists the document's
`(model:)`, `(thinking:)`, `(pj:)`, `(agent:)`, `(workflow-step:)` and auto-*
marks that no step carries (all of them, when the document is a deliverable of
the run `continues:` names). `Same todolist:` names, as absolute
forward-slash paths sorted and joined by `, `, the other directories under the
run directory's parent that were approved for the same todolist, or `none`. A
directory counts when its `index.md` is a v2 ledger, the source table of its
initial plan (`<plan id>-task-sources.json`) has the same todolist hash as
this plan's source table (`source.from.sha256`, the hash of the document a
`steps.md` was written from, when the table records `from`; otherwise
`source.sha256`), and its `approvals.jsonl` holds an `approval` record
whose `key` is that table's `approvalRef`. The run itself, a plan nobody
approved or that was discarded, a directory with no source table or no readable
ledger, and a table of another hash do not count. The hash is of the
todolist's text, so the same work in other words is not seen, nor is the same
Next Steps entered once as a named task file and once as the session's task
(the two hashes differ), nor is a run
under another workspace's run directories, nor whether a counted run is still
going. The line follows the other runs' state, so drawing a table again in the
same run directory after another run was approved no longer finds the same
bytes and is a refusal: draw a changed plan in a new run directory.

While the index holds no `delegation` record, `dispatch-check` makes the same
comparison for the initial plan, and each counted run that is not on the
`Same todolist:` line of `<plan id>-table.md` is a `VIOLATION same-todolist:
<run directory>` and an exit 1. The table is not counted when the plan's
approval is an `auto-invocation`, when `--approvals` is not given, or when the
approval is not found there, and then every counted run is a violation. A run
with no source table for its initial plan, or an index with a `delegation`
record, is not compared. `--file` may be `index.md` or `ledger.jsonl`; the run
directory is the file's directory. `validate`
checks block structure, v2-only vocabulary, exact field sets (unlisted keys
rejected), reference integrity, kind/lineage rules, budget ownership and
approval bindings. It also checks the route-parent rules of §5: a route-parent
turn is a planned turn with
null mode, effort, effort source, selection and deadline, and a turn on a
native route has a mode; no delegation names a route-parent turn, its
attempts carry no delegation and no reported status, and no inserted turn
originates from it. It reads a `kind: close` turn an earlier build wrote as a
turn (§5), and the amendments and rebinds of such a ledger as §7 says. `audit`
adds the delegation/attempt conversion rules of §6, the report-contradiction
stop, stale-plan handling, budget non-double-count and the `step` checks (a
planned turn against the source table; a dynamic turn
against its originating turn); `dispatch-check` runs the same `step` checks for the
turn it is checking. `validate` and `audit` also check every `agent` record's
values, and that each unsuperseded turn's approved agent has its record, is
found, and can write the turn's deliverable (a tool list with no write tool or
shell cannot; the names counted as writing are `write`, `edit`, `multiedit`,
`notebookedit`, `bash` and `powershell`, any case, a specifier after `(`
ignored, `*` meaning all), and, on a Claude Code run, shows `Agent` withheld:
`disallowedTools` holds `Agent` whole, or `tools` is a list with none of
`Agent`, `Task` and `*` (a missing record, `tools: null` and `tools-unknown`
show no exclusion). The run's default agent is the contract record's
`default_agent`, else `general-purpose`, wherever these checks name a turn's
agent. From the ledger alone they check the inserted turns
of §2.2. `validate` and `audit` run with the run's three evidence files: a rule whose evidence file is not
provided is a violation naming the missing file, never a silent skip.
`dispatch-check` checks one planned call against the approved resolution. It
reads the call from the saved `assemble_turn.js` output
(`--turn <key> --call <file>`) and derives the route and the binding from it
(Pi: `expectedResolution` as `resolution_ref`; Claude Code: `model`), so it
checks the arguments that are about to be sent. It checks binding shape and
model / resolution agreement and route availability. It also compares the
call's agent (Pi: `agent` and `agentScope`; Claude Code: `subagent_type`)
with the turn's `dispatch_plan.agent` and `agent_scope` (§5); a well-formed
call naming another agent or scope is a refusal (exit 1), not a usage error.
With `--policy` it also refuses a turn whose approved agent has no record, was
not found or cannot write the deliverable (for a call of the Claude Code shape,
also one that can start a subagent, whether or not the contract record has
`default_agent`), and from the ledger alone an
inserted turn that breaks the agent rule of §2.2. For fixed runtime or
skill thinking, it requires a resolution ref both in the plan and the saved
call; `audit` also checks the recorded actual arguments. It refuses a turn of
a run directory that holds `plan-change.json`, a `kind: close` turn, a turn
sitting on a stale-plan or blocked attempt, refuses a turn whose own `step`
fails the `step` checks above, and
refuses a `decision-turn` whose `<key>-remaining.md` is not in the run
directory. A Pi call's `contextMode` and `handoff` come together or not at all
(otherwise a usage error); a `handoff` is refused on any turn but a
`decision-rerun`, and when it is not the generator's sentence naming a regular
file in the run directory (`SKILL.md`, Child records). It refuses a route-parent turn outright: nothing dispatches it.
While the index holds no `delegation` record and `--file` is an `index.md`
whose prose `continues:` names a run directory holding `plan-change.json`
with `granted: false`, the plan's approval must be `user-plan`: any other
kind, an approval not found, or no `--approvals`, is a `VIOLATION` and exit
1. A `continues:` line there that names no existing directory, or a mark
that is not a `plan-change` record, is a refusal. `dispatch-check` runs
immediately before every attempt's native call. It also compares the call's
deadline with the turn's (`deadline` above): the first attempt must carry the
approved one, a re-run at least the previous attempt's. A Claude Code call has no deadline field, so the
caller passes the watchdog's deadline as `--deadline`; on Pi the call's `timeout`
is the deadline, and a `--deadline` that disagrees with it is refused. `validate`
and `audit` check the field's presence and shape, and the first-attempt and
re-run comparisons.

`plan-state --file <run>/index.md [--input <file>]` answers whether the run
holds a plan that waits presented: `OK plan-state state=presented run=<dir>`,
`state=edited` when only its `steps.md` changed since it was drawn, or
`OK plan-state state=none reason=<reason>` — not the initial plan alone, no
presented mark, started (an execution mark or a `delegation` record),
approved (`approvals.jsonl` holds the plan's `approval_ref`), no source
table, another input than `--input` (the source table's `file` or
`from.file`), or a document whose hash changed. It does not read the launch
settings: comparing them is the caller's. `start-run --file
<run>/index.md --approval user-plan|auto-invocation` checks the source
table's hashes against the files (a changed document or `steps.md` is a
refusal), requires the presented mark for `user-plan` and its absence for
`auto-invocation`, and creates the execution mark `<plan id>-started`
exclusively, holding that approval kind, printing `OK start-run plan=<id>
approval=<kind>`; a second start is a refusal. On the first dispatch (no
`delegation` record) `dispatch-check` reads that mark: no mark, one it cannot
read, or one holding no kind `start-run` writes is a refusal; a kind other
than that of the plan's approval record, no such record, or no
`--approvals` is a `VIOLATION`. `plan-compare --file <new>/index.md
--previous <old>/index.md` compares two runs' initial plans apart from the
text of their steps and their plan ids — the turn count, every field of each
pair of turn records but `plan` and a `step` held as text (role,
`mode_source`, `selection` with its thinking and resolution reference,
`dispatch_plan` with its agent and scope, `deadline` and the rest), and the
`groups:` line — printing `OK plan-compare turns=<n>`, or one `VIOLATION`
line per difference, then `FAILED <n> difference(s)`, and exit 1.

`dispatch-check` also reads the saved call's prompt (Pi: `task`; Claude
Code: `prompt`) against the turn's plan's source table, when that table can
be read: the table's block common to every step must be a paragraph of it,
and a turn whose mode is `plan`, `survey` or `execute` (auto-* included)
must carry exactly one paragraph beginning `Approval in this run:`, the one
the item listing the turn (or its originating turn) and the plan's approval
call for (`references/turn-assembly.md`). An item a model wrote calls for the
model sentence; a table with `source.from` under an `auto-invocation`
approval calls for the sentence that says nobody read the steps; any other
for the user-approved one. With `source.from` and no approval record for
the plan it is a violation; with no item listing the turn the sentence is
not checked. It refuses a turn whose `mode_source` is `step` when the mode
is named neither in the item's text nor in `request.md`, which `audit`
checks too.

`end-report --file <run>/index.md` reports the run's state from its ledger
(`SKILL.md` Execution 9). A step is a planned turn no amendment superseded;
its records are the `turn` and human `decision` records whose key is the
step's own, or the step's with trailing letters, and a `kind: close` turn is
none. A step is done when its last record in ledger order is a human
`decision`, or a turn whose last attempt's `effective_status` is `ok`; a turn
with no attempt is not done. It prints, for each item of each plan's source
table (an item one of whose turns an amendment superseded left out), one row
per turn the item lists — `Item`, `Step` (the item's first line), `Turn`,
`Record` (the step's last record), `Status` (that turn's last effective
status, `human decision`, `no attempt` or `not in the ledger`) and
`Deliverable` (that attempt's file, or the decision record's) — and an
interactive item as one `not run` row; then `OK end-report
state=<ended|stopped> items=<n> done=<m>`, `items` counting the items that
list a turn and `done` those whose turns are all done. `ended` means every
step is done and the run directory holds no `plan-change.json`; otherwise
`stopped`, and both are exit 0. A ledger with no plan, or a source table that
is missing, unreadable or has an item without text or turns, is exit 1; a
`--file` that is not the run's `index.md` is exit 64. It does not judge
whether an `ok` turn did what its item asked.

`auto-budget --file <run>/index.md` prints `OK auto-budget limit=<N>
used=<u>`: when the index prose's `continues:` names a run directory holding
`plan-change.json`, that mark's `limit`, and its `used` plus one when it was
`granted`; otherwise the run's own `auto:` line gives the limit (no line or
`none` is 0, `--auto` is 2, `--auto=<n>` is n) and `used` is 0. Two `auto:`
lines, an `auto:` value of another form, a `continues:` line that names no
existing directory (an empty one included), or a mark that is not a
`plan-change` record is exit 1.

`plan-change --file <run>/index.md --cause <key>` marks that the run's plan
changes at the ledger's last record. `<key>` is a human `decision` record
(`human-decision`), a `decision-turn` whose last attempt ended `ok`
(`llm-decision`), or a turn whose last attempt is `stale-plan` (`stale-plan`),
and the ledger's last `turn`, `delegation`, `attempt` or `decision` record is
that decision record or that turn's last attempt. It writes
`<key>-remaining.md` — the items `remaining-steps` lists (`SKILL.md`
Execution 7.1), `<key>`'s own item always among them — and
`plan-change.json` (§5), whose `granted` is true when the cause is not
`stale-plan` and the count `auto-budget` reads has room; and prints `OK
plan-change cause=<key> auto=<yes|no> limit=<N> used=<u> remaining=<path>`.
The same call again finds the same bytes, writes nothing and adds
` unchanged`. It refuses (exit 1, nothing written) a key of another kind,
work recorded after the key, a mark of another plan change, an `auto:` or
`continues:` line `auto-budget` refuses, and a plan with no step left; a key that is not a turn
key is exit 64. It does not judge whether the answer changes the remaining
steps, and it cannot tell that the `auto:` line copies the invocation.

Exit codes of `remaining-steps`, `plan-table`, `dispatch-check`, `end-report`, `auto-budget`, `plan-change`,
`plan-state`, `start-run`, `plan-compare`, `task_sources.js`, `assemble_turn.js` and
`step_design.js`: `64` means nothing was published — the command line, or a
file written for this call (request, input, call, and for `task_sources.js` a
`steps.md` or `split-reasons.md` it refuses), is missing, unreadable, not
JSON or has wrong fields — and the caller corrects what it wrote and runs
again, while a refused `steps.md` or `split-reasons.md` goes back to the
step-design child, or to the user who edited the `steps.md`
(`references/turn-assembly.md`); `1` means the helper read run state (ledger, evidence,
source table, source document, a mark) or the approved text it was given and
refused (`assemble_turn.js` refuses a bare project tag in a task), or a
publish failed, and the run stops (a `dispatch-check` exit 1 whose every
`VIOLATION` line is a `VIOLATION same-todolist:` line stops as `needs-human`,
naming that run; any other exit 1 of `dispatch-check`, one with another
`VIOLATION` line included, is `blocked`); `70` is a defect and the run stops.
`end-report` exits 0 in both states; its exit 1 means the run cannot be read
as ended.
`step_design.js` exit 1 on a reply whose message starts `not taken, launch
again` launches the child once more, and one starting `not taken, stop
needs-human` stops the run `needs-human`; any other exit 1 of
`step_design.js` stops it `blocked` (`SKILL.md`, Step design).
`task_sources.js`, `remaining-steps`, `plan-change` and `plan-table` never overwrite a file they
wrote: run again with unchanged state they find the same bytes and report OK;
any other existing file is a refusal. Existing content of a ledger, source
table, evidence file, mark or source document is never changed by hand; the
parent only appends the records this contract asks for.

It proves the integrity of the data it is given. It does not prove: that a
policy record reflects the host's real policy; that an approval event
happened or was made by the user; that a host launched what the records say;
that a shell call did not bypass the helper; that the ledger was not edited
after approval. An `auto-invocation` whose `event_ref` has no `--auto` is a
violation, which catches an honest mislabel only: a string containing it
passes, and so does a self-written `user-plan`. Those grounds live in the host's
launch entry and the user's event, not in this validator. The helper cannot
tell a recorded run from a new run that wrongly writes the old vocabulary,
because both carry `mo-delegation-v2`: such a run passes. Writing only the current vocabulary is the
orchestrator's obligation, not something the helper enforces.
