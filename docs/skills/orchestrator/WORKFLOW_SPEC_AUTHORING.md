# Authoring an orchestrator workflow spec

A workflow spec supplies task-type guidance without owning shared model routing.
Runtime reads `workflows/<name>.md` only when `--workflow=<name>` is active or
the todolist names it.

## Weak coupling

The todolist is authoritative. A spec supplies guidance and changes no cap (the
recovery and decision caps are the skill's own):

- only the Step 0 gate rejects a missing or insufficient todolist; a follow-up
  run is the one exception, as "Building steps from a spec" below says;
- a sequence mismatch is a turn-plan warning;
- no active spec means the todolist runs as written, and a follow-up run builds
  no steps from a spec;
- an invalid explicit `(workflow-step: ID)` is a setup fault and blocks before
  plan approval or delegation.

## Required sections

1. **Target task type** — one line naming the work.
2. **Recommended step sequence** — an ordered table with stable `id`, `mode`,
   `effort`, an optional `when`, and `task` columns. A row's `when` names the id of
   an earlier row: the row is needed only if that row's step finds something to do
   (see "Conditional rows" below). A blank cell means the row is not conditional.
3. **Failure policy** — the recovery and decision caps as they apply to this
   task type (the skill fixes both at two per planned turn; a spec states them
   and cannot change them), and what does or does not count as a check failure.
4. **Authoring guidance** — task-type-specific todolist rules.

Each effort cell is exactly `(infer)`, `basic`, `pro`, or `ultra`. A spec must
not name models or establish a general effort default keyed by mode. The shared
profile resolves a selected effort to the harness model only after final-turn
classification or an explicit bound pin.

## Rows kept in separate turns (optional)

A table under `## Rows kept in separate turns` with the columns `rows`, `rows` and
`reason` lists the pairs of rows that one step may never cover together. Each of the
first two cells holds one or more row ids separated by commas; every id on the left
is kept apart from every id on the right. Use it where two rows are independent by
construction (a review and the work it reviews; a candidate and its verification), so
that merging them would remove the independence the workflow exists to keep. An id
that is not in the sequence is a setup fault. The step-design child learns the pairs
from the spec; `init` refuses a step that covers both rows of a pair.

## Conditional rows

A row whose `when` cell names an earlier row is built as a step that ends its first
line with `(when: N)`, N being the number of the step that covers the named row. The
step that N is closes with a line `followup <step>: none` (or `required`) when its
work leaves nothing (or something) for the conditional step, and the code skips the
conditional step only on an accepted `none`. Only the step-design child writes
`(when:)`; a document list read as written has no conditional step. A step that
carries `(when: N)` must cover only rows whose `when` is set (a step that covers no
row may carry one when the request's own words make the work conditional). Do not
make a row conditional when its work includes something that must be re-verified
whatever the earlier step finds, or when a person's approval is attached to it.

## Turn-facing policy (optional)

A spec may carry sections beyond the four above that a turn must follow, as
`research` does with its Turn policy. The orchestrator reads a spec only for its
sequence and effort pins, and never injects spec text into a
turn's prompt. Such a section therefore reaches a turn as spec text only when the todolist
passes the spec file, or an artifact holding the section, to that turn as an
input. A spec that relies on this says so in its Authoring guidance, and has
each todolist step name its step id in its text so the turn knows which sections
apply to it.

A short clause meant for particular steps can instead be copied: the spec holds
it verbatim, and the todolist author copies it into the text of each step it
applies to, as `dev` does with its Defect-fix clauses. It then reaches the turn
on its Task line, visible in the todolist itself, with no file input. When the
step-design child builds a follow-up run's steps (below) a clause is copied into
a step only if the follow-up input states the clause's condition, so word the
condition as something the user's request can state.

## Building steps from a spec

A follow-up run that is asked for work, with no step list in any of its inputs,
has its steps built by the step-design child on an active spec's recommended
sequence; the user's request is the child's document. This is the only use of a
spec as a skeleton, and the steps are not ones the orchestrator invents: each
step carries `(workflow-step: ID)` for a row, the user approves the table, with
the steps in full, before anything is delegated, and each approved item counts as
the user's work. With an active spec, a `steps.md` the child writes for any run
may carry `(workflow-step: ID)` for an ID the spec lists. A step that does the work of
several rows lists them in one mark, main row first (`(workflow-step: implement,
class-disposition)`); two steps may carry the same ID only with a reason for the
boundary between them.

What a spec author owes this use:

- The general rules are in `references/continuing.md` (Follow-up runs, case 3)
  and `references/step-design.md`.
  Where a spec needs more, it gives them in a section "Building a follow-up run's
  steps", as `dev` does (`implement` stays one step) and `research` does (the
  steps follow its rounds, not the table row by row).
- Each built step marks `(workflow-step: ID)`, and the orchestrator finds the rows
  an earlier run covered by those ids, so ids stay stable.
- The step-design child reads no deliverable of the earlier run. Authoring
  guidance it cannot follow without one (a step text that must name content found
  in an earlier deliverable) states which step is not built from the request
  alone, and what is done instead.
- Policy that reaches a turn only through the todolist (see Turn-facing policy)
  is delivered the same way in built steps: the step names its id and gets the
  file by path.

## Binding and precedence

A workflow row can name `auto-plan`, `auto-survey`, or `auto-execute`. Sequence
matching compares base modes (`auto-X` matches `X`); a row is not permission to
infer an auto mode for a step. The designated step or invocation must name it.

A numbered todolist step may carry at most one `(model: VALUE)`, one
`(effort: basic|pro|ultra)`, one `(thinking: LEVEL)`, one `(workflow-step: ID[, ID…])`,
and one `(pj: NAME|none)`
(its taskflow project; see `USER_GUIDE.md`) anywhere on its first
physical line after the ordinal. Metadata on continuation lines is ordinary task
text. Empty values, duplicate keys, invalid effort or thinking level, an ID absent from the
active workflow, duplicate workflow row IDs, and a project that cannot be
resolved are setup faults. Recognized metadata is removed before the
instruction is classified and applies to every turn split from that numbered step.
The step-design child may regroup a document's list into a `steps.md`
(`SKILL.md`, Making the plan, 2; `references/step-design.md`). A `(model:)`, `(thinking:)`, `(pj:)`,
`(agent:)`, `(workflow-step:)` or auto-* mark the document carries then stays in
force only where the child copies it onto a step's first line (it may add none of
those, except a `(workflow-step: ID)` for an ID an active spec lists; `(effort:)`
remains open). A mark it leaves out is not in force: the plan table names it on
a `Warning: marks the document gives and no step carries` line, and `--auto`
does not start that plan.

A workflow effort pin comes from the main row of a step: the row its
`(workflow-step: ID)` names first. A bound `(infer)` row does not pin effort: the
session classifies the turn's effort itself. A further row the mark lists that pins
an effort the main row does not pin is refused: that row goes in a step of its own. An unbound row is guidance only;
position, matching mode, and semantic similarity never create a binding.

1. `(effort: VALUE)` on the step decides it.
2. Otherwise a bound pinned workflow row decides it.
3. Otherwise (a bound `(infer)` row, or no binding) the session classifies it.
4. The model request is adopted separately, by priority: the execution-time
   prompt (a step's `(model: VALUE)` is one, normalized from the input
   document) → the environment's child-agent model setting → the mandatory
   default, `references/execution-profiles.md`, which resolves a selected
   effort to the exact harness model. An explicit model that makes effort
   unnecessary leaves the turn's effort absent.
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
3. Make a plan with the spec and check, in the table `init` prints, each
   turn's model and the steps the spec's rows became.
4. Read the spec once as the step-design child, which reads no deliverable of an
   earlier run, would (see Building steps from a spec) and settle the steps it
   cannot cover.
