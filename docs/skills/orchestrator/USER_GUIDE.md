# orchestrator — User Guide

User-facing guide for the `orchestrator` skill: it reads a document that
already contains a **todolist** (a list of instructions) plus the context those
steps need, then runs each step as an isolated subagent turn tagged with a
role-mode `mode:` / `role:` header. The LLM-facing spec lives in this skill's
`SKILL.md` (under `skills/orchestrator/`). For authoring workflow specs, see
`WORKFLOW_SPEC_AUTHORING.md` next to this file. Work you ask for after a run
has ended is a separate **follow-up run** (see "After a run ends: follow-up
runs"). (Japanese version: `USER_GUIDE_ja.md`.)

## What it does

- Takes one document holding a todolist + related context.
- Each turn has one responsibility: it picks a **mode** (and optionally a
  **role**), assembles a prompt carrying that mode's NEVER/DO rules, and runs
  as **one isolated subagent turn** — as the run's default agent (`general-purpose`
  on Pi, the bundled `orchestrator-turn` on Claude Code) unless the step names
  another agent (see "Choosing the agent for a step"). A step is split when its
  mode, role, model, agent, authority, or deliverable changes; multiple files or tool
  calls alone do not split it. One mode — and at most one role — per turn; they
  are never mixed.
- Only **autonomous** modes are executed. Interactive modes are surfaced as
  suggestions for you to run natively, not executed; the item stays in the plan
  as a row marked `not run`.
- Each turn writes a deliverable file; later turns receive earlier files by path.
- A step can name the agent its turn runs as with `(agent: NAME)`. Before the
  plan is shown, the skill checks that the agent exists and records its tools;
  the plan table lists them, and an agent that is not found, or that has no
  tool to write the deliverable, cannot be approved (see "Choosing the agent
  for a step").
- The steps are your document's numbered list as written; an instruction with
  no list line is one step. With `--plan`, a **step-design child** decides them
  instead, from any input: a read-only delegation (the bundled agent
  `orchestrator-step-design`, tools `Read`, `Grep`, `Glob`) that either keeps
  your document's numbered list as written, giving a reason for each boundary
  between its lines, or writes the steps as `steps.md` in the run directory.
  The plan table shows the child's steps in full and each boundary's reason
  (see "How the steps are decided"). Either way
  the first plan keeps all the work your list asks for unless you narrow the
  scope. Work that needs a result from another step or a later run stays in the
  plan, with what it waits for stated; it is placed after everything that can
  run now.
- Independent turns form a **parallel group**, shown in the plan: neither needs
  the other's result, neither touches a file or shared state the other uses,
  and at most one `execute` turn in the group runs checks, git or installs (any
  other only edits the files the plan names for it). A group runs concurrently
  on a harness that runs separate subagent calls concurrently — Claude Code's
  background turns, and Pi's separate subagent calls (measured on a Pi
  Studio host, 2026-11-28) — and in order otherwise. When unsure, turns stay
  in order.
- Without `--auto`, every plan is shown as one **plan table**, drawn by a
  helper from the run's ledger and pasted unchanged (see "The plan table"). A
  presented plan waits, and runs when you ask for it to run (see "Running a
  presented plan").
- A run ends with its plan. After the last turn is classified and nothing is
  stopped, waiting or changing, a helper (`end-report`) prints one row per turn
  and says whether every step is done; no turn looks for unfinished work (see
  "How a run ends"). Afterwards, a request for an autonomous mode's work starts a new run with its
  own table and approval; anything else the session does as it would without the
  skill (see "After a run ends: follow-up runs").

Without `--plan` it does **not** break an unstructured task into steps: the
todolist must already be in the input, and its numbered list is the steps as
written. An instruction with no list line at all (a short request, say) is one
step; its turns are split from it by the usual rules. A text that has bullet
lines but no numbered line cannot be the steps as written: number the steps, or
launch with `--plan`. With `--plan` any input will do — a finished todolist, a
spec with no numbered steps, one instruction — and the step-design child decides
the steps; a `steps.md` regroups the work the input states and adds none. A
follow-up run's steps may also be built by the child on an active workflow
spec's recommended sequence when you ask for work and nothing you gave carries a
step list.

## When to use it

Point the skill at a design doc, plan, or handoff that contains a todolist and
ask to orchestrate / run / execute its steps mode-by-mode. Typical trigger:

```
Use orchestrator on path/to/plan.md
```

## Requirements — the Step 0 gate

Before generating anything, the skill gates the input and **rejects** it if:

- no instruction, step or todo is present, or
- steps are too vague to map to a mode, or
- the context needed to carry out the steps is missing.

An instruction with no list line is one step and passes the first point.
Whether the other two hold is the orchestrator's judgement, so the same input
can pass on one launch and stop on another. On rejection it names what is
missing and asks you to supply a sufficient todolist; when the second or the
third point rejected, it adds that a launch with `--plan` starts from a question
instead. It does not guess to fill gaps. A result that another step or a later
run will produce is a prerequisite, not missing context: that work stays in
the plan.

**With `--plan`** the first point still rejects. The other two are read over
your request as a whole — can the orchestrator tell what work you ask for, and
which — and lead to a question instead of a rejection: it names what is missing
and waits, with no run directory yet. Your next message is read as the answer
and continues the same launch, flags included; your launch message and your
answer are then copied into `request.md`, which the step-design child reads. If
the request still does not pass, it asks again. It does not ask how to divide
the work: the child writes an open point into the steps as a condition that
stops a step. Without `--plan`, only a follow-up run built on a workflow spec
has steps that no input lists (see "After a run ends: follow-up runs").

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
check does nothing there. What stops the skill inside a Claude Code child is
that the child has no `Agent` tool: the agent every turn runs as withholds it,
and a session without `Agent` stops `blocked` before it delegates anything. A
Claude Code child can still start a subagent through a skill that forks one
(`context: fork`); that path is not closed, and "Choosing the agent for a step"
records it as an accepted risk. A session that has `ORCHESTRATOR_DEPTH` set also
stops at once.

## Invoking it — flags

| Flag | Effect |
|---|---|
| _(none)_ | Present the turn plan and wait for your approval before executing; the approval is an execution command (see "Running a presented plan"). For an input whose plan already waits, presented, show that plan again instead of making a new one. |
| `--auto[=N]` | Run a plan without presenting it for approval — the first plan, and up to `N` plans made again because an answer changed the remaining steps (see "Decision loop"). `--auto` alone is `N` = 2; `--auto=0` lets only the first plan go ahead unapproved; without `--auto` every plan waits. This holds for what the plan already pins. A model or thinking resolution newly derived at run time (natural language, abbreviation, alias, prefix, series) still needs your explicit approval (the step-design child's own model included); headless, the run stops before starting and shows it. Steps the step-design child wrote (under `--auto` only in a plan made again, since `--plan` with `--auto` is `blocked`) ride it like your document's own: nobody reads them, and the prompt of each of their turns says so. A launch with `--auto` for an input whose plan waits presented runs that plan instead of making one (see "Running a presented plan"). These limits apply to a plan made again too. An approved run of the same todolist under `<ws>/tmp/runs/`, finished or not, stops it `needs-human` before the first turn (run it interactively, or from another workspace). A follow-up run never carries `--auto`. |
| `--plan` | Have the step-design child decide the steps from any input — a finished todolist, a spec with no numbered list, one instruction — and make the plan from them; a request too vague to plan gets a question instead of a rejection (see "Requirements — the Step 0 gate"). Then present the plan and stop, as without `--auto`: the plan waits in its run directory, and a later execution command runs it, in this session or, naming the run directory, in another (see "Running a presented plan"). With a plan already waiting for the same input, makes a new one in a new run directory. `--plan` together with `--auto` stops the run `blocked` before anything is written. Not carried to a follow-up run. |
| `--roles` / `--roles=always` | Infer and attach a fitting role to every turn. Default: no inferred roles, but a role explicitly stated in the todolist is honored. |
| `--workflow=<name>` | Load a workflow spec (`workflows/<name>.md`) as task-type guidance. A spec name declared inside the todolist is honored the same way. Default: no spec — run exactly as the todolist dictates. A follow-up run may also have its steps built on the spec's recommended sequence. |
| `--model=<ultra>,<pro>,<basic>` | A shorter way to write the model request you could give in the launch prompt as free text: three values by position (`ultra`, `pro`, `basic`), or one value for the whole run. See "Setting models with `--model`". Default: not given. |
| `--decider=human\|llm` | Who answers a `needs-decision` fork, whoever wrote the instructions it rests on. Default `human` — the run pauses at the step boundary and shows you the question. `llm` — an inserted `review-dev` turn answers. An answer only answers: it never writes steps. See the decision loop below. |

There is no `--agent` flag: name an agent per step with `(agent: NAME)`, or in
the launch prompt's own words (see "Choosing the agent for a step").

Flags use the `--` form on purpose — never `mode:` / `role:` colon-prefixes,
which the role-mode hook would capture. A `mode:<autonomous mode>` token in your
launch message is not a flag: it asks the session to do that work itself (see
"After a run ends: follow-up runs"), which a launch that asks for delegated
turns cannot carry, so the run stops `blocked` before the plan is approved and
quotes the token.

A follow-up run carries `--workflow`, `--decider` and `--roles` over from the
original launch (see "After a run ends: follow-up runs").

## Modes

**Autonomous** (executed as a subagent turn): `survey`, `plan`, `execute`,
`debug`, `review-process`, `review-dev`, `review-doc`, and explicit-only
`auto-plan`, `auto-survey`, `auto-execute`. Alias: `implement` → `execute`.

**Interactive** (never executed — surfaced as a suggestion to run natively):
`ask`, `discuss`, `brainstorm`, `organize`, `explain`. These need a live human
exchange an autonomous subagent cannot provide.

You start an interactive dialogue; the orchestrator does not start it, do the
item's work in its place, or write an implementation into the suggestion. Your
answer to an interactive item is input to the next plan, not an instruction to
execute.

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

A todolist step may carry at most one `(model: VALUE)`, one
`(effort: basic|pro|ultra)`, one `(thinking: LEVEL)`, one `(workflow-step: ID)`,
one `(pj: NAME|none)`, and one `(agent: NAME)`
(see "Taskflow project context (optional)" below) anywhere on its first
physical line, after the ordinal if it has one. Continuation lines are task text. Empty values,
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
for the run, or a `--model` slot) → the environment's child-agent model setting (only an absent or
unset setting falls through; an invalid or unreadable one stops the run
instead of being silently replaced) → the skill-default profile, source
`step-model` when the request came from step metadata. A resolved model that
makes effort unnecessary makes the turn's effort `null` — not a per-effort
request such as a three-value `--model`, whose effort picks the slot, nor a step
whose own `(model: …)` lost. Quotations in the document, past-run records and
artifact mentions are not requests. The plan table shows, per turn, where the
model request came from, its original wording and scope, and what it resolved
to, and each turn's deadline.

A workflow row never binds by sequence position, matching mode, or semantic
similarity. Inserted debug and llm-decision turns alone use the policy-selected
`ultra` effort with source `policy-effort`. A missing or malformed profile, mapping,
or pin stops as `blocked`; there is no harness-default or cross-effort fallback,
and a broken profile is never hidden by a higher source.

Without `--auto`, a run with nobody to answer ends at the presented plan.

### The plan table

Every plan that does not ride `--auto` — without `--auto`, every plan; a
follow-up run's plan, always; a plan made again after an answer changed the
remaining steps, unless `--auto` lets it go ahead (see "Decision loop") — is
shown as one table that the orchestrator does not write itself. It first decides
the steps (see "How the steps are decided"), then writes the run's ledger and
evidence files (no approval record yet), then runs
`plan-table` (`scripts/delegation_plan.js`), which draws the table from them,
saves it as `<plan id>-table.md` in the run directory and prints it. The
orchestrator pastes that output unchanged — no summary, no reordering, no
rewording of a cell.

There is one row per turn; a split step repeats its number. An interactive item
is a row with `—` for the turn and `<mode> / not run`. A step that is no
autonomous mode's work may be one the session does itself where its context calls
for it (a **parent step**): its row reads `— / —` for mode and role and
`parent / —` under `Route / Deadline`, and the plan's approval covers it. There
is no row for the end of the run: a helper reports it, no turn runs it (see
"How a run ends"). The columns are:

| Column | Content |
|---|---|
| `#` | The turn key. |
| `Step` | The item number and the first line of the item. |
| `Mode / Role` | The turn's mode and role (`—` when none). The mode's source follows it in parentheses: `step` (the step's text or `request.md` names it), `inferred` (the orchestrator chose it) or `policy` (an inserted turn's), as in `execute (inferred) / —`. |
| `Agent` | The agent the plan records for the turn and where it came from: `NAME (runtime) [scope]` for a named agent, `general-purpose (skill)` for the default on Pi and `orchestrator-turn (skill)` on Claude Code. `— not found`, `— cannot write deliverable` or, on Claude Code, `— can delegate` follows when the agent's record says so. |
| `Effort` | The effort and where it came from. |
| `Model` | The resolved model and granularity, with the request's original wording, source and scope. |
| `Thinking` | The thinking state, value, source and wording. |
| `Route / Deadline` | The delegation route and the turn's deadline. |
| `Project` | The turn's project and where it came from (`none (default)` without one). |
| `Group` | The parallel group's position; with no groups recorded, one turn after another. |
| `Split reason` | The reason for the boundary before the step, as the step-design child gave it (`deliverable: …`, `context: …`, `parallel: …`, `deadline: …`, `user: …`); a `parallel` reason adds `[same group]` or `[different group]` for its partner, the step whose number the reason begins with. `none needed (…)` where the document's marks or the workflow rows differ, `edited by the user` for a `steps.md` you edited, `—` for a first step and for a list taken as written without the child. |

Below the table the helper writes `Source:` (where the todolist came from; for a
session task, the link time and earlier runs; for steps the step-design child
wrote, its `steps.md`, the document they were written from and that document's
numbered-line count), `Same todolist:` (other run
directories under `<ws>/tmp/runs/` whose approved plan has the same todolist
text — for a `steps.md`, the text of the document it was written from — or
`none`; approving the plan with them listed is your go-ahead despite
them), `Agents:` (each named agent's definition, tools
and warnings; `none` when no turn names one),
`Ignored metadata:` (marks in an earlier run's deliverable that were not taken
as requests; for a `steps.md`, the document's marks that no step carries) and,
last, either `Steps:` for steps the child wrote (the block common to every step,
when there is one, then every step in full, since the table rows show only the
first line of each) or, for a document that carries a block common to every
step (see "How the steps are decided"), `Common to every step:` and that
block. The orchestrator then writes its own lines: `Failure & decision
policy:`, `Constraints:`, `Warnings:` and how to run the plan. `Warnings:` also names
a step that reports or records the result of a step that runs after it; the
step's text and number do not change, and the plan may place it later in the
`Group` column, which the table shows. `Warnings:` never says that part of what
a step asks for will not be done. If the plan cannot meet that part (a
permission, an input or a premise is missing), the part gets a step of its own,
or the orchestrator asks you about that one point before it shows the table.

`Same todolist:` compares the todolist's exact text, so the same work in other
words, the same Next Steps entered once as a named task file and once as the
session's task, or a run under another workspace, is not listed, and it does not say
whether a listed run is still going. If another run of the same todolist is
approved after the table was drawn (a concurrent session), the run stops
`needs-human` before its first turn and names that run; invoke again with the
same document to see it in the table.

The table is a copy for you to read. It carries no digest and does not bind
your approval to the plan. If you ask for a change before approving, the
changed plan is written into a new run directory and a new table is shown; the
one you saw is not edited. If the same message also approves ("run 2 and 3 in
parallel, otherwise approved"), the new table is shown with one sentence on what
changed and the run starts in the same reply, as long as the steps and their
text are the ones you saw and the only differences are the change you asked for
and what follows from it (turn numbers, groups, per-turn constraints); any other
difference — a new warning, a new run on the `Same todolist:` line, a model or
thinking choice that is not an exact match, a row or cell you did not ask for —
is shown and the run waits for you. A change to the steps themselves (merging,
splitting, rewording, dropping or reordering them) that you ask for in words is
made by the step-design child in the new run directory, shown in full under
`Steps:`, and always waits for your next message, even if the same message
approves; this costs one more round trip (see "Running a presented plan"). If `plan-table` refuses its input (a missing record
field, an item that matches no turn, a turn that appears on none or on more
than one project or group line, a named agent with no usable record), the run
stops `blocked` before approval — the
orchestrator does not write a table by hand instead. A plan that rides `--auto`
is not shown. Pasting the table is a prompt-level rule: the helper keeps
its own output complete, but nothing stops a parent from summarising it, and
the lines the parent writes below it can be left out.

### How the steps are decided

A step is the work of one child session. Each session starts from nothing,
reads its inputs, does the work and reports once, and each costs time and
context however small its work is. A document built in sections, or one that
lists a command per line, can therefore turn into dozens of turns if every
numbered line is a step.

Without `--plan` the steps are your document's numbered list as written, and an
instruction with no list line is one step: no child runs, no boundary reason is
asked for, and the `Split reason` column reads `—`.

Where your document's list is used as written, text before its first numbered
line is ordinary context, not part of a step, unless the first line there that
is neither blank nor a heading reads exactly `Common to every step:`. Then the
lines after it, up to the first numbered line, are rules common to every step:
every turn's prompt carries them, and the plan table shows them below its other
lines. A document that starts that way by chance gets that text copied into
every turn.

In four situations the steps are decided by the **step-design child** instead,
never by the orchestrator. It is one read-only delegation that the helper
`scripts/step_design.js` builds and whose reply it checks: planning, as a
`plan`-mode request is, done by a child instead of the orchestrator. It is not a
turn: the ledger does not hold it, it runs before the plan is shown, and no table
or approval stands in front of it. Its record is one `step-design:` line in the
run index; the orchestrator never reads the child's record or its reply file.

**When it runs.** Only in these four situations, each named to the helper by its
flag (exactly one; none, or two, is refused):

- `--plan` on the launch, whatever the input;
- a plan made again after an answer changed the remaining steps;
- a follow-up built on a workflow;
- a change to the steps that you asked for in words after a plan was presented,
  a plan made without `--plan` included.

Anywhere else the list is used as written: a launch without `--plan` or with
`--auto`, a follow-up whose list is yours or an earlier deliverable's, the
session task's Next Steps, and a plan made again after a `stale-plan` turn.

**What it decides.** The child does one of two things:

- **It keeps the document's numbered list as the steps** (when the list already
  fits), giving a
  reason for each boundary between the list's lines. The helper keeps those
  reasons in `split-reasons.md` in the run directory. A document with no
  numbered list (bullet lines only, say) cannot be kept this way: such a reply
  is not taken and costs the one launch again (below).
- **It writes the steps.** The helper saves them as `steps.md` in the run
  directory; neither you nor the orchestrator writes that file. Each step is
  complete enough for a child that has only that step and the files it names,
  covering all the work your list asks for and none it does not. Rules that hold
  for every step go once, before the list, under a first line
  `Common to every step:`; the plan shows that block at the top of `Steps:` and
  every turn's prompt carries it.

**A reason for every boundary.** Two steps are separated only for one of these
reasons, written on the first line of the step after the boundary as
`(split: deliverable|context|parallel|deadline|user)`, with a `split-reason:` line
right under it:

| Reason | What its `split-reason:` line holds |
|---|---|
| `deliverable` | `new: <name>; previous: <name>` — two different names. |
| `context` | Any text. |
| `parallel` | Begins with the number of the step it runs beside; a number later in the text does not count as the partner. |
| `deadline` | A number of seconds. |
| `user` | Words your request holds (`request.md` in the run directory), quoted in ASCII double quotes (`"…"`) or 「」; curly quotes, and a quote of white space alone, are refused. |

No reason is needed where the document's own marks differ between the two steps
(different `(model:)`, `(thinking:)` or `(agent:)` marks, different `(effort:)`
marks both taken from the document's steps) or the workflow rows differ
(different `(workflow-step:)` IDs). A difference of mode is no reason. The plan
table's `Split reason` column shows each reason. With an active workflow, a step
may carry `(workflow-step: ID)` for an ID the spec lists, and the same ID may
stand on two steps only when they are next to each other and a reason sits
between them.

**How it is launched.** Its model is effort `ultra`, resolved as a turn's is; a
resolution that is not an exact match needs your approval first, `--auto`
included, and a headless run stops `needs-human` and shows it. Its agent is the
bundled read-only `orchestrator-step-design` (tools `Read`, `Grep`, `Glob`; see
"Choosing the agent for a step"), checked once per invocation, before its first
launch: not found, or a
definition with other tools, stops the run `blocked` before approval, and it is
never launched as `general-purpose`, which has every tool.

- On Pi it is one `subagent` call with `contextMode: inherit` (the child gets this
  conversation, so a constraint you stated reaches it) and `nested: false`. It can
  mistake your last request for its own task; its reply then has no block and it
  is launched again once.
- On Claude Code it is a background `Agent` call under a watchdog. The child does
  not see the conversation, so the orchestrator writes a file in the run directory
  with quotations of your words and facts from this conversation that bear on the
  steps, and gives the child that file.

When the call ends, the helper reads the tools the child actually held from the
host's own record, before anything else, and takes no reply from a child that held
more than read tools (on Claude Code the host-added `advisor` is accepted). A reply
that is not taken for another reason costs one more launch, with the reason; that
launch repeats the first one's document, situation, decision file and workflow
spec (the helper refuses any other), and the launch after it is refused and the
run stops `needs-human`, naming the reply file. A child that held more than read
tools, or whose tools could not be read, stops the run `blocked`: the helper
records the refusal in its reply file and refuses to launch the child again, as
it does before the first launch's reply was read, when that child's tools were
never checked. Such a child may have written or delegated, so check the working
tree before anyone plans again.

You approve the table and the steps together, once. `Source:` gives the number
of numbered lines the document had, `Steps:` gives every step in full, `Split
reason` gives each boundary's reason, and `Ignored metadata:` lists any
`(model: …)`, `(thinking: …)`, `(pj: …)`, `(agent: …)`, `(workflow-step: …)` or
auto-* mark of your document that no step kept. The helpers check the form, not
the judgement: a reason of the right shape on every boundary, no heading inside a
step, none of those marks that the document does not carry, workflow IDs the spec
lists, and a step count that matches. Nothing checks that a reason is true, that
the steps keep all your work or the conditions that stop a step, or that they add
no work your document does not ask for; that is for you to check against `Steps:`
before you approve. The checks add work only to splitting, so they push toward
merging, and a step grouped too large can run into its deadline, which stops the
run `needs-human`.

Steps the child wrote in a plan made again ride `--auto` like your document's
own. Nobody reads them then, so the prompt of each of their turns says so: the
work your document asks for is approved, and work it does not ask for is not.
That makes a turn's child stop at added work only when it notices it; nothing
shows work that was dropped. In a plan made again, the document that sentence
names is the remaining-steps file, which does not hold work your answer added,
so a turn's child can read that work as not approved and stop `needs-human`
(not measured).

**What taking the list as written costs.** Without `--plan` a document with many
fine numbered lines gives as many turns, and one large instruction with no list
line runs as one turn, which stops `needs-human` if it cannot finish within its
deadline; regroup or split them with `--plan`. Running a spec with no numbered
list in several steps takes two messages, the `--plan` launch and an execution
command. Once a `--plan` plan for a finished list is presented, launching the
same input without a flag shows that plan again rather than making one that
takes the list as written. A `--plan` launch that stopped on a question leaves no
run directory; headless, the run ends there, as a Step 0 rejection does. If your
next message is read as a new launch instead of the answer, it loses `--plan`.

### Running a presented plan

A plan that does not ride `--auto` is presented and the turn ends: that is the
correct result even when nobody is there to answer, and no approval is written
for you. The plan waits in its run directory with its table file and a
*presented mark*, `<plan id>-presented`, which `plan-table` writes when it draws a
table for presenting. A `--plan` launch always ends here, after the step-design
child has decided the steps.

**The execution command.** The plan runs on a message of yours that asks to run
it:

- a reply to the presentation or to a re-showing, read as an approval is read;
- a later message in the same session that asks to run that plan;
- in another session, a message that names the plan's run directory, after that
  session has done its own harness check (a harness or workspace other than the
  plan's stops it `blocked`).

`--auto` in an execution command changes nothing: the approval is `user-plan`.
When the orchestrator cannot tell which plan a message points at, or whether it
asks to run one, it shows the plan again and waits. To run it, the helper
`start-run` writes the execution mark `<plan id>-started`; it refuses a plan that
was never presented, a second start, and a start after the document or `steps.md`
changed since the table was drawn, and `dispatch-check` refuses the first turn of
a run that has no execution mark.

**Launching again for the same input.** Before making a plan, the orchestrator
asks the helper `plan-state` whether a plan already waits for that input
(`state=presented`) and compares the launch settings recorded there with this
launch's: `--workflow`, `--decider`, `--roles`, `--model`, and the wording of a
free-text model, thinking or agent request. `--plan` and `--auto` are recorded
but not compared, so a plan a `--plan` launch made is shown again by a launch
without a flag and run by one with `--auto`:

- with no flag, it shows the plan again (a table that has changed makes the plan
  again in a new run directory);
- with `--auto`, it runs that plan as `user-plan`, with this launch as the
  approval; `--auto`'s own checks (an exact-match resolution, the stops of
  `plan-table --auto`) are not run again, and the run keeps that plan's own
  `auto:` line, which this `--auto` does not change: a plan that waits carries
  `auto: none`, so every plan made again from its run waits for your approval;
- with `--plan`, it makes a new plan in a new run directory.

`state=none`, or other launch settings, means no plan waits, so a new one is made;
`state=edited` means you edited its `steps.md` (below).

**Asking for a change.** A presented plan is never edited; a change is a new plan
in a new run directory, presented again unless noted here:

- You ask in words for other steps: the new directory's `request.md` holds the
  earlier run's `request.md` followed by your request, both unchanged, and the
  step-design child is launched there with the presented table as a file it
  also reads, even when the first plan went without the child. The plan is
  presented and waits for your next message, even if the same message approves.
- You edited the plan's `steps.md`: it is copied into a new run directory with
  `step_design.js copy-edited` (the table says `edited by the user`; no boundary
  mark or reason is checked, its form included, while the other checks of a
  `steps.md` still apply) and the plan is made from that copy, then compared with
  the presented one by `plan-compare`, which compares every field of each turn
  but its text and its plan id. When the two differ only in the text of
  their steps, the message that asked to run is the new plan's execution command
  and the run starts in the same reply; otherwise the differences are listed, the
  plan is shown and it waits.
- The input document changed: the plan is dropped, made again from the start and
  presented.
- You designate work for the session itself (see "After a run ends: follow-up
  runs"): the plan stays unapproved, and a later execution command can still run
  it.
- Any other change: the rule above, in "The plan table", for a message that also
  approves.

What this does not guarantee: the presented mark shows that a table was drawn for
presenting, not that you read it, so a re-showing answered with an approval runs
the plan however it was presented, and a declined plan is shown again. Whether a
message is an execution command, and whether the launch settings match, is the
orchestrator's reading. A session that dies after `start-run` leaves a plan that
never runs; it is made again.

### Setting models with `--model`

`--model=<ultra>,<pro>,<basic>` is another way to write the model request that
the launch prompt can carry in free text. It adds no new rule: each value is
handled as that text written in free text would be — the same name matching,
the same approval, the same `--auto` limits.

```
orchestrator --workflow=dev --model=gpt-6.2-sol,sonnet,haiku
orchestrator --model=gpt-6.2-sol:xhigh,gpt-6.1-terra:xhigh,gpt-6-luna:high
orchestrator --model=sonnet
```

| Values | Meaning |
|---|---|
| Three | By position: `ultra`, `pro`, `basic`. Each turn uses the value of the effort it was given. |
| One | The whole run: all three efforts get that value. |
| An empty slot (`a,,c`) | No flag request for that effort; it falls to the lower sources (the environment's setting, then the skill's profile). |
| Two, four or more, or none (`--model=`, `,,`) | Invalid: the run stops `blocked` before plan approval. |

The orchestrator does not count positions itself: `scripts/split_model_flag.js`
splits the text and returns the three slots exactly as written. It does not
check that a name exists; the host's resolver does that, as for free text.
A flag slot is recorded as a runtime request: `selection.source` is `runtime`,
and `scope_ref` is `invocation:--model:<effort>` (three values) or
`invocation:--model:run` (one value, with the effort `null`). A `(model: …)` in
the input document loses to the flag; a step it loses on still gets its effort in
the usual order. A flag together with a free-text model request in the same
launch prompt is invalid and stops `blocked` before approval, whether or not
they name the same target. Writing the values in the wrong order is not
detected: only the plan table shows which model each effort got, and under
`--auto` nobody sees it.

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

A model request can also carry thinking as a suffix, in a `--model` value and in
free text alike. When the text after the last `:` is exactly one of the levels
above (`gpt-6.2-sol:xhigh`), it is read as the model before the colon plus a
runtime thinking request at that level, matched `exact`, with the model
request's scope. Any other `:` is part of the model name (an id such as
`vendor:model-v2` stays whole). On Claude Code a suffixed request is a runtime
thinking request, so it blocks before approval; a value without the suffix is a
model request only.

Under `--auto`, both model and thinking resolutions must qualify as exact.
Interpretation (e.g. “think deeply” at launch, or a model alias, abbreviation,
prefix or series) always needs explicit approval of scope and target. Headless,
that run stops `needs-human` before starting and shows you the resolution.

### Choosing the agent for a step

By default a turn's child runs as the run's default agent: `general-purpose` on
Pi, the bundled `orchestrator-turn` on Claude Code (see "Claude Code: the
default agent" below). To run a step's turn as another agent, write `(agent: NAME)` on the step's first physical line, next to
the other metadata, or name the agent in the launch prompt, for the whole run or
for a step. An empty or repeated `(agent: …)` blocks the run before approval, and
steps that need different agents are separate steps. The agent is chosen apart
from the model and the thinking.

- **Priority.** An agent the launch prompt names, then an `(agent: NAME)` in the
  input document you designated, then the run's default agent. No host publishes
  a setting that selects a child's agent, so that step is absent and is not looked
  for. There is no `--agent` flag.
- **Checked before approval.** For the run's default agent where it is not
  `general-purpose` (every Claude Code run) and for every other agent a turn
  names, the skill checks that it exists and records its definition before the
  plan is shown (under `--auto`, before anything is delegated), once per agent
  and scope.
  - On Pi it asks the host's `delegation_contract` `resolve` for the agent with
    `agentScope: both`. A project agent is used only where the host judges the
    workspace trusted; otherwise the host falls back to the user agent, and the
    plan says so under `Warnings:`. The host returns the agent's source (`user`,
    `project`, or the built-in `general-purpose`), definition file, `tools:` and
    `disallowedTools`, declared `model:` and trust state. A host build that
    predates this (the pi-extensions change `c87db96`) returns none of it: the
    agent exists but its tools are unknown, and the table warns of that.
  - On Claude Code the skill reads the agent listing that the session's system
    messages carry (`<type>: <description> (Tools: …)`). It shows a type's tools
    and nothing else about the definition.
- **What the table shows.** The `Agent` column names the agent and its scope. The
  `Agents:` line gives, per agent, its definition source and file, `tools`,
  `disallowedTools` and declared `model:`, plus warnings: tools unknown, no write
  tool or shell, a declared model that is not the turn's resolved one. On Claude
  Code only the tools are known.
- **What stops approval.** An agent that is not found, an agent whose known
  tools hold no write tool and no shell (it cannot write the turn's deliverable),
  and, on Claude Code, an agent whose record does not show `Agent` withheld (it
  can start a subagent; the built-in `general-purpose` is one). The plan is shown
  with the reason and offers no approval; answer with another agent or the
  default, and the changed plan is written into a new run directory and shown
  again. `dispatch-check` refuses those turns too. An agent whose tools
  are unknown, or whose declared model differs from the resolved one, is a
  warning for you to weigh and does not stop approval.
- **The model stays the plan's.** The call carries the model the plan approved,
  and neither harness lets an agent's own `model:` replace it. The declared model
  is shown so a mismatch is visible, not so it is applied.
- **Under `--auto`.** No table is shown, so the skill runs `plan-table --auto`
  itself; the helper exits 1 when an agent is not found, cannot write the
  deliverable, can start a subagent on Claude Code, or declares a model that is
  not the turn's, and the run then stops before any delegation, as `needs-human`.
- **Inserted turns.** A recovery `debug` turn and a decision turn run as the
  run's default agent, whatever agent the turn they follow ran as. A re-execute
  turn and a decision re-run carry the agent and scope of the turn they run
  again. The restart judge keeps its own template and runs as the run's default
  agent; no code checks the judge's agent.
- **Claude Code: the default agent.** The skill bundles
  `subagents/orchestrator-turn.md`, which inherits every tool a subagent gets
  except `Agent`, so a turn cannot start a subagent through the `Agent` tool. The
  run records it as `default_agent` in its contract record. It is in the agent
  listing only after you link it into your user agents directory and start a new
  Claude Code process (definitions are not reloaded in a running one):
  `ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-turn.md" "$HOME/.claude/agents/orchestrator-turn.md"`.
  Without it the plan cannot be approved, and the skill tells you so. A step that
  names another agent on Claude Code needs a definition that withholds `Agent`
  (`disallowedTools: Agent`, or a `tools:` list without `Agent`); the built-in
  `general-purpose` cannot be named there.
- **Claude Code: what is not closed.** The Skill tool stays available to a turn
  on purpose, so a turn can call a skill whose frontmatter has `context: fork`;
  that starts a subagent which is `general-purpose` unless the skill names an
  agent, and it holds `Agent`. This is an accepted risk, not measured. A turn's
  `claude -p` from a shell, `SendMessage` and an MCP tool that starts an agent
  are not covered either. Whether the agent listing shows the default agent's
  `disallowedTools` as an exclusion has not been measured: if it does not, the
  default agent is refused and no run starts.
- **The step-design agent (both harnesses).** The skill bundles a second agent,
  `subagents/orchestrator-step-design.md` (tools `Read`, `Grep`, `Glob`), for the
  step-design child (see "How the steps are decided"). Link it into each
  harness's user agents directory. On Claude Code, as for the default agent:
  `ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.claude/agents/orchestrator-step-design.md"`.
  Pi reads user-level agents from `agents/` in its own agent directory
  (`~/.pi/agent` by default; `PI_CODING_AGENT_DIR` or `--agent-dir` moves it):
  `ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"`;
  with the agent directory moved, both paths start there instead.
  It is checked once per invocation, before the child's first launch (a run that
  takes your list as written never checks it), and no `agent` record is written for it: the
  ledger does not hold that child. On Claude Code its listing line must show
  `(Tools: Read, Grep, Glob)`; on Pi the host's `resolve`, asked with user scope
  (the scope the child's launch carries), must return exactly those
  tools (`Glob` read as `find`). No line, `Unknown agent`, or other tools stops the
  run `blocked` before plan approval, and for a missing agent the skill gives you
  that harness's link command.
- **Restricted metadata.** `(agent: …)` is treated like `(model: …)`, `(thinking:
  …)` and `(pj: …)`: in an earlier run's deliverable used as a follow-up
  input it is ignored and listed on `Ignored metadata:`. The marks on a step of
  the remaining-steps file a plan made again starts from are the original
  document's, and no step adds one.

What this does not cover, and two limits of the Claude Code side that are accepted
rather than open work:

- On Claude Code the agent types and their tools are read from the system-message
  listing, not from the `Agent` tool's description, and by the orchestrator: no
  code checks what it read, and a listing the host filtered shows less.
- On Claude Code the frontmatter keys that widen a child (`permissionMode`,
  `hooks`, `mcpServers`) are not in that listing. The `Agents:` line cannot show
  them, and your approval does not cover them. The skill does not read agent
  files to find them.
- On Pi an agent's `extensions:` is not shown: the host's `resolve` does not
  return it.
- The record is a copy made at planning. A definition that changes before the
  call is not detected.
- An agent whose own text dictates its output form (for example, only a JSON
  block) can break the status-line contract, and its turn is then `aborted`. No
  check sees this beforehand.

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
it came from. Every turn's project is fixed when the plan is built: the plan table's
`Project` column shows each turn's project and its source (`invocation`, `step`,
`session`, or `default`), and the run index carries `taskflow-pj:` prose lines
above its JSONL block, written when the plan is written. If the session's project
changes mid-run, the plan does not change; the run notes the change in the index
and in the report of the run's end. To change a turn's project, ask for the
change before you approve the plan: the changed plan is a new plan in a new run
directory. Once approved, the run's plan does not change, so running a turn
with another project after that is a follow-up run.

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

When you invoke the skill with no input document and no text that states the
work, and the invoking turn's `[Progress Session]` header has a non-empty
`current_project=`, the run takes its todolist from the `## Next Steps` section
of the task this session is working on. Text that states the work is the
invocation's own todolist (one step when it has no list line), and the task's
Next Steps are not used. Flags alone state no work, and neither does text that
only points at or narrows the task's steps ("run the next steps", "only the
tests"); text that narrows them narrows the items. Without that header, an
invocation that carries no instruction is rejected at the Step 0 gate.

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
- **The steps.** Each top-level list item of the section is one item of the
  list, with its indented lines, and that list is the steps as written, as for a
  document; with `--plan` the step-design child decides, as for a document,
  whether it is the steps (with a reason for each boundary) or writes a
  `steps.md` from it. The task file is the run's input document, and
  every turn gets its path; the step metadata rules apply unchanged. The run directory's slug is
  the task file's name without its leading date.
- **Already run.** The plan table's `Source:` line shows the task file, the time
  of its newest link and the earlier runs of the same steps (for this the run
  saves the `--next-steps` output as `next-steps.json` in its run directory).
  If a run index already records the same task file with the same Next Steps
  (same sha256), the plan says so and names that run. Under `--auto` the run
  stops there instead, as `needs-human`, since nobody would see the warning;
  otherwise `--auto` works as usual. A run records this (a `taskflow-task:` prose
  line above its JSONL block) only once its plan is approved, so a run you
  stopped at the presented plan does not count, and neither does a run you
  started by passing the task file as a document. The earlier runs `Source:`
  names also appear on `Same todolist:`, except one too old to have a source
  table (`<plan id>-task-sources.json`).
- Finding the task runs `scripts/taskflow_pj.js --next-steps` on `node`. The
  skill itself says nothing about writing to the task file — its body, its
  `@log` or its `## Next Steps`: what the session records there follows your
  taskflow rules and the context the session holds, as it would without the
  skill. A turn does not receive those rules; its prompt says only that the
  project's tasks, progress and notes are kept by the session.
- A follow-up run does not take its todolist from the task's Next Steps by
  itself; name the task file to use it (see "After a run ends: follow-up
  runs").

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
  at the first abort. A re-run does not consume the cycle cap. On Pi no stop
  can be confirmed, so every abort stops the run; before it does, a script
  copies the turn's last reply, as it was, from the child's session into
  `<deliverable name>-last-reply.md` (`(no reply)` when there was none), and the
  stop report carries a `child-record:` line naming that file and its state. Nothing runs the turn again: ask for a follow-up
  run if you want it run again.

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
records, and names that deliverable. Approving the continuation is a follow-up
run that takes that deliverable as an input (see "After a run ends: follow-up
runs"). The rule rests on the orchestrator's own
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
step does not re-run it: the remaining steps are planned again (see below).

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

Who answers depends on `--decider` alone, whoever wrote the instructions the
fork rests on. An answer only answers: it never writes steps.

- **`llm`** — an extra `review-dev` turn is inserted to adjudicate. It
  gets the deliverable of the turn that raised the fork (which may itself be an
  inserted debug turn), the plan if there is one, **the input document**
  (what a fork should be decided *toward* is the run's purpose, which lives only
  there), and a **remaining-steps file** the helper (`remaining-steps`) writes
  just before inserting it — the steps of the current plan not done (a step is
  done as "How a run ends" counts it), the step the fork came from always among
  them, in `<run dir>/<decision turn key>-remaining.md`, after the plan's block
  common to every step when it has one. A step is listed as written and, when
  some of its turns are done, followed by an `Already done:` line naming the
  deliverable that stands and the record that settled it. The turn must record exactly
  one option with the reason. It may pick an option the request did not list, saying so. It
  writes no revised list of steps. It ends its reply with one line the
  orchestrator reads, directly above the status line:
  `adjudication: work-state=<complete|stopped>; option=<listed|unlisted>; plan=<unchanged|changed>`,
  where `plan=changed` says the option it picked changes the remaining steps.
  The orchestrator does not read the turn's deliverable, so that line is what
  carries the decision to it. The turn must *refuse* to decide
  anything irreversible or outward-facing, or anything that changes what the run
  is for — those come back to you as `needs-human`.
- **`human` (default)** — every fork comes to you, a fork between instructions
  a model wrote included; the Question names where each side comes from, which
  is what tells you how they came to disagree. No turn is inserted: the run
  stops at the step boundary and shows you the question and the deliverable
  path; your answer is written into the decision record and the run continues.
  While the wait is open, input that is neither an answer nor a request for
  work (a question, a complaint) gets a reply and the wait stays open. A reply
  that cannot be read as choosing one option — a listed one, or one you state —
  is not an answer: the options are shown again and the wait stays open. In a
  non-interactive run (`claude -p` and the like) nothing can answer a fork shown
  to you, so the run simply ends, with the request preserved on disk for you to
  restart from.

The first question is whether the answer changes the remaining steps. It does
when the option chosen is a listed one whose *Impact on remaining steps* is not
`none`, when it defers or replaces the turn that raised the fork, or when it
asks for autonomous-mode work the plan does not hold. Where you decided, the
orchestrator reads that from the request and your answer; where an inserted turn
decided, from the `plan=` of its `adjudication:` line. If the answer does change
the remaining steps, the plan is made again (below). Otherwise the run
continues one of two ways, read off the `Work state` field rather than guessed:
**`complete`** with a listed option → the deliverable stands and
the decision evidence is added to the following turns' inputs; **`stopped`**, or
an unlisted option was adopted → the raising turn is re-run. Its parent is the
inserted decision turn where one decided, and the human decision record where
you did. In both cases it retains the raising turn's model routing. The re-run
also gets a small file that a script writes from the raising attempt's own
record: its last reply, verbatim, and the Decision request it raised
(`<deliverable name>-last-reply.md`). On Pi it reaches the child through the
call's `handoff`, and on Claude Code as a paragraph of the prompt. The
orchestrator itself never reads it. A Pi child whose session lived only in
memory leaves no record, and its re-run goes without the file.

Where an inserted turn decided, the orchestrator takes the Work state and
whether the option was listed from that turn's `adjudication:` line; where you
decided, from the request and your answer. If an inserted turn's `ok` reply has
no well-formed `adjudication:` line directly above its status line, the run
stops as `needs-human`. Nothing is guessed.

**Making the plan again.** An answer that changes the remaining steps, or a turn
left `stale-plan` (the model resolution changed when the turn was about to
start), stops that run at the step boundary: nothing more is delegated in it, a
re-run included. Once your answer is recorded and the session has done what it
asks, the helper `plan-change` marks the run (`plan-change.json`) and writes the
plan's steps not done, as the remaining-steps file above lists them (the step
`<key>` belongs to always among them), in plan order, as `<key>-remaining.md`,
`<key>` being the decision record's, the decision turn's or the stale turn's key. The marked
run's ledger is never extended or edited, and none of its turns is replaced or
rebound. The next plan is made in a **new run directory** whose index names the
marked run on `continues:`, by the road the first plan took: steps, then turns,
then table. Its input document is the remaining-steps file, which the
orchestrator reads in full. After an answer the step-design child is launched
with the decision (your decision record, or the
decision turn's deliverable), the raising turn's deliverable and the stopped
run's input document as files it also reads; it changes what the answer changes,
keeps the work of the raising turn left `stopped` unless the answer drops it, and
replies with the steps, which the table shows in full under `Steps:`. The
orchestrator does not read the decision turn's deliverable. After a `stale-plan`
turn the steps do not change, so no child runs and the remaining-steps file's
list is used as written, its block common to every step carried as any
document's is (see "How the steps are decided"). A
`(model: …)`, `(thinking: …)`, `(pj: …)` or `(agent: …)` on a step of the
remaining-steps file is the original document's, and no step gains one.

**Approving the new plan.** `plan-change` prints `auto=yes` or `auto=no`. With
`no`, the table is shown and waits for your approval, and the new run's first
delegation is refused without it; a `stale-plan` cause is always `no`, and
`Warnings:` names the resolution that changed. With `yes`, the plan may go ahead
unapproved, as an `auto-invocation` approval quoting your `--auto` text, unless
another `--auto` limit stops it: a model or thinking resolution that is not an
exact match (the step-design child's own model included), or an agent that is
not found, cannot write the deliverable, can delegate or declares another model.
Where a limit stops it, it waits as with `no`. Steps the step-design child wrote
ride `--auto` like the document's own, so a plan made again with changed steps is
not held back for that. Code, not the
orchestrator, counts the plans made again unapproved across the runs of one
invocation, from the `auto:` line of the first run's index, where the
orchestrator copies your `--auto` word; approving a plan after the count ran out
gives none of it back.

The per-turn **decision cap** is 2 insertions (a workflow spec can override it).
It counts *inserted* turns: every fork under `--decider=llm`. A fork you answer inserts nothing and is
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
fresh budget every round simply by inserting a turn. A third count, across the
runs of one invocation rather than per turn, bounds the plans made again
unapproved (`--auto[=N]`, see above); it is separate from both.

A fork can also be raised by an *inserted* turn — a debug turn that finds
several candidate fixes, say. When that happens and the continuation is form
(b), what gets re-run is the turn that raised the fork (the debug turn), not
the original one; and that re-run consumes no recovery cycle — the recovery cap
counts failed cycles, and a fork is not a failure. What the round spent, if
anything, is a decision insertion, under `--decider=llm`.

`--auto` does **not** override `--decider=human`: it skips only plan approval,
so a human-decided run still waits at its forks.

Answering a fork shown to you continues the same run — unless the answer changes
the remaining steps, when the plan is made again (above) — and the session then
does what your answer asks of it in its own context before going on; the
decision record defers none of it. A request for a new autonomous mode's work
after a run is not an answer to a fork: it is a follow-up run (see "After a run
ends: follow-up runs").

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

## How a run ends

A run ends with its plan. Once the last planned turn or parent step has been
classified and nothing is stopped, waiting or changing (a stop, a decision wait,
a plan change), nothing more runs: there is no closing turn, and no turn looks
for unfinished work. The orchestrator then runs the helper `end-report` and
pastes its output unchanged:

- a table with one row per turn of each item of the plan — `Item`, `Step` (the
  item's first line), `Turn`, `Record` (the record that decides the step),
  `Status` and `Deliverable`; an interactive item is one `not run` row;
- a last line, `OK end-report state=<ended|stopped> items=<n> done=<m>`.

A step is done when its last record is a turn whose last attempt ended `ok`, or
your decision record. `state=ended` means every step is done and the run's plan
was not changed; only that ends the run, and a follow-up run, and the deletion
of a worktree the run owns, rest on it. `state=stopped` — a step not done, or a
plan change marked — is not an end. The helper exits 0 in both states; exit 1
means the run cannot be read as ended.

The report adds what the session did itself in this run and what became of any
worktree the run owns. It lists no remaining work and drafts none: more work is
a follow-up run (see "After a run ends: follow-up runs"). A run that stopped
`needs-human` or `blocked`, or whose plan changed, is never continued, whatever
turns its ledger still holds. At the end the session may read deliverables only
to copy values into a record its own context asks of it (a taskflow rule, say),
never to decide how the run goes on.

This holds at the prompt layer in part, and `end-report` reads the ledger only.
It counts a step done on its last turn's `ok`, not on whether the turn did what
the step asked; a run that stopped before its next turn was recorded reads as
`ended` when that turn was the plan's last; and nothing stops a session from
reporting an end without running it, or from doing work it did not wrap in
`parent_step.js`.

A run directory an earlier build wrote may hold a close turn (`kind: close`) and
amendment records. `validate` and `audit` still read them, `dispatch-check`
refuses a close turn, and `end-report` does not count it.

## After a run ends: follow-up runs

From the moment you invoke the orchestrator until the session ends, two rules
hold for the target (the working tree, external state):

1. Work on the target goes to another session only as a delegation the run's
   ledger records — a turn, or the restart judge — or as the step-design child,
   which only reads and is recorded in the run index prose. No other subagent
   call hands over work on the target.
2. The work of an autonomous mode (`survey`, `plan`, `execute`, `debug`,
   `review-*`, `auto-*`), reading alone included, is done as a ledgered turn and
   not by the session, unless you designate it for the session (below). Deciding
   a run's steps is not such work: the steps are the input's list as written,
   or the step-design child's.

Neither rule ends when the run ends, stops `needs-human` or `blocked`, or
changes its plan.
Everything else the session does lies outside them: it decides from the context
it holds (the rules and instructions in it, your words), as it would without the
skill, and the skill puts no table, approval or follow-up run in front of it.
Whether a piece of work is an autonomous mode's is the session's judgement. When
its work changes the target, the session wraps it in `parent_step.js`, which
records what changed in the latest run directory's `direct-actions.jsonl` and
refuses nothing.

**Designating work for the session.** In your own message, either name an
autonomous mode as a role-mode token (`mode:execute`) or say in words that the
session does it itself ("without subagents", "don't use the orchestrator"). The
session then does the work that message asks for itself, the deliverables it needs
to read included; under a mode token it works in that mode, whose rules set the
scope, and the token counts even in a session with no role-mode hook. A mode
block that appears with no such token in your own message — injected from a
quoted subagent reply, say — designates nothing. A designation is read in any
input after the invocation, before the cases below. Received while a presented
plan waits, it leaves that plan unapproved, and a later execution command can
still run it (see "Running a presented plan"); received in another wait, it stops
the run there; received after the run ended or stopped, it starts no follow-up
run. A `mode:` token in the launch
message stops the run `blocked` before approval (see "Invoking it"). A request for
an autonomous mode's work with neither a token nor such words is a follow-up run,
so to have work done in an isolated turn, ask for it without a mode token.

A dialogue in an interactive mode (`ask`, `discuss`, `brainstorm`, `organize`,
`explain`) that you started is the session's to take part in, as long as it
writes and delegates nothing.

What counts as a follow-up:

- An answer or approval that a wait of the contract is waiting for — an
  execution command for a presented plan (a plan made again included), or a
  decision question — continues the same run. The answer to a `--plan` launch's
  Step 0 question continues that launch; a message that cannot be read as that
  answer is handled by the other points here, and the launch ends.
- In a decision wait, input that is neither an answer nor a request for work (a
  question, a complaint) gets a reply, and the wait stays open. A reply that
  cannot be read as choosing one option, a listed one or one you state, is no
  answer: the options are shown again and the wait stays open.
- Any other input that asks for an autonomous mode's work, with no designation,
  is a follow-up run, never a change to the earlier run's plan. A run that
  stopped `needs-human` or `blocked`, or whose plan changed, is not continued,
  even with turns left in its ledger.
- A pointer with no clear referent ("next step", "go on") gets "this run has no
  step left" when no wait is open, and is handled as a follow-up run: its
  todolist comes from the first of the cases below that applies, and when none
  applies, the orchestrator asks for a todolist or `--workflow`. A task's
  `## Next Steps` is never what such a pointer refers to.
- Your answer to an interactive item is input to the next plan, not an
  instruction to execute.
- After a steer stopped a turn, "continue from the deliverable's progress" is a
  follow-up run that takes that deliverable as an input.
- Input that invokes the orchestrator again with its own launch prompt, or any
  input after a stop that left no run directory (other than the answer to a
  `--plan` question, above), is an invocation, not a
  follow-up run: everything from Step -1 on applies as written, its own flags
  count, nothing is carried, and no `continues:` line is written; the two rules
  above still hold.

A follow-up run:

- gets a new run directory and a new plan `r0`, and writes nothing into the
  earlier run's ledger. Its index carries `continues: <earlier run directory>`;
  that line is the only link between the two. Earlier deliverables reach it by
  path;
- does not run Step -1's probe again: it reuses the harness, depth, child-check
  `scope`, workspace and helper paths, and records them in its own index. It
  reads the route's availability once more for itself and resolves models anew;
- takes its session project from the `[Progress Session]` header of the turn that
  carries the follow-up input; nothing is carried over from the earlier run;
- carries `--workflow`, `--decider`, `--roles` and the original launch prompt's
  model, thinking and agent requests (`--model` and free text alike for the
  model). A model,
  thinking or agent request in your follow-up replaces the carried one for that
  run.
  `selection.scope_ref` reads `carried:<original scope_ref>` for the carried
  request and `followup:<scope>` for the follow-up's own; the table shows the
  original wording; an agent request is not part of `selection` and has no
  `scope_ref`. The rule that a `--model` flag together with a free-text
  model request is invalid covers one launch prompt only, not a carried request
  against a follow-up's;
- never carries `--auto`: its table is always presented and needs your
  explicit approval. (A plan made again after an answer is not a follow-up run;
  see "Decision loop".)

Its todolist comes from the first of these that applies:

1. **You supplied one** (a document, the name of a task file, or text that states
   the work — with no list line at all it is one step, in your own words, saved
   unchanged as `input-todolist.md`; text that refers to earlier work instead of
   stating it, such as "go on", "implement it" or "do the steps in 03-plan.md",
   is not one): handled as for an invocation, Step 0 gate
   included.
2. **A deliverable of the earlier run holds a numbered step list.** The one you
   name, or else the deliverable of the earlier run's last `plan` turn that ended
   `ok`, becomes the input document. The orchestrator reads a candidate only to
   see whether it has a numbered list and under which heading, then reads the
   one it names in full as an input document. The list is counted as in any
   document: outside code fences, an unindented line starting `1.` or `1)` opens
   an item, and the section runs to the next heading of the same or a higher
   level. A `(model: …)`, `(thinking: …)`, `(pj: …)`, `(agent: …)` or auto-* mode in such a
   document is not taken as a request; the table's `Ignored metadata:` line
   shows it. The list is taken as written, as an invocation's is without
   `--plan`; ask in words for other steps once the table is shown, and the
   step-design child decides them.
3. **No input carries a step list.** Only when you asked for work ("go on",
   "implement it") or for a step table, and a workflow spec is active, the
   step-design child builds the steps on the spec's recommended sequence. Your
   request, saved unchanged as `request.md` in the run directory, is its
   document. The steps take up the rows after those the earlier run covered (the
   orchestrator gives the child a file naming those rows: they follow from the
   `(workflow-step: ID)` marks of the earlier run's items when they carry them,
   otherwise the orchestrator judges and says so under `Warnings:`). Each step
   carries `(workflow-step: <id>)` and the earlier deliverables reach each turn by
   path; the child reads no deliverable of the earlier run, and it follows the
   spec's own guidance for steps built this way (`dev` keeps an implementation one
   step; `research` follows its rounds rather than the table row by row). The
   spec's Defect-fix clause is copied only when your request says the work is a
   defect fix; otherwise it is left out and `Warnings:` says to add it for a
   defect fix. The steps count as your work once you approve the table. With no
   active spec, nothing is built: it asks for a todolist or `--workflow`. When
   steps must follow the content of a design, the design is the document when
   it holds the step list (case 2), or, for steps built on the workflow, a file
   the step-design child also reads.

In every case the table is presented and waits for an execution command; nothing
but the step-design child is delegated before it.

A plan presentation or a stop report promises no work outside the plan: an
interactive item is listed as an item only, with the line that a new step table
will be shown after your answer. A stop report ends with the reason and the input
asked of you; it carries no fixed closing sentence. How the end of a run is
reported is in "How a run ends".

This holds at the prompt layer only. Neither the host nor a run's state refuses
the session's own edit or delegation, and `parent_step.js` records only what it
wraps. The deviation it answers — a parent that, after a run stopped, edited the
target itself and sent hand-written delegations — was observed in two Pi sessions
under one parent model; the rate for other models is unknown. Whether a piece of
work is an autonomous mode's, and whether your words designate it, is the
session's judgement.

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
`WORKFLOW_SPEC_AUTHORING.md`. A follow-up run that has no step list in any
input also has its steps built by the step-design child on the active spec's
sequence (see "After a run ends: follow-up runs").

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

Each run creates one run directory at
`<ws>/tmp/runs/<YYYY-MM-DD>_<slug>/`, where `<ws>` is the directory the session
was started in (even if that is a worktree). The helper `scripts/run_dir.js`
creates it, adding `-2`, `-3`, … when the name is taken, so a directory already
in use — another session's included — is never reused or written to. The run never deletes the directory. A run is an
invocation's first run, a follow-up run, or a run that makes a plan again. A plan rewritten at your request
before it was approved stays the same run in a new run directory, which repeats
that run's prose lines (Step -1 results, `continues:`) and reuses its route
observation; so one invocation can have several run directories. A run
directory holds:

- `NN-<mode>.md` — one deliverable per turn, in order. Any turn inserted for
  turn `NN` — by either loop — takes the next free suffix letter, so a turn that
  goes through both reads as `05a-decision.md` → `05b-execute.md` →
  `05c-debug.md` → `05d-execute.md`. The mode is in the filename, so which loop
  produced which artifact is never ambiguous. A re-run after an abort writes
  `<turn key>-<mode>-attempt<n>.md` (`05-execute-attempt2.md`); the earlier
  attempt's files stay.
- For an inserted decision turn `<key>`, one more file beside its deliverable:
  `<key>-remaining.md`, which the helper `remaining-steps` writes as the turn's
  input (`05a-remaining.md`). See "Decision loop" above.
- Run-level files: `request.md` (your launch message, or a follow-up's input,
  copied unchanged; for a request for other steps, the earlier run's
  `request.md` followed by that request), `<plan id>-table.md` (the plan table
  `plan-table` wrote) and `<plan id>-presented` (the presented mark it writes when
  the table is drawn for presenting), `<plan id>-started` (the execution mark
  `start-run` writes), `next-steps.json` (the saved `--next-steps` output, when
  the todolist is the session task's), `step-design-<n>.json` and
  `step-design-<n>-reply.md` (a step-design launch and its reply; the orchestrator
  never reads the reply file), `steps.md` (the steps the step-design child wrote
  when your document's list was not the steps, or your edited copy of it; written
  by `step_design.js`, never by hand; a plan you asked to change before approving
  has its own in its new run directory), and `split-reasons.md` (the boundary
  reasons the step-design child gave for a document's list it kept as written,
  written by `step_design.js`).
  `input-todolist.md` stays the name for your own text, unchanged.
- When a plan changes (see "Decision loop"): `plan-change.json`, the mark after
  which the run delegates nothing more, and `<key>-remaining.md`, the steps not
  done, the cause's own step among them, both written by `plan-change`. The new plan has its own run
  directory.
- For a parent step, `<key>-parent.md`: the session's report of what it did.
- `<deliverable name>-last-reply.md` (`05-execute-last-reply.md`): what a
  script copied from one attempt's own session or transcript, for a decision
  re-run or, on Pi, for an aborted turn (see above). The run index notes it on a
  `child-record:` line, and on Pi notes each child's session path on a
  `child-session:` line.
- Two files only helpers write, outside the ledger and not checked by
  `validate` or `audit`: `direct-actions.jsonl` (one line for each piece of work
  the session did itself under `parent_step.js`: its time, how it was designated
  — `context`, `explicit-mode` or `explicit-nl` — your words when you designated
  it, the changed tracked files and HEAD before and after), `.parent-step.json`
  (the state saved at `begin` until `end`).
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
  not run indexes. That block starts, before the plan is presented (under
  `--auto`, before delegation), with the contract and initial plan records:

  ```json
  {"record":"contract","version":"mo-delegation-v2"}
  {"record":"plan","id":"r0","replaces":null,"after_turn":null,"approval_ref":"ap1","contingency_policy_ref":null}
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
  human-decision waits, and the check that caused an aborted retry;
  resolution, permission and approval details live in the run directory's
  append-only `approvals.jsonl` / `resolutions.jsonl` / `policy.jsonl`, referenced
  by the `*_ref` fields. An inserted turn (recovery, decision) rides the plan's
  own approval: its delegation carries the plan's `approval_ref`, and no other
  approval or policy record is written for it.
  `scripts/delegation_plan.js validate` / `dispatch-check` / `audit` check the
  ledger's integrity — data consistency, not evidence authenticity. Run them
  with the run's three evidence files, since a rule whose evidence is missing
  is a violation, not a skip.

  Prose lines above the block record what no field holds: `auto:` (the launch
  prompt's `--auto` word as written, or `none`; always `none` in a follow-up run,
  and absent in a run that makes a plan again), `taskflow-pj:` and `groups:`
  (written with the plan, before it is presented), `continues:` in a follow-up
  run or a run that makes a plan again, `taskflow-task:` (written at approval only, so that
  `prior_runs` never counts a plan nobody approved), `worktree:` and
  `step-design:` (the line `step_design.js` prints for a step-design launch,
  copied as printed). A `groups:`
  line reads `groups: <plan id>; <key>[,<key>…]; …`: `;` separates the groups
  in execution order and `,` the turns that start together; without it the plan
  reads as one turn after another.

  Because the initial plan is written before it is shown, its records and the
  evidence files exist before approval. The approval record is appended when
  you approve, so until then the `approval_ref` of the plan and of its source
  table names a record that does not exist yet, and `validate` / `audit` run
  once it does.

  The definition behind a named agent is an `agent` record in `policy.jsonl`,
  written before the plan is shown, once per agent and scope: `name`, `scope`,
  `effective_scope`, `project_trusted`, `source` (`user`, `project`,
  `built-in`), `file`, `tools`, `disallowedTools`, `model`, `description`,
  `state` (`found`, `not-found`, `tools-unknown`) and `grounds`. `tools: null`
  means every tool is inherited and `tools: []` none; the last record for a name
  and scope is the one used. A record holds only what the host publishes, so on
  Claude Code every field the listing lacks is `null`.

  A `dispatch_plan` may also carry `agent` and, on Pi, `agent_scope`, and a
  `delegation` may carry `agent`: the agent the call is approved to name and the
  one it actually named. Absent means the run's default agent (`general-purpose`
  unless the contract record carries `default_agent`, as a Claude Code run's does),
  and a recorded run without them reads that way. `dispatch-check` refuses a saved call whose agent
  (Pi: `agent` and `agentScope`; Claude Code: `subagent_type`) differs from the
  plan's, a Pi call carrying an `agentScope` the plan did not approve, a turn
  whose approved agent (other than `general-purpose`, the run's default included
  when it is another) has no usable `agent`
  record or whose record says not found or cannot write the deliverable (for a
  Claude Code call, also one whose record does not show `Agent` withheld), and an
  inserted turn whose agent breaks the rule in "Choosing the agent for a step".
  `validate` and `audit` check the same, and the values of every `agent`
  record. `dispatch-check` also refuses a turn of a run that holds
  `plan-change.json`, a `kind: close` turn, the first dispatch of a run made
  again after a plan change that did not go ahead unapproved, unless its
  approval is `user-plan`, the first dispatch of a run with no execution mark
  or whose mark holds another approval kind than the plan's approval record,
  the first dispatch of a run whose `continues:` line names no existing
  directory, a turn whose `mode_source` is `step` when neither its step's text nor
  `request.md` names its mode, and a call whose prompt lacks the block common to
  every step that the source table holds or carries other than the one approval
  sentence the table and the plan's approval call for.

  Three more `delegation_plan.js` operations read the ledger and the index
  prose: `end-report` (see "How a run ends"); `auto-budget`, which prints
  `OK auto-budget limit=<N> used=<u>`, how many plans of the invocation may be
  made again unapproved and how many have been (a `continues:` line that names
  no existing directory is refused here and by `plan-change`); and `plan-change` (see
  "Decision loop"), which prints `OK plan-change cause=<key> auto=<yes|no>
  limit=<N> used=<u> remaining=<path>`. Three more serve a plan that waits (see
  "Running a presented plan"): `plan-state`, which prints `OK plan-state
  state=presented run=<dir>` (or `state=edited`, or `state=none reason=<reason>`),
  `start-run`, which prints `OK start-run plan=<id> approval=<kind>`, and
  `plan-compare`, which prints `OK plan-compare turns=<n>`.

  It is an inspection index, not a resumable scheduler. A follow-up run is a new
  run with its own index and ledger; following one piece of work means walking
  its `continues:` lines. Previous `adaptive-effort-v1` runs stay read-only. A
  ledger an earlier build wrote may still hold `kind: close` turns, `amendment`
  records, `derived` approvals and `contingency` records: `validate` and `audit`
  read them, and `dispatch-check` refuses a close turn.

These are runtime artifacts — they are not committed.

## What it does not do

- No rollback / checkpoint / worktree around `execute` turns — working-tree safety
  is your git hygiene concern. Commit or stash WIP before an autonomous run. The
  skill does not set a worktree up; one a run creates anyway (only after its plan
  is approved) is the run's own: it is kept, and its deletion is reported as
  pending, unless the run is complete (or you discard it) and a separate removal
  rule (`run_owned_worktree_removal`) is in force.
- No mid-**step** interruption and no resume scheduler. A `--decider=human` wait
  is not an exception: it happens at a step boundary, where every artifact is
  already written. A follow-up run is a new run, not a resume.
- No change to a plan inside a run. An answer that changes the remaining steps,
  or a changed model resolution, ends dispatch in that run, and the next plan is
  a new run with its own table and approval.
- No end-of-run turn. Nothing looks for unfinished work after the last planned
  turn; `end-report` says which steps ended `ok`, not whether each did what its
  step asked, and more work is a follow-up run.
- No parallel run of turns that depend on each other or share a file or state.
  After a non-`ok` result no new turn starts; every turn already running is
  accounted for first, and its result is kept.
- No breaking a task into steps by the orchestrator. Without `--plan` the
  todolist must be in the input and its list is the steps; with `--plan` the
  step-design child decides them, and a `steps.md` regroups the work the input
  states and adds none. A follow-up run built on an active workflow spec has its
  steps built on the spec's rows.

Trust the run's **end state** (re-run the planned check), not a change-report's
claim about which file it edited; change-reports are self-attested.

## Related docs

- LLM-facing spec: `SKILL.md` (under `skills/orchestrator/`).
- Authoring a workflow spec: `WORKFLOW_SPEC_AUTHORING.md` next to this file.
- The bundled specs: `skills/orchestrator/workflows/dev.md` and
  `skills/orchestrator/workflows/research.md`.
