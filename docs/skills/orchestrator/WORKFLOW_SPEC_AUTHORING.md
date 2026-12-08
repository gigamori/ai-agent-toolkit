# Authoring an orchestrator workflow spec

A workflow spec supplies task-type guidance without owning shared model routing.
Runtime reads `workflows/<name>.md` only when `--workflow=<name>` is active or
the todolist names it.

## Weak coupling

The todolist is authoritative. A spec supplies guidance and failure-policy caps:

- only the Step 0 gate rejects a missing or insufficient todolist; a follow-up
  run is the one exception, as "Drafting from a spec" below says;
- a sequence mismatch is a turn-plan warning;
- no active spec means the todolist runs as written, and a follow-up run drafts
  nothing;
- an invalid explicit `(workflow-step: ID)` is a setup fault and blocks before
  plan approval or delegation.

## Required sections

1. **Target task type** — one line naming the work.
2. **Recommended step sequence** — an ordered table with stable `id`, `mode`,
   `effort`, and `task` columns.
3. **Failure policy** — recovery cap and optional llm-decision insertion cap.
4. **Authoring guidance** — task-type-specific todolist rules.

Each effort cell is exactly `(infer)`, `basic`, `pro`, or `ultra`. A spec must
not name models or establish a general effort default keyed by mode. The shared
profile resolves a selected effort to the harness model only after final-turn
classification or an explicit bound pin.

## Turn-facing policy (optional)

A spec may carry sections beyond the four above that a turn must follow, as
`research` does with its Turn policy. The orchestrator reads a spec only for its
sequence, effort pins and failure-policy caps, and never injects spec text into a
turn's prompt. Such a section therefore reaches a turn as spec text only when the todolist
passes the spec file, or an artifact holding the section, to that turn as an
input. A spec that relies on this says so in its Authoring guidance, and has
each todolist step name its step id in its text so the turn knows which sections
apply to it.

A short clause meant for particular steps can instead be copied: the spec holds
it verbatim, and the todolist author copies it into the text of each step it
applies to, as `dev` does with its Defect-fix clauses. It then reaches the turn
on its Task line, visible in the todolist itself, with no file input. When the
orchestrator drafts a follow-up run's todolist (below) it copies such a clause
only if the follow-up input says the clause's condition holds, so word the
condition as something the user's request can state.

## Drafting from a spec

A follow-up run that is asked for work, with no step list in any of its inputs,
drafts its todolist from an active spec's recommended sequence. This is the only
use of a spec as a skeleton, and it is not a todolist the orchestrator invents:
the rows are the steps, the user approves the table before anything is
delegated, and each approved item counts as the user's work.

What a spec author owes this use:

- A row is the drafted turn's granularity. A row that must be several turns is
  several rows.
- The draft marks each step `(workflow-step: ID)` and finds the rows an earlier
  run covered by those ids, so ids stay stable.
- The drafter reads no deliverable. Authoring guidance a drafter cannot follow
  without one (a step text that must name content found in an earlier
  deliverable) states which step a draft does not cover, and what the draft does
  instead.
- Policy that reaches a turn only through the todolist (see Turn-facing policy)
  is delivered the same way in a draft: the step names its id and gets the file
  by path.

## Binding and precedence

A workflow row can name `auto-plan`, `auto-survey`, or `auto-execute`. Sequence
matching compares base modes (`auto-X` matches `X`); a row is not permission to
infer an auto mode for a step. The designated step or invocation must name it.

A numbered todolist step may carry at most one `(model: VALUE)`, one
`(effort: basic|pro|ultra)`, one `(thinking: LEVEL)`, one `(workflow-step: ID)`,
and one `(pj: NAME|none)`
(its taskflow project; see `USER_GUIDE.md`) anywhere on its first
physical line after the ordinal. Metadata on continuation lines is ordinary task
text. Empty values, duplicate keys, invalid effort or thinking level, an ID absent from the
active workflow, duplicate workflow row IDs, and a project that cannot be
resolved are setup faults. Recognized metadata is removed before the
instruction is classified and applies to every turn split from that numbered step.
The orchestrator may regroup a document's list into its own `steps.md`
(`SKILL.md`, Input). A `(model:)`, `(thinking:)`, `(pj:)`, `(agent:)`,
`(workflow-step:)` or auto-* mark the document carries then stays in force only
where the orchestrator copies it onto a step's first line (it may add none of
those; `(effort:)` remains open), and the plan table's `Ignored metadata:` line
shows any of those marks it left out.

A workflow effort pin applies only when exactly one row's `id` is named by
`(workflow-step: ID)`. A bound `(infer)` row does not pin effort: the final turn
is classified and records `inferred-effort`. An unbound row is guidance only;
position, matching mode, and semantic similarity never create a binding.

1. `(effort: VALUE)` uses source `step-effort`.
2. A bound pinned workflow row uses source `workflow-effort`.
3. A bound `(infer)` row or no binding uses source `inferred-effort`.
4. The model request is adopted separately, by priority: the execution-time
   prompt (a step's `(model: VALUE)` is one, normalized from the input
   document) → the environment's child-agent model setting → the mandatory
   default, `references/execution-profiles.md`, which resolves a selected
   effort to the exact harness model. A resolved model makes the turn's
   effort `null`.
5. Thinking is independent of effort and not a workflow-spec field. Use
   `(thinking: LEVEL)` on a numbered step for a Pi runtime request, and
   separate numbered steps when explicit levels differ. See `USER_GUIDE.md`
   for levels and host requirements.

A missing or malformed profile, missing harness cell, or
invalid workflow pin is `blocked`. It never uses a harness default or an effort
fallback, and a higher-priority source never hides a broken profile.

## Adding a task type

1. Add `workflows/<name>.md` with the four sections above.
2. Give every recommended-sequence row a stable unique `id` and a valid effort
   cell; duplicate IDs are a blocking invalid spec. Keep model routing out of the spec.
3. Generate a turn plan and confirm explicit bindings, inferred rows, effort
   sources, model-request sources, failure policy, and planned dispatches.
4. Read the spec once as a drafter that reads no deliverable would (see Drafting
   from a spec) and settle the steps it cannot cover.
