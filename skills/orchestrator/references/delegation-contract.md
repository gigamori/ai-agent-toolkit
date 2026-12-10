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
Thinking follows the same binding through recovery, decision, retry and
rebind as its model; any resolution made anew applies these same rules.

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
  the run stops before any delegation, as `needs-human`.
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
`(thinking:)`, `(pj:)` and auto-*: a model tail carries one only from an
unchanged one-to-one item, and a document an earlier run produced does not
request one (`SKILL.md`, Follow-up runs).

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
  change to the steps themselves (merging, splitting, rewording, dropping or
  reordering them) never rides the same message: it is written as the new run
  directory's `steps.md`, shown in full by the table's `Steps:` block, and the
  plan waits for the user's next message. A discarded version has no
  approval record.
  The helper does not compare the two versions, and it cannot tell that the
  message was an approval (§8). `--auto` and the waits of an amendment, a
  stale plan and the amendment cap are not covered.
- `auto-invocation` — the user's actual `--auto` invocation instruction; its
  `event_ref` quotes that text, `--auto` included.
  Legal only when every resolution the plan uses is `exact`: the
  model resolution qualifies as exact and any runtime thinking is an exact
  level token, with no semantic interpretation. A non-exact match on either
  axis makes the combined resolution non-exact. A mechanical or unique resolution is
  not a user approval; neither is an LLM-written `approved: true`. Under
  `--auto`, a resolution derived from natural language, an abbreviation, an
  alias, a prefix, or a series still requires an explicit approval of scope
  and target; a non-interactive run stops before starting, as `needs-human`,
  showing the resolution and the concrete approval request.
- `derived` — an insertion, a re-execution, or the amendment a decision turn's
  or a close's tail makes (§7), derived from an already-approved plan or
  contingency policy. Carries the parent approval reference — for such an
  amendment, the approval of the plan it replaces. For a dynamic
  insertion — a dynamic turn whose `amendment_ref` is null — the record
  carries `contingency_ref` naming the plan's approved contingency policy, the insertion's kind must be in that
  policy's `allowed_kinds`, the parent chain must reach a plan approval
  without a cycle, and the insertion's delegations carry this derived
  approval as their `approval_ref`. A plan with a null
  `contingency_policy_ref` allows no insertion at all.

A plan's approval covers its close turn and its route-parent steps (§5) as it
covers its other turns; the close an amendment appends rides that amendment's
plan approval.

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
  `caps`).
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

Two more append-only JSONL files beside `index.md` are the parent's own
record, written only by a helper and never by hand. `validate` and `audit`
never read them, and no `*_ref` field names them:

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
- `close-dispositions.jsonl` — one `disposition` line per open point of a
  close's report the parent disposed of, appended by `delegation_plan.js
  dispose` (§8): `record`, `close` (the close's key), `open` (the point's id),
  `by` (`parent` or `user`) and `ref` (for `parent`, the line number of the
  `direct-actions.jsonl` line that did it; for `user`, the key of a human
  `decision` record of the run, the close's answer or an earlier ruling that
  already settles the point).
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
A follow-up run (`SKILL.md`, Follow-up runs) has a ledger of its own with
its own `r0` and approval; nothing is appended to an earlier run's ledger,
and the prose line `continues: <earlier run directory>` is the only link.

| record | fields besides `record` |
|---|---|
| `contract` | `version` = `mo-delegation-v2`; must be the block's first line; `default_agent` optional: the agent a turn runs as when its `dispatch_plan` names none (absent: `general-purpose`) |
| `plan` | `id`, `replaces`, `after_turn`, `approval_ref`, `contingency_policy_ref` |
| `turn` | `key`, `plan`, `kind`, `step`, `parent`, `inherits`, `inputs`, `mode`, `effort`, `effort_source`, `budget_refs`, `rebinds`, `amendment_ref`, `selection`, `dispatch_plan`, `deadline`; `role` optional; `amendment_item` required when `amendment_ref` is non-null |
| `delegation` | `id`, `owner`, `owner_kind`, `plan`, `approval_ref`, `resolution_ref`, `policy_ref`, `route`, `actual_selection_args`, `call_ref`, `reported_model`, `reported_thinking`, `deadline`; `agent` optional |
| `attempt` | `turn`, `attempt`, `delegation_id` (null for a route-parent turn), `reported_status`, `effective_status`, `file` |
| `decision` | `key`, `parent`, `decider`, `file` — human adjudication only, as before |
| `amendment` | `key`, `plan`, `replaces`, `after_turn`, `parent`, `cause`, `source_file`, `source_sha256`, `supersedes`, `replacements` |

- `step`: for a planned turn, the number of its source item (an integer),
  never the item's text, which stays in the plan's `<plan>-task-sources.json`.
  `amend-todolist` writes it. `audit` compares it with that table when the
  table sits beside the ledger: the turn must be listed under exactly that
  item. An interactive item (mode `ask`, `discuss`, `brainstorm`, `organize` or
  `explain`) is a source-table row with an empty `turns` list and has no turn;
  `remaining-steps` lists it as unexecuted and the plan table shows it as `not
  run`. `dispatch-check` makes the same comparisons for the turn it is about
  to send, and for that turn only. For a replacement turn of a `todolist` amendment, an integer `step`
  must also equal its `amendment_item`. The `step` of a dynamic turn
  (`recovery-debug`, `recovery-reexecute`, `decision-turn`, `decision-rerun`)
  is the `step` of its originating turn (its key without the suffix letters),
  copied, never retyped from the todolist; `audit` compares an integer one with
  it. A string `step` is not checked, nor is a rebind turn's.
- Close turn (`kind: close`). Every plan ends with exactly one: no planned
  turn of the plan comes after it in the ledger (dynamic turns inserted while
  the run goes on may). A helper writes it, never the parent: `append-close`
  (§8) appends the initial plan's close after `task_sources.js` and before
  `plan-table`, and `amend-todolist` appends the new plan's close after its
  replacement turns. The parent supplies only the binding — `selection`,
  `dispatch_plan` on `native-subagent` with no `agent`, and `deadline` —
  resolved for effort `pro` like any turn's; its `resolution_ref` names a
  resolution record whose `turn` is the close's key, appended before the close
  is validated or dispatched. The helper sets the rest: `key` the number after
  the highest numbered turn key in the ledger (replacement turns included),
  `step`, `parent`, `inherits`, `rebinds` and `amendment_ref` null, no `role`
  and no `amendment_item`, `mode` `review-process`, `effort` `pro`,
  `effort_source` `policy-effort`, its own key in all three `budget_refs`, and
  `inputs` the keys of the planned turns recorded before it that no amendment
  superseded, route-parent steps included. It is no row of the source table,
  is named on no `taskflow-pj:` or `groups:` line, and runs as the run's
  default agent. An amendment supersedes the close of the plan it replaces
  while that close is unexecuted, and the new plan gets a close of its own; a
  close is never rebound. Its Task line is the fixed one `assemble_turn.js`
  writes, and its deliverable is the run's final report: it begins with a
  `## Items` and a `## Open` section in the form `close-check` reads (§8),
  each item of the run's plans `done`, `open` or `not-run` (an item of the
  first plan by its number, an item of an amended plan as `<plan>.<number>`,
  an item an amendment superseded left out because its tail restates it), and
  each open point with its id and its kind (`[item <item id>]`, `[handed <turn
  key>]`, `[undecided]`). Its `inputs` are the planned turns, fixed when it is
  appended; the paths in its prompt are those `SKILL.md` Execution step 9
  lists, a wider set. It writes one more file only where an `[item <item id>]` point is
  work a turn can do in an autonomous mode: its tail, at its deliverable's
  path with the final `.md` replaced by `-tail.md`, in a decision turn's tail
  form, which an amendment applies (§7). Its gist ends with `close:
  open=<n>; tail=<written|none>`. It runs only after
  every planned turn of its plan has run: a run that stopped (`blocked`,
  `needs-human`) does not go on to its close, and the close is never a way to
  continue a stopped run. Once the close has ended `ok`, that one report is
  what the parent reads, not the turns' deliverables; the evidence paths in
  it are citations, not files to open. The user's answer on its `[undecided]`
  points is a human `decision` record whose `parent` is the close; an answer
  that asks for an autonomous mode's work carries it as that record's
  `## Amended todolist tail` (§7). The run
  has ended only when `end-check` (§8) passes: every open point of the report
  of the last plan's close has exactly one disposition.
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
  A rebind keeps all three from the origin turn. Insertions and cycles are
  counted by this identity at the first appearance along `rebinds`, never by
  replacement-record count; a restart aggregates under the original
  `restart_owner`. Judges create none of these caps.
- `rebinds`: the immediately previous turn key of a one-to-one rebind; null
  otherwise. `amendment_ref` is the amendment key that approved the
  replacement; null on a first appearance. The loop relations `parent` /
  `inherits` never carry amendment lineage.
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
| called, resolution changed, never started | delegation + attempt, `reported_status: null`, `effective_status: stale-plan`. Back to replanning / the required approval; the unexecuted tail is replaced | call number recorded; restart / recovery / decision budgets not consumed. Re-sending the same plan without approval is forbidden |
| transient launch failure, not-started confirmed | delegation + attempt, `effective_status: aborted`. Existing not-started direct re-run rules only | the existing once-per-turn-key restart budget. No plan or model change |
| start state unknown, or timeout / drop after start | delegation + attempt, `effective_status: aborted`. Existing stop observation and judge | existing budgets, only where the existing gate allows |
| started; reported model/thinking contradicts the approved result | actual report and child `reported_status` kept, `effective_status: blocked`. Run stops; existing stop means handle the remainder. Side effects are not undone | no automatic re-run, no recovery. Reported as a contract violation for investigation |
| started; a steer the host accepted was sent to the attempt, and it reports `ok`, `failed` or `needs-decision` | actual report and child `reported_status` kept, `effective_status: needs-human`. Run stops; the deliverable's recorded progress is the human's input. A reported `blocked` or `needs-human` stays as reported | no automatic re-run, no recovery, no decision insertion. The steer is recorded in index prose only; the ledger carries no field for it |
| started, consistent with the resolution, or only undisclosed-from-the-start range unobserved | the child's ordinary status classification | existing rules |

`stale-plan` is run-control vocabulary only — never offered to a child, never
counted as a task failure. The run stops at an approval wait that shows the
user the difference; `--auto` never approves a new resolution on its own. A
run that cannot continue unattended ends `needs-human` showing what needs
approval. Evidence of a value declared pinned before launch that comes back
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

## 7. Rebinding and amendment

An amendment replaces the complete unexecuted tail under a new plan:
`replaces` naming the old plan, `after_turn` the last
executed boundary. `cause` is `todolist` / `model-resolution` / `policy` /
`user-revision`. A `todolist` amendment's source is a human `decision`
record's `## Amended todolist tail` section, a decision turn's tail file, or
a close's tail file (§5);
`source_file` names that record or file, and `source_sha256` hashes that
section or the whole file. Only unstarted turns rebind; when a turn has any call at
all, rebinding requires evidence that every call of the turn was unstarted.
Started or start-unknown work is never re-read as unstarted. A successor plan
that is not approved launches nothing. Re-planning never lifts a refusal at the
call boundary — that stops the run.

For adjudicated `todolist` amendments, commit the replacement plan only through
`amend-todolist` (see `turn-assembly.md`). It derives `supersedes` and the ordered
`{key, amendment_item}` objects from the proposed work and emits each item ID as
the same string on its turn. Item text comes from the tail, and the unexecuted
rows that new items may inherit provenance from come from the previous plan's
source table; the caller supplies neither. It audits the full candidate against the three
evidence files before publishing; rejection does not replace `index.md` and
admits no dispatch. The audit also requires the replacement plan's approval to
be a fresh record, used by no other plan, whose `event_ref` names the
amendment's `parent` and `source_sha256`. Successful publication is not
permission: run the usual per-turn and native launch checks afterward.
Model/route rebinding is unchanged.

Every amendment's new plan ends with a close turn of its own (§5):
`amend-todolist` appends it after the replacement turns, and the replaced
plan's unexecuted close is in `supersedes`. A rebind never carries a close
over; the new plan's close is a new one.

A close's tail is applied the same way, with the close in the adjudicator's
place: the request's `parent` and `after_turn` are the close, which ended
`ok` and is the last recorded attempt; `raising` is null, `disposition` is
`continue`, and `close_line` carries the close's `close:` line, which must
read `tail=written`; `raising_gist`, `adjudication_line`, `work_state` and
`option` are absent. Since every planned turn ran before the close,
`supersedes` names no turn. The new plan's approval is a fresh `derived`
record whose `parent_approval_ref` is the replaced plan's approval and whose
`event_ref` names the close's key and the tail's sha256 — no new table and no
new user approval — or a human's `user-plan` naming the same two; it needs no
contingency record, since a close is not an insertion. Its items come from
the model: a tail item carries `(model:)`, `(thinking:)`, `(pj:)`, `(agent:)`
or an auto-* mode only by matching an unexecuted item of the replaced plan
unchanged, which a plan whose turns all ran does not have. Model tails share
one per-run cap: at most two amendments whose parent is a decision turn or a
close and whose plan approval is `derived`; past it `amend-todolist` refuses
(`amendment cap reached`), and only a human's `user-plan` approval of the tail,
which the cap does not count, applies it.

A human `decision` record whose `parent` is a close that ended `ok` is also a
source: `parent` is that record's key, its `## Amended todolist tail` section
is the tail (`source_file` the record, `source_sha256` the section's hash),
`after_turn` is the close, `raising` is null and `disposition` is `continue`,
and `close_line`, `raising_gist`, `adjudication_line`, `work_state` and
`option` are absent. The approval is a `user-plan` whose `event_ref` names the
record's key and the tail's sha256; the tail's items may carry what a human's
tail may, and the amendment is not counted against the cap.

Amendment lineage and loop lineage are separate fields: `amendment_ref` /
`amendment_item` carry where a replacement came from; `parent` / `inherits`
carry the loop relations of the work itself. A dynamic turn's `parent` is
never overwritten with an amendment key.

A one-to-one model/route rebind's new turn carries `rebinds: <previous key>`
(`rebinds: null` on first appearance). The chain is acyclic, stays within one
kind and one work identity, and rejects branching concurrent successors or
merges into different work. `kind`, mode/role, the `step` value, the
loop relations (`parent` / `inherits`), the agent and its scope
(`dispatch_plan.agent` / `agent_scope`, the run's default agent and no scope
when absent), and the continuation rules are kept.
The replacement map is fixed for the whole tail first; a `parent` /
`inherits` / `inputs` reference into the replaced tail is rewritten to the
corresponding new key, any reference outside it is untouched, and references
to executed inputs and artifacts never change. A dynamic kind stays dynamic —
replacements are never all flattened to `planned`. A todolist amendment's
new planned turns have `parent` / `inherits` null.

The new `selection` / `dispatch_plan` follow §2 and the change approval; on a
rebind this binding outranks the inherited one, while `inherits` itself stays
as the work-lineage ground. The exception never widens to an unapproved
ordinary retry.

The charging identity of a loop insertion or a recovery cycle is the
first-appearance turn found by walking `rebinds` back. Budgets are counted
there; restart attempts aggregate under the original `restart_owner`. A
rebind's record never counts as a new loop insertion and never re-issues a
budget over a key change.

Continuation follows the active successor's kind: a `decision-turn` keeps its
adjudication-only prompt and three-value reply contract, and its verdict
parents the `decision-rerun`; recovery and re-run turns keep their original
loop transitions. No successor work is launched from an unstarted old turn.

Worked example: `05a` was inserted as a `decision-turn` and went stale
unstarted. Its rebind `05b` carries `kind: decision-turn, rebinds: 05a`;
`parent` stays the original raising turn, `inherits` stays null, the
amendment provenance sits in `amendment_ref`, and the insertion's charging
identity remains `05a`. A `decision-rerun` needed after `05b` adjudicates
takes the next free suffix, `parent: 05b`, `inherits: <the original raising
turn>`.

## 8. What the helper checks — and what it cannot

`append-close` (`--file <run>/index.md --input <run>/<request>.json`) appends
the initial plan's close turn (§5) as the last record of a ledger that holds
the initial plan alone — `contract`, `plan` and planned `turn` records, no
other record — and prints `OK append-close plan=<id> turn=<key>`. The request
is `{selection, dispatch_plan, deadline}` in the shapes of §5, on
`native-subagent` with no `agent` or `agent_scope`; any other request is exit
64 with nothing written. Run again on a ledger that already ends with the
same close, it writes nothing and reports `OK append-close plan=<id>
turn=<key> unchanged`; any other close already there is a refusal.

`scripts/delegation_plan.js` reads only the data named above; `audit` also
reads the run directory's `<plan>-task-sources.json` files, read-only, when
present. `close-check`, `dispose` and `end-check` (below) also read the last
close's report and tail path, the source table, `direct-actions.jsonl` and
`close-dispositions.jsonl`. `plan-table`
(`--file <run>/index.md`, with `--auto` for an `--auto` run) reads beyond that too: it draws the initial plan's
table from the ledger, the source table, the saved `next-steps.json` and the
prose lines `taskflow-pj:` and `groups:`, and the other run directories beside
the run (below); it needs no approval record, writes
`<plan id>-table.md` and prints the same text. It refuses (exit 1) a turn record missing a field the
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
each turn once, not that the mode or the model was well chosen. It refuses a
plan with no close turn, or one that is not the plan's last turn, and draws
the close as the last row: `Step` `close: final report, each item done or
open`, a `Group` after every group, and the `Project` of the plan's last
planned turn. A route-parent turn's row has `— / —` for mode and role, `—` in
the agent, effort, model and thinking cells, and `parent / —` under
`Route / Deadline`. It refuses an item with no mode that lists a turn on a
native route, and an item with a mode that only route-parent turns carry.

Below the table `plan-table` prints `Source:`, `Same todolist:`, `Contingency:`,
`Agents:` and `Ignored metadata:`, and, when the source table records `from`
(steps the orchestrator wrote as `steps.md`), a last `Steps:` block with every
step in full. `Source:` then adds the document the steps were written from and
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
rejected), reference integrity, kind/lineage rules, budget ownership, approval
bindings and the insertion-approval rules. It also checks the close turn and
route-parent rules of §5: each plan ends with exactly one close, carrying the
fields and `inputs` §5 gives it; a route-parent turn is a planned turn with
null mode, effort, effort source, selection and deadline, and a turn on a
native route has a mode; no delegation names a route-parent turn, its
attempts carry no delegation and no reported status, and no inserted turn
originates from it. `audit`
adds the delegation/attempt conversion rules of §6, the report-contradiction
stop, stale-plan handling, budget non-double-count and the `step` checks (a
planned turn against the source table and its `amendment_item`, a dynamic turn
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
call; `audit` also checks the recorded actual arguments. It refuses a key an
amendment has superseded or a turn sitting on a stale-plan or blocked
attempt, refuses a turn whose own `step` fails the `step` checks above, and
refuses a `decision-turn` whose `<key>-remaining.md` is not in the run
directory. A Pi call's `contextMode` and `handoff` come together or not at all
(otherwise a usage error); a `handoff` is refused on any turn but a
`decision-rerun`, and when it is not the generator's sentence naming a regular
file in the run directory (`SKILL.md`, Child records). It refuses a route-parent turn outright: nothing dispatches it. For
a close it adds one `VIOLATION` per reason the close cannot run yet: a planned
turn of its plan that no amendment superseded has no attempt, or its last
attempt is `stale-plan` or `aborted`; or the ledger holds a `blocked` attempt,
or a `needs-human` attempt of a turn other than a decision turn, or an attempt
of a route-parent step that is not `ok`, because that run has stopped. A run that stopped without such a record (the recovery cap,
an unsuccessful restart judge) is not seen. For a rebound `decision-turn` the file is the one of the first turn
of its `rebinds` chain: a rebind is not a new insertion and keeps the work, so
it has no remaining file of its own. It runs immediately before every
attempt's native call. It also compares the call's deadline with the turn's
(`deadline` above): the first attempt must carry the approved one, a re-run at
least the previous attempt's. A Claude Code call has no deadline field, so the
caller passes the watchdog's deadline as `--deadline`; on Pi the call's `timeout`
is the deadline, and a `--deadline` that disagrees with it is refused. `validate`
and `audit` check the field's presence and shape, and the first-attempt and
re-run comparisons.

`close-check --file <run>/index.md --line <the close's close: line>` checks
the report of the last plan's close, whose last attempt must have ended `ok`
(otherwise a refusal), against the `<plan>-task-sources.json` of every plan of
the run: an item of the first plan is `<number>`, an item of an amended plan
`<plan>.<number>`, and an item one of whose turns an amendment superseded is
not an item to list. The
report has exactly one `## Items` and one `## Open` heading outside code
fences, `## Items` first. Under `## Items` each non-blank line is `- <item
id>: <done|open|not-run>`; under `## Open` each is `- <id> [item
<item id>|handed <turn key>|undecided] <the point>` with `<id>` `O1`, `O2`, …, or
the one line `- none`. It passes only when every item to list is listed
exactly once and no other item is, every `open` item has an `[item <item id>]`
point, point ids are unique, each `[item <item id>]` names an item to list
and each `[handed <key>]` a turn of the ledger, and the `close:` line
reads `close: open=<the number of points>; tail=<written|none>` with
`tail=written` exactly when the tail file exists. Pass the line as the gist
gave it, `--line ""` when it gave none. It prints `OK close-check turn=<key>
attempt=<n> items=<n> open=<n> tail=<…>`, or one `VIOLATION close <key>
attempt <n>: …` line per failure and exit 1: re-run the close once; a second
`ok` attempt that fails too stops the run `needs-human`. It does not judge
whether an item marked `done` is done or whether a point was left out.

`dispose --file <run>/index.md --open <id> --by parent|user --ref <ref>`
appends one `disposition` line (§5) to `close-dispositions.jsonl` for an open
point of the last plan's close. It refuses (exit 1, nothing written) a close
that has not ended `ok`, a report that fails `close-check`'s report rules, a
point the report does not have, a reference that does not hold — `--by
parent` names a line of the run directory's `direct-actions.jsonl` that is a
well-formed `direct-action` line, `--by user` a human `decision` record of the
run, whichever turn it answers — and a second, different disposition of the same
point. The same disposition again writes nothing and reports `unchanged`.

`end-check --file <run>/index.md` passes (`OK end-check close=<key> open=<n>
disposed=<n>`) only when the last plan's close has ended `ok`, its report
passes `close-check`'s report rules, and each of its open points has exactly
one disposition whose reference holds as `dispose` checks it; a report whose
`## Open` is `- none` passes with no disposition. Dispositions of an earlier
close do not count. After an amendment whose close has not run yet, it does
not pass. Its exit 1 prints one `VIOLATION` line per reason: the run has not
ended, and the parent reports no end until it passes. It does not check that
a disposition resolved its point, or that the parent ran it at all.

Exit codes of `amend-todolist`, `append-close`, `close-check`, `dispose`, `end-check`, `remaining-steps`, `plan-table`, `dispatch-check`,
`task_sources.js` and `assemble_turn.js`: `64` means nothing was published — the command line, or a
file the caller wrote for this call (request, input, call, and for
`task_sources.js` a missing `steps.md` or one failing its `steps.md` checks), is missing,
unreadable, not JSON or has wrong fields — and the caller may correct that
file and run again; `1` means the helper read run state (ledger, evidence,
source table, source document, tail) or the approved text it was given and
refused (`assemble_turn.js` refuses a bare project tag in a task), or a
publish failed, and the run stops (a `dispatch-check` exit 1 whose every
`VIOLATION` line is a `VIOLATION same-todolist:` line stops as `needs-human`,
naming that run; any other exit 1 of `dispatch-check`, one with another
`VIOLATION` line included, is `blocked`); `70` is a defect and the run stops.
Three exit 1s do not stop the run by themselves, as their paragraphs say: a
`close-check` exit 1 with `VIOLATION` lines (re-run the close once), a
`dispose` refusal (nothing was written; the reference or the point was
wrong), and an `end-check` exit 1 with `VIOLATION` lines (the run has not
ended). A `close-check` or `end-check` exit 1 without a `VIOLATION` line is a
refusal and stops the run `blocked`.
`task_sources.js`, `remaining-steps` and `plan-table` never overwrite a file they
wrote: run again with unchanged state they find the same bytes and report OK;
any other existing file is a refusal. Existing content of a ledger, source
table, evidence file, tail or source document is never changed by hand; the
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
