# orchestrator — User Guide

User-facing guide for the `orchestrator` skill: it reads a document that
already contains a **todolist** (a list of instructions) plus the context those
steps need, then runs each step as an isolated subagent turn tagged with a
role-mode `mode:` / `role:` header. The LLM-facing spec lives in this skill's
`SKILL.md` (under `skills/orchestrator/`). For authoring workflow specs, see
`WORKFLOW_SPEC_AUTHORING.md` next to this file. (Japanese version:
`USER_GUIDE_ja.md`.)

## What it does

- Takes one document holding a todolist + related context.
- Each turn has one responsibility: it picks a **mode** (and optionally a
  **role**), assembles a prompt carrying that mode's NEVER/DO rules, and runs
  as **one isolated general-purpose subagent turn**. A step is split when its
  mode, role, model, authority, or deliverable changes; multiple files or tool
  calls alone do not split it. One mode — and at most one role — per turn; they
  are never mixed.
- Only **autonomous** modes are executed. Interactive modes are surfaced as
  suggestions for you to run natively, not executed.
- Each turn writes a deliverable file; later turns receive earlier files by path.
- The first plan keeps every todolist item unless you narrow the scope. Work
  that needs a result from another step or a later run stays in the plan, with
  what it waits for stated; it is placed after everything that can run now.
- Independent turns form a **parallel group**, shown in the plan: neither needs
  the other's result, neither touches a file or shared state the other uses,
  and at most one `execute` turn in the group runs checks, git or installs (any
  other only edits the files the plan names for it). A group runs concurrently
  on a harness that runs separate subagent calls concurrently — Claude Code's
  background turns, and Pi's separate subagent calls (measured on a Pi
  Studio host, 2026-11-28) — and in order otherwise. When unsure, turns stay
  in order.

It does **not** decompose an unstructured task from scratch — the todolist must
already be in the input.

## When to use it

Point the skill at a design doc, plan, or handoff that contains a todolist and
ask to orchestrate / run / execute its steps mode-by-mode. Typical trigger:

```
Use orchestrator on path/to/plan.md
```

## Requirements — the Step 0 gate

Before generating anything, the skill gates the input and **rejects** it if:

- no identifiable list of instructions is present, or
- steps are too vague to map to a mode, or
- the context needed to carry out the steps is missing.

On rejection it names what is missing and asks you to supply a sufficient
todolist. It does not guess to fill gaps. A result that another step or a later
run will produce is a prerequisite, not missing context: that work stays in
the plan.

**One prerequisite if you launch it headlessly** (`claude -p`, a wrapper
script, a nested run): before the gate, the skill runs one small shell command
to work out which harness it is on. On Claude Code that command needs
permission, and an interactive session usually grants it on the spot — a
headless one cannot ask, so it is refused and the run stops there. Allow that
one command in the settings the run reads, or pass it via `--allowedTools`;
`references/harness-cc.md` carries the exact string. That is not always
enough: the turn watchdog's launch command (`exec bash …/watchdog.sh …`) was
refused even with an exact allow rule under `--permission-mode default` and
`acceptEdits` (Claude Code 2.1.318, 2026-11-06, one run each) and under
`--permission-prompts none` (2.1.286, 2026-10-02, one run), and the run then stops
`blocked` at its first turn. Under `--permission-mode auto` it ran, and a run
completed (one run each, headless and interactive). On Claude Code the restart gate's
scripts also run on `node`: without it, an aborted turn is never run again.
Nothing to do for an ordinary interactive run.

**It does not run inside a child session.** Before Step 0 the skill also checks
whether it is itself running as a child that another session delegated. If it
is, it stops and reports that it cannot run there; any other task the child was
given goes on, and a task that asks the child to run the skill does not change
that. A child may still load other skills. On Pi the check reads the host's
`delegation_contract` answer (its `scope`); if that call fails or its `scope`
cannot be read, the run stops and is handed to you, and a Pi session with no
such tool stops `blocked`, naming it. Claude Code has no such tool, so the
check does nothing there, and nothing in the skill stops a subagent that runs
it; start it from your main session. A session that has `ORCHESTRATOR_DEPTH`
set also stops at once.

## Invoking it — flags

| Flag | Effect |
|---|---|
| _(none)_ | Present the turn plan and wait for your approval before executing. |
| `--auto` | Skip the approval gate; run all turns without per-plan confirmation — for what the plan already pins. A model or thinking resolution newly derived at run time (natural language, abbreviation, alias, prefix, series) still needs your explicit approval; headless, the run stops before starting and shows it. |
| `--roles` / `--roles=always` | Infer and attach a fitting role to every turn. Default: no inferred roles, but a role explicitly stated in the todolist is honored. |
| `--workflow=<name>` | Load a workflow spec (`workflows/<name>.md`) as task-type guidance. A spec name declared inside the todolist is honored the same way. Default: no spec — run exactly as the todolist dictates. |
| `--decider=llm` | Delegate `needs-decision` forks to an inserted turn that decides. Default `human` — the run pauses at the step boundary and shows you the question, except a fork between instructions a model wrote, which an inserted turn decides under either value. See the decision loop below. |

Flags use the `--` form on purpose — never `mode:` / `role:` colon-prefixes,
which the role-mode hook would capture.

## Modes

**Autonomous** (executed as a subagent turn): `survey`, `plan`, `execute`,
`debug`, `review-process`, `review-dev`, `review-doc`, and explicit-only
`auto-plan`, `auto-survey`, `auto-execute`. Aliases: `verify` → `debug`,
`implement` → `execute`.

**Interactive** (never executed — surfaced as a suggestion to run natively):
`ask`, `discuss`, `brainstorm`, `organize`, `explain`. These need a live human
exchange an autonomous subagent cannot provide.

Mode is chosen hybrid: if a step names a mode it is honored; otherwise the fitting
mode is inferred from the step's content.

## Per-turn effort, model, and thinking

`references/execution-profiles.md` maps `basic`, `pro`, and `ultra` to one model
per harness. It is the mandatory skill-default binding — the last of three
model-request sources (see the delegation contract's model-request sources).
Delegation goes through the host's native subagent route only — the CLI and
free shell are never a fallback, the restart judge included. Before any turn is
delegated the orchestrator reads whether that route is available; `unavailable`
(or a build that cannot pin a model) stops the run before delegating and
quotes the host's reason. No permission state is read: a child is not given
more authority than the parent because the route carries the host's guards
into it, and a refusal at a call is classified afterwards (`blocked`).

A numbered todolist step may carry at most one `(model: VALUE)`, one
`(effort: basic|pro|ultra)`, one `(thinking: LEVEL)`, one `(workflow-step: ID)`,
and one `(pj: NAME|none)`
(see "Taskflow project context (optional)" below) anywhere on its first
physical line after the ordinal. Continuation lines are task text. Empty values,
duplicate keys, an invalid effort or thinking level, an ID absent from the active workflow block,
a duplicate active workflow ID, or a project that cannot be resolved block the
run before approval or delegation. Recognized metadata is removed before the
remaining instruction is classified, and copied to every turn split from that step.
Write separate numbered steps when split responsibilities need different explicit
values.

Effort comes first, from:

1. `(effort: VALUE)` — source `step-effort`.
2. `(workflow-step: ID)` selects exactly one matching active workflow row only. A
   duplicate ID blocks. A pinned `basic`, `pro`, or `ultra` cell uses source `workflow-effort`; `(infer)` leaves
   the final instruction to classification with source `inferred-effort`.
3. Without an explicit effort or bound pin, the orchestrator classifies
   the final instruction as `basic`, `pro`, or `ultra`; use `pro` when unsure.

The model request is adopted separately, by priority: the execution-time
prompt (whole-run, per-step, or per-effort wording — a per-step `(model:
VALUE)` is such a request, normalized from the input document you designated
for the run) → the environment's child-agent model setting (only an absent or
unset setting falls through; an invalid or unreadable one stops the run
instead of being silently replaced) → the skill-default profile, source
`step-model` when the request came from step metadata. A resolved model makes
the turn's effort `null`. Quotations in the document, past-run records and
artifact mentions are not requests. The plan shows, per turn, where the model
request came from, its original wording and scope, and what it resolved to. It
also shows each turn's deadline.

A workflow row never binds by sequence position, matching mode, or semantic
similarity. Inserted debug and llm-decision turns alone use the policy-selected
`ultra` effort with source `policy-effort`. A missing or malformed profile, mapping,
or pin stops as `blocked`; there is no harness-default or cross-effort fallback,
and a broken profile is never hidden by a higher source.

Without `--auto`, a run with nobody to answer ends at the presented plan.

### Requesting thinking

On Pi, set thinking for the whole run, a given effort, or a given step in the
launch prompt. For a numbered step, use metadata such as `(thinking: high)`.
Levels are `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`, not
`basic`, `pro`, or `ultra` (those belong in `(effort: …)`). A direct launch
request outranks document metadata. The plan shows the level, source, original
wording and scope independently of the model. Fixed thinking provenance is
recorded in the turn's `selection.thinking`.

Without a thinking request, a runtime-selected model inherits the parent's
thinking; an environment-selected model uses its configured candidate's
thinking. The skill's Pi cells default to `medium`, `high`, `xhigh` for
`basic`, `pro`, `ultra` respectively, only when the matching skill model is
used. A `-` in that cell means inherit from the parent. A thinking request
(including a non-`-` skill cell) requires a Pi host that publishes
`request.thinking` and has the explicit model channel configured. An older
host or an unsupported level blocks planning rather than silently inheriting
or clamping. Claude Code ignores the Pi column and blocks any runtime thinking
request before approval: its Agent call cannot set thinking per call.

Under `--auto`, both model and thinking resolutions must qualify as exact.
Interpretation (e.g. “think deeply” at launch, or a model alias, abbreviation,
prefix or series) always needs explicit approval of scope and target. Headless,
that run stops `needs-human` before starting and shows you the resolution.

## Taskflow project context (optional)

If you use the taskflow plugin, each turn can follow the rules of a taskflow
project. A turn with a project gets one block in its prompt that points the
subagent at `_projects/<name>/index.md` and `_projects/<name>/rules.md` by
absolute path (`index.md` alone when the project has no `rules.md`). The block
tells the subagent to follow those rules, with this prompt's mode rules and reply
contract winning where they conflict. It also says that nothing in those files
authorizes an irreversible or outward-facing effect, and that the subagent writes
under `_projects/<name>/` only what its step asks for: tasks, progress and notes
belong to the session running the orchestration. Project notes are not passed. A
run in which neither the session nor any step names a project works exactly as
before.

A bundled generator assembles each turn's native call from its approved project and task. Bare project tags or a project-rules block left in the task body stop the run before delegation; closed code quotations are allowed there, but not in a role, where a project tag stops the run even inside a code quotation. A referenced external rules file is task material, not evidence of the turn's project. The generator cannot prevent a caller from bypassing it or altering its output.

A turn's project is the first of these that applies:

1. What you say for that step when you invoke the skill.
2. The step's `(pj: NAME)` or `(pj: none)` on its first physical line, next to the
   other metadata. `none` means no project for that step even when the session
   has one.
3. The session project: `current_project=` on the `[Progress Session]` header of
   the turn that invoked the skill. A header from an earlier turn does not count.
4. Otherwise, no project.

A turn the run inserts (debug, re-execute, decision) keeps the project of the turn
it came from. Every turn's project is fixed when the plan is built: the plan shows
each turn's project and its source (`invocation`, `step`, `session`, or
`default`), and the run index carries `taskflow-pj:` prose lines above its JSONL
block. If the session's project changes mid-run, the plan does not change; the run
notes the change in the index and in its final summary. To change a turn's project,
ask for a plan change (an amendment).

Name a project only by its name: letters, digits, `_` and `-`, the characters
taskflow's `pj:` accepts. Paths and projects of another workspace are not
accepted. The project must sit under the taskflow root found from the directory
the session started in (the nearest directory, that one or an ancestor, holding
`_projects/_state`).

Taskflow reads your invocation prompt too, so how you write a project there matters:

- A bare `pj:none` makes taskflow clear the session project. The run then has no
  session project, and only steps that name a project get one.
- A bare `pj:foo` makes taskflow switch the session to `foo`, so every turn
  without its own value gets `foo`.
- To give one step a project without touching the session, write `(pj: foo)` or
  a backticked `` `pj:foo` ``. Taskflow ignores both.

The run stops `blocked` before plan approval, quoting the reason, when a project
cannot be resolved: no taskflow root at or above the session directory, a name
with other characters, or no `_projects/<name>/index.md`. This applies whether you
named the project or it came from the session; the run never continues without
it. An empty or repeated `(pj: …)` blocks like any other metadata. Resolving runs
`scripts/taskflow_pj.js` on `node`.

A project's rules reach each turn's work, its deliverable included, through the
block. They do not reach the records the run itself writes in its run directory
(`index.md`, the evidence files, the file in which it transcribes your answer to
a decision request): a rule that asks for something to be added to what you
write — a line, a word, a header, a key — is not applied to them, they keep the
skill's own format, and the run asks for no exemption. A rule that limits what
may be written still holds; if it forbids something a record must contain, the
run stops `needs-human` and names the rule and the record.

### Running the session's task without a document

When you invoke the skill with no input document and no todolist in the
invocation, and the invoking turn's `[Progress Session]` header has a non-empty
`current_project=`, the run takes its todolist from the `## Next Steps` section
of the task this session is working on. Flags and free text are not a document;
free text can still narrow the items. Without that header, such an invocation is
rejected at the Step 0 gate as before.

- **Which task.** Among the task files in the project's three status folders,
  the one whose `@log` holds the newest line tagged with this session's id
  (`[s:<sid>]`, the `sid=` of the header). Times are compared as instants, so
  lines written with different offsets compare correctly. The run never picks a
  task by looking at `1_in_progress` alone.
- **When it stops.** No task file has such a line (a task you have only just
  started may not have one yet); two task files share the newest time (two tasks
  updated in the same round get the same time); the newest one is not in
  `1_in_progress` — a newer link in `0_todo` or `2_done` is never passed over for
  an older task in progress; or the task file the run chose has no
  `## Next Steps` section. The run quotes the reason. A section with no list
  item is rejected as at the Step 0 gate.
- **The steps.** Each top-level list item of the section is one step, with its
  indented lines. The task file is the run's input document, and every turn gets
  its path; the step metadata rules apply unchanged. The run directory's slug is
  the task file's name without its leading date.
- **Already run.** The plan shows the task file and the time of its newest link.
  If a run index already records the same task file with the same Next Steps
  (same sha256), the plan says so and names that run. Under `--auto` the run
  stops there instead, as `needs-human`, since nobody would see the warning;
  otherwise `--auto` works as usual. A run records this (a `taskflow-task:` prose
  line above its JSONL block) only once its plan is approved, so a run you
  stopped at the presented plan does not count, and neither does a run you
  started by passing the task file as a document.
- The run never writes to the task file. Finding the task runs
  `scripts/taskflow_pj.js --next-steps` on `node`.

## Failure recovery loop

When an `execute` turn runs a planned check (e.g. a test) that fails and the
failure looks fixable in-repo, it returns status `failed` and writes a
**Failure report** (Error / Reproduction / Error output / Target file(s) /
Context). The orchestrator then:

1. inserts a `debug` turn — diagnoses the root cause and proposes a minimal diff
   (it never applies the diff itself);
2. inserts a re-execute turn — applies that diff and re-runs the check;
3. if it now passes, the main sequence resumes; if not, it runs one more cycle.

The per-turn **cycle cap** is 2 by default (a workflow spec can override it). When
the cap is reached and the turn is still failing, it is escalated to `blocked` and
the run stops. A `debug` turn returning `needs-human` (e.g. the fix is out of the
task's authorized scope) also stops the run.

### What does *not* enter the recovery loop

Only `failed` — "the work ran, a check didn't pass, and it looks fixable here" —
is worth diagnosing. Four other outcomes deliberately bypass the loop:

- **`blocked`** — on Pi's CLI route, a prompt-file write failure, read failure
  or empty message stops before the CLI starts. It is not retried and enters
  neither the abort restart gate nor recovery; the run index records the
  path and diagnostic, not a delegation attempt that never happened.
  This also includes any turn whose tool call the **permission system
  denied**. A denial is not an in-repo bug: re-running the turn hits the same
  wall every cycle, so the run stops and asks you instead. The turn cannot
  waive this itself: even a denial it judged inessential — one it finished
  the task without — must end as `blocked`, never `ok`. Nor may it
  reproduce the denied call's effect another way (after a refused
  `git stash`, reverting the files with `cp` or an edit); a different,
  safer action is not a reproduction.
  On Claude Code this is also machine-checked: after each turn's status line
  the orchestrator runs `scripts/deny_scan.sh` against the turn's transcript
  and those of any agents the turn started, and a detected denial overrides a
  self-reported `ok` (on a turn the orchestrator itself stopped it is
  `needs-human` instead: the stop can leave a trace that reads like a refusal).
  The check counts every
  refused call — a permission rule, a plugin's hook, the auto-mode classifier
  or its being unreachable, a permission prompt that was not approved, or an
  interrupted call — and keeps its verdict in the run directory, one file per
  attempt (`05-1-deny.txt` for turn `05`'s first attempt).
- **`needs-human`** — the turn needs a specific input, judgment, or action
  only you can supply. Its reply includes `Reason: <specific observed blocker>`
  and `Human request: <exact question to answer or action to take>` before
  the final status line; it does not send you to the deliverable for these.
  Complexity or unfinished work alone is not a human request.
- **`needs-decision`** — the turn hit a fork, not a failure. It goes to the
  decision loop below instead.
- **`aborted`** — the turn said *nothing* about the task. Either its reply
  arrived without the required status line — or with a perfectly good one
  in the wrong place, since the last line is the anchor and reading a status
  off-anchor would let a truncated reply pass as a finished one (interrupted, killed, or
  off-contract), or it never replied at all and the **turn watchdog** ended it
  (see below). There is no failure to diagnose, so the orchestrator does not
  diagnose it. It runs that turn again **once** at most, and only through the
  **restart gate**: the stop must be confirmed, the denial check (Claude Code)
  clean, and a judge — one fixed `ultra` delegation, not a turn — must find in
  the attempt's evidence that running the turn again from the start cannot
  duplicate an effect it already had. Otherwise the run stops with `needs-human`
  at the first abort. A re-run does not consume the cycle cap.

Each turn ends its reply with a fixed final line — `status: <...>; file: <path>`
— and the orchestrator reads the outcome from that line alone. That is why a
turn that omits it is treated as `aborted` rather than guessed at: a silent or
broken turn fails loudly instead of passing as success.

**Only `execute` turns are even offered `failed`.** The status is defined as "a
planned check did not pass", and running such a check is what an `execute` turn
does; every other mode gets `ok` / `blocked` / `needs-human` / `needs-decision`.
If some other turn returns `failed` anyway, it is out of contract — the run
stops as `needs-human` rather than starting a recovery loop that would have no
Failure report to diagnose.

**A turn the orchestrator steered stops the run.** On Pi the orchestrator can
send a running turn a steer (the tool's own message: stop at the next break and
report progress). A turn that received one may be unfinished even when its
status line says `ok`, and the next turn would be built on it. So when a steer
was accepted for an attempt, the orchestrator keeps what the turn reported and
records the attempt as `needs-human` instead (a reported `blocked` or
`needs-human` stays as it is), writes the steer's run and send time in the run
index, and stops. It asks you to split the step into smaller steps that fit its
deadline, or to approve continuing from the progress the turn's deliverable
records, and names that deliverable. The rule rests on the orchestrator's own
record of the steer: the turn's reply contract is unchanged, and the ledger
check cannot tell that a steer was sent. A steer that reaches a turn already
finishing also stops it; you look once rather than have unfinished work carried
forward. Claude Code has no steer, so nothing changes there.

## Decision loop

Explicitly naming `auto-plan`, `auto-survey`, or `auto-execute` on a step lets
that turn decide within the selected mode's delegation scope. The approved Task
line covers exactly the work it names (including implementing an earlier design
for it), not additional work; a model-written change does not confer approval.
`--decider` applies only to forks the child actually sends back. A stop names the
step and known reason, or says the child supplied none. Declining or deferring a
step does not re-run it if an explicit, validated replacement plan can proceed.

A turn can also stop on a **fork** rather than a failure: an ambiguity it is
forbidden to resolve on its own, two architectures with no clear winner, a
review finding with no single defensible recommendation. Without somewhere to
put that, such a turn's only exit is `needs-human`, which ends the whole run.

It returns status `needs-decision` and writes a **Decision request** into its
deliverable, with four fields:

| Field | Content |
|---|---|
| Question | What must be decided, naming where each side of the fork comes from: the turn's `Task:` line (the step's own words), its `Part:` line (the orchestrator's note on which share of a split step the turn does), an input by path, or a standing rule. |
| Options | Two or more, each with its trade-off. |
| Impact on remaining steps | `none`, or the revised remaining sequence. |
| Work state | `complete` — the deliverable stands and the turn is only flagging the fork — or `stopped` — it could not finish without the answer. |

An incomplete request is not treated as a decision: it is read as `needs-human`
and the run stops. That is deliberate — the four fields are what separates a
real fork from a turn handing its job back.

What happens next depends on `--decider`:

- **`llm`** — an extra `review-dev` turn is inserted to adjudicate. It
  gets the deliverable of the turn that raised the fork (which may itself be an
  inserted debug turn), the plan if there is one, **the input document**
  (what a fork should be decided *toward* is the run's purpose, which lives only
  there), and a **remaining-steps file** the orchestrator writes just before
  inserting it — the steps of the current plan not yet run, in
  `<run dir>/<decision turn key>-remaining.md`. A step with a turn still to run
  is listed as written and, when some of its turns already ran, followed by one
  line naming their deliverables as already done. The turn must record exactly
  one option with the reason. It may pick an option the request did not list, saying so. If the
  option it picks changes the remaining steps — a listed option whose *Impact*
  field gives a revised sequence, or an unlisted one that needs one — it writes
  the complete revised sequence to a **tail file** beside its deliverable
  (`05a-review-dev-tail.md`): a numbered list and nothing else. It ends its reply
  with one line the orchestrator reads, directly above the status line:
  `adjudication: work-state=<complete|stopped>; option=<listed|unlisted>; tail=<written|none>`.
  The orchestrator does not read the turn's deliverable, so that line and the
  tail file are what carry the decision to it. The turn must *refuse* to decide
  anything irreversible or outward-facing, or anything that changes what the run
  is for — those come back to you as `needs-human`.
- **`human` (default)** — the orchestrator first looks up, in the run index,
  where each side named in the Question comes from. If every side is an
  instruction a model wrote during this run — another turn's deliverable, or the
  `Part:` line of a split step — you could not know that contradiction, so a
  `review-dev` turn is inserted to decide it exactly as under `llm` (it also
  counts against the decision cap below). Otherwise no turn is inserted: the run
  stops at the step boundary and shows you the question and the deliverable
  path; your answer is written into the decision record and the run continues.
  If the inserted turn finds it may not decide — a side rests on something a
  human wrote, or one of the grounds above applies — the fork comes to you the
  same way. In a non-interactive run (`claude -p` and the like) nothing can
  answer a fork shown to you, so the run simply ends, with the request preserved
  on disk for you to restart from.

Then the run continues one of two ways, read off the `Work state` field rather
than guessed: **`complete`** with a listed option → the deliverable stands and
the decision evidence is added to the following turns' inputs; **`stopped`**, or
an unlisted option was adopted → the raising turn is re-run. Its parent is the
inserted decision turn where one decided, and the human decision record where
you did. In both cases it retains the raising turn's model routing.

Where an inserted turn decided, the orchestrator takes the Work state and
whether the option was listed from that turn's `adjudication:` line; where you
decided, from the request and your answer. If an inserted turn's `ok` reply has
no well-formed `adjudication:` line, if its `tail=` disagrees with whether the
tail file exists, or — when the orchestrator read the request itself to route
the fork — if its `work-state` disagrees with the request's Work state, the run
stops as `needs-human`, saying which one it was. Nothing is guessed.

If the decision carries an **amendment**, only the not-yet-run part of the turn
plan is regenerated — finished turns are untouched — and the revised remainder
must still pass the Step 0 gate. The original plan stays in the run index, so
the drift from what you approved stays visible. The replacement comes from one
of two places: the `## Amended todolist tail` section of the decision record
that carries your answer, or, where an inserted turn decided and its
`adjudication:` line reads `tail=written`, that turn's tail file. The
orchestrator passes the approved tail to the ledger helper, which publishes the
replacement only after a full audit. If validation fails, the prior plan and
attempts remain recorded, and neither the deferred turn nor the proposed tail
is dispatched.

The new plan's approval follows who decided. Your answer is its approval. An
inserted turn's tail gets a *derived* approval from the approval of the plan it
replaces, and the new plan keeps that plan's contingency policy, so the turn
cannot widen a cap, an allowed turn kind or a tool constraint. An item in its tail may carry
`(model: …)`, `(thinking: …)`, or `(pj: …)` only if it was copied unchanged, apart from its
number, from the remaining-steps file, so a model's tail cannot start a new
model or project requirement; otherwise the run stops as `needs-human`. At most
**2** amendments from inserted decision turns are made per run. The next one
stops at an approval wait showing the turn's deliverable path and its tail path;
if you approve it the amendment continues as your plan, and a run that cannot
continue unattended ends as `needs-human`. An amendment from your own answer is
not counted.

The per-turn **decision cap** is 2 insertions (a workflow spec can override it).
It counts *inserted* turns: every fork under `--decider=llm`, and under `human`
every fork routed to an inserted turn. A fork you answer inserts nothing and is
never capped, and the same turn may bring you a third and a fourth fork. The cap exists to stop an unattended run
from adjudicating in circles, which a run that needs your answer every round
cannot do — capping it would only mean your third legitimate fork comes back as
"cap reached" instead of being asked.
At the cap the run stops with `needs-human`, not `blocked`: two rounds that fail
to converge means the judgement is overloaded, and what is missing is your
judgement, not a capability. The decision cap and the recovery cycle cap are
counted separately, and both are charged to the turn that originated them — a
turn that owns a lettered sequence carries both counts, and **every turn added
to that sequence — a re-run, an inserted debug turn, an inserted decision turn
— spends from it rather than opening its own**. Without that a loop could mint
fresh budget every round simply by inserting a turn. A third count, per run
rather than per turn, bounds the amendments inserted decision turns make (see
above); it is separate from both.

A fork can also be raised by an *inserted* turn — a debug turn that finds
several candidate fixes, say. When that happens and the continuation is form
(b), what gets re-run is the turn that raised the fork (the debug turn), not
the original one; and that re-run consumes no recovery cycle — the recovery cap
counts failed cycles, and a fork is not a failure. What the round spent, if
anything, is a decision insertion — under `--decider=llm`, or under `human` when
the fork was routed to an inserted turn.

`--auto` does **not** override `--decider=human`: it skips only the initial
turn-plan approval, so a human-decided run still waits at its forks.

A permission denial is never a decision. A turn that reports `needs-decision`
after being denied is corrected to `blocked` by the same machine check that
catches a denied turn reporting `ok` — otherwise a wall would consume a decision
round, or worse, get adjudicated around.

## Turn watchdog

The status line only classifies turns that answer. A subagent can also stop
answering entirely — killed, interrupted, or simply hung — and no notification
ever arrives. The orchestrator cannot notice that on its own: it only acts when
something wakes it, so an answer that never comes is a wait that never ends.

So every turn is started alongside a **watchdog** (`scripts/watchdog.sh`) running
in the background. It wakes the orchestrator only when something has gone wrong,
reporting whichever comes first and then exiting — and that exit is the wake. If
the watchdog cannot start (its command is refused, or it exits at once), the
orchestrator stops that turn right away and ends the run `blocked`: a turn with
no time bound is never left running. The two wakes:

- the turn's **wall-clock deadline** passes — `TIMEOUT`;
- the subagent's transcript **stops growing** for the stall threshold — `STALL`.

The normal path is not one of them. A turn that finishes sends its own completion
notification, and the orchestrator stops the watchdog task at that point. The
watchdog deliberately does *not* exit when the deliverable appears: a subagent
writes its file and only then composes its reply, so leaving there would wake the
orchestrator ahead of the turn's own notification, and would leave that
reply-writing tail with no time limit at all — the undetected wait the watchdog
exists to prevent. It still watches the file, and both `TIMEOUT` and `STALL` say
whether the turn had written it. That is what makes a hung tail legible: the
deliverable is there and the transcript went quiet.

"Written during this turn" is load-bearing in that message: a file already sitting
at the watched path would otherwise look like this turn's output (a re-run writes
to its own path, `<turn key>-<mode>-attempt<n>.md`, but the check does not rely on
that). The watchdog therefore counts only a deliverable newer than
its own start; an older one is noted once in its trace as stale and never
reported as this turn's output.

The watchdog only reports; it never stops anything itself. On `TIMEOUT` or
`STALL` the orchestrator first checks whether a well-formed reply is already in
hand (it then classifies the turn by that reply). Otherwise it stops the turn,
watches the stop for at most 60 seconds, and classifies the turn `aborted`; the
turn runs again only if the restart gate allows it (see `aborted` above) —
exactly as for an unreadable reply. No failure is diagnosed, because a turn that
never reported gives nothing to diagnose.

Defaults are at the top of the script — edit them there:

| Setting | Default |
|---|---|
| Stall threshold | 600s |
| Deadline of a turn started without one | 3300s |
| Poll interval | 15s |

Each turn's deadline is the one its approved plan shows. It is decided from what
the turn must do, never from how long an earlier run took, and it is at most
3300 seconds; the orchestrator passes it to the watchdog, so the default applies
only to a turn started without one. A long tool call looks exactly like a hang
from outside — the transcript is idle either way — so a call that idles the
transcript for the whole stall threshold reads as a stall. The run index records
which check fired.
A re-run runs under the seconds on its judge's `ALLOW` line, which are the
aborted attempt's own deadline. An attempt that hits its deadline is never run
again: no judge is issued for it, and the run's report advises splitting its
step into smaller steps, each fitting its deadline.

The watchdog bounds time, not correctness. It can tell you a turn ran too long;
it cannot tell you a turn did the wrong thing.

## Workflow specs

A workflow spec supplies task-type guidance: a recommended sequence with stable
`id`, `mode`, `effort`, and `task` columns, plus the failure-policy caps. An
effort cell is either `(infer)` or one of `basic`, `pro`, and `ultra`; it never
names a model or establishes a general effort default for a mode.

A pin applies only when a numbered todolist step explicitly carries
`(workflow-step: ID)`. A bound `(infer)` row still uses final-instruction
classification. Without that metadata, every workflow row is guidance or a
warning only, and the turn uses inferred effort unless its own model or effort
metadata wins. Explicit model and effort always outrank a binding.

The skill ships two specs. Activate one with `--workflow=<name>` or by naming it
in the todolist. To add a spec for another task type, see
`WORKFLOW_SPEC_AUTHORING.md`.

- **`dev`** (`workflows/dev.md`), for development / implementation work
  (investigate → design → review → build → name the class → test → review →
  sync docs). Its Defect-fix clauses — a regression test that fails before the
  fix and passes after, whose pre-fix failure the review re-derives — reach a
  turn only when the todolist copies them into the text of a step that fixes a
  defect.
- **`research`** (`workflows/research.md`), for evidence-led research on a
  bounded question (method → gather → validate → reason → draft → challenge,
  with an optional second round for gaps the first one found). It also carries
  turn-facing evidence and scope policies, which reach a turn only when the
  todolist passes the spec file to that turn as an input.

## Run directory and artifacts

Each invocation creates one run directory at
`<ws>/tmp/runs/<YYYY-MM-DD>_<slug>/`, where `<ws>` is the directory the session
was started in (even if that is a worktree). A name already in use is never
reused: a suffix is added. The run never deletes the directory. It holds:

- `NN-<mode>.md` — one deliverable per turn, in order. Any turn inserted for
  turn `NN` — by either loop — takes the next free suffix letter, so a turn that
  goes through both reads as `05a-decision.md` → `05b-execute.md` →
  `05c-debug.md` → `05d-execute.md`. The mode is in the filename, so which loop
  produced which artifact is never ambiguous. A re-run after an abort writes
  `<turn key>-<mode>-attempt<n>.md` (`05-execute-attempt2.md`); the earlier
  attempt's files stay.
- For an inserted decision turn `<key>`, two more files beside its deliverable:
  `<key>-remaining.md`, which the orchestrator writes as the turn's input, and,
  only when the turn writes one, its tail file — its deliverable's name with the
  final `.md` replaced by `-tail.md` (`05a-remaining.md`, `05a-review-dev-tail.md`;
  after an abort, `05a-review-dev-attempt2-tail.md`). See "Decision loop" above.
- One set of files per attempt, named `<turn key>-<attempt>-…` (`05-1-deny.txt`,
  `05-1-stop.json`, `05-1-evidence.json`, `05-1-judge-prompt.md`,
  `05-1-judge.md`; on Pi's CLI route also `05-1-pids.json`, `raw/` and
  `sessions/`). Pi CLI messages are saved as UTF-8 with the file-writing
  tool before the short shell call, at `<turn key>-<attempt>-prompt.md`.
  Each attempt keeps its own file. The judge's short launch message uses
  `<turn key>-<attempt>-judge-launch-prompt.md`, distinct from the
  `…-judge-prompt.md` instructions produced by the judge gate. These files
  remain with the run; they are not created by a long shell heredoc.
- `index.md` — the canonical run index. It contains the human-readable plan and
  exactly one machine-readable JSONL block; nested or prose `index.md` files are
  not run indexes. Before delegation, that block starts with the contract and
  initial plan records:

  ```json
  {"record":"contract","version":"mo-delegation-v2"}
  {"record":"plan","id":"r0","replaces":null,"after_turn":null,"approval_ref":"ap1","contingency_policy_ref":"cp1"}
  ```

  An initial turn always uses literal `"kind":"planned"`; its mode is recorded
  separately and is never a kind value. It then writes a planned turn definition —
  the selection records where the model request came from, its wording and scope,
  and what it resolved to:

  ```json
  {"record":"turn","key":"03","plan":"r0","kind":"planned","step":2,"parent":null,"inherits":null,"inputs":[],"mode":"plan","effort":"ultra","effort_source":"inferred-effort","budget_refs":{"recovery_owner":"03","decision_owner":"03","restart_owner":"03"},"rebinds":null,"amendment_ref":null,"selection":{"source":"skill","request":"(default profile)","scope_ref":"input doc step 2","resolution_ref":"res-03","resolved_model":"opus","granularity":"harness-ref","thinking":{"state":"undisclosed"}},"dispatch_plan":{"route":"native-subagent","args":{"model":"opus"}},"deadline":1800}
  ```

  Only after a delegation call finishes or aborts does it append actual call
  evidence — the delegation record carries what the call actually carried:

  ```json
  {"record":"delegation","id":"d1","owner":"03","owner_kind":"turn","plan":"r0","approval_ref":"ap1","resolution_ref":"res-03","policy_ref":"perm1","route":"native-subagent","actual_selection_args":{"model":"opus"},"call_ref":"raw/03-1.jsonl","reported_model":"opus","reported_thinking":null,"deadline":1800}
  {"record":"attempt","turn":"03","attempt":1,"delegation_id":"d1","reported_status":"ok","effective_status":"ok","file":"03-plan.md"}
  ```

  `dispatch_plan` / `actual_selection_args` carry exactly one of model / effort /
  a fixed resolution reference; the actual one is what the call carried, never
  back-filled from the plan. `deadline` is the turn's approved deadline in
  seconds, and on a delegation the deadline the call carried; a re-run's is the
  previous attempt's, and the helper refuses a first call that differs from the
  approved deadline and a re-run whose deadline differs from the previous
  attempt's. The
  resolved model is never a tier. A run that stops
  before a call (an unavailable route, a changed resolution) records no delegation
  or attempt; a call that never started records its delegation with null reports
  and the attempt's effective status carries the classification (`blocked`,
  `stale-plan`, `aborted`). A split step may have several planned turn
  keys with the same numbered `step`, and an aborted retry adds the next attempt
  to the same turn. The index also records statuses, decision insertions,
  amendments, human-decision waits, and the check that caused an aborted retry;
  resolution, permission and approval details live in the run directory's
  append-only `approvals.jsonl` / `resolutions.jsonl` / `policy.jsonl`, referenced
  by the `*_ref` fields. A dynamic insertion rides the plan's approved
  contingency policy and carries a `derived` approval bound to it; its
  delegation references that derived approval.
  `scripts/delegation_plan.js validate` / `dispatch-check` / `audit` check the
  ledger's integrity — data consistency, not evidence authenticity. Run them
  with the run's three evidence files, since a rule whose evidence is missing
  is a violation, not a skip.
  It is an inspection index, not a resumable scheduler. Previous
  `adaptive-effort-v1` runs stay read-only.

These are runtime artifacts — they are not committed.

## What it does not do

- No rollback / checkpoint / worktree around `execute` turns — working-tree safety
  is your git hygiene concern. Commit or stash WIP before an autonomous run. The
  skill does not set a worktree up; one a run creates anyway is the run's own: it
  is kept, and its deletion is reported as pending, unless the run is complete (or
  you discard it) and a separate removal rule (`run_owned_worktree_removal`) is in
  force.
- No mid-**step** interruption and no resume scheduler. A `--decider=human` wait
  is not an exception: it happens at a step boundary, where every artifact is
  already written.
- No parallel run of turns that depend on each other or share a file or state.
  After a non-`ok` result no new turn starts; every turn already running is
  accounted for first, and its result is kept.
- No zero-decomposition — the todolist must be in the input.

Trust the run's **end state** (re-run the planned check), not a change-report's
claim about which file it edited; change-reports are self-attested.

## Related docs

- LLM-facing spec: `SKILL.md` (under `skills/orchestrator/`).
- Authoring a workflow spec: `WORKFLOW_SPEC_AUTHORING.md` next to this file.
- The bundled specs: `skills/orchestrator/workflows/dev.md` and
  `skills/orchestrator/workflows/research.md`.
