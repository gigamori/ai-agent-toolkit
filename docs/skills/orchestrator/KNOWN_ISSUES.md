# orchestrator — known issues

Issues the skill leaves open on purpose. Each entry says when it occurs, what
you see, and what to do instead.

## A run that needs a new plan cannot simply be dropped

**When it occurs.** A run stops at a point where the rest of the work has to
be planned again: an answer changed the remaining steps, you told the run to
change its remaining steps while it was going, a person sent back the work a
gate holds, or the host refused a launch because a model resolution had
changed. The next plan is normally made right there, continuing that run;
under `--auto`, with automatic re-plans left, it may also start without
stopping. The issue occurs only when the next plan is never made: you decide
at that point not to go on, or the session ends first. If the next plan was
made and you did not approve it, the issue does not occur.

**What you see.** A later launch on the same todolist (the same todolist text,
or the same taskflow task, in this workspace) that does not continue that run
is not started automatically: its plan is presented, naming the run, and a
headless run stops `needs-human`.

**Why.** The check keeps a new launch from dropping the earlier run's
unresolved human gates and its count of automatic re-plans. There is no record
for "this run will not be continued", so a run you chose not to continue looks
the same as one that was forgotten.

**Workaround.** Ask for the plan that continues the named run, saying that it
must be presented and not started, and do not approve it. The named run then
counts as continued, and a launch on the same todolist that continues no run
is accepted.

## A run begun before this version cannot be continued

**When it occurs.** A run that was waiting, presented and not approved, or
re-planned and not yet continued when this version was installed.

**What you see.** The run is not read: naming its run directory, or a launch
on its todolist, finds no run to continue. A launch on its todolist counts it
under `Unmatched runs:` and is not stopped by it, so an unresolved gate or the
automatic re-plans it used are not carried to the new plan.

**Why.** This version changed the ledger's records (the settings a start took;
the steps a plan's steps carry, and the carried steps of a continuation).
Nothing converts a ledger, and a ledger that does not read is refused, never
guessed at.

**Workaround.** Finish or drop such runs before installing this version, or
make a new plan from the same document.

## A range or an early answer the session misread

**When it occurs.** You limit a presented plan in words ("run through step
10"), and the session passes a different `--until` or none.

**What you see.** `approve` and `report` print the range that was applied. A
range read too wide runs steps you meant to hold back; the code cannot tell.

**Workaround.** Read the applied range in the `approve` line before the run
goes far; state it as "through step N". `--release-gates` is taken only from a
token in your message, never from words.

**The fix not made.** Having the code read the range from natural language: a
wrong reading would skip an approval that cannot be taken back.

## A reader's key points can mislead

**When it occurs.** You ask the session about a deliverable.

**What you see.** Sentences, each with quotes from the file and their line numbers. The code checks that every quote it kept is in the file and gives the lines where it is, not that it supports the sentence; a claim it dropped is shown only as a count. An item on a `Not written:` line is shown as not found and not checked.

**Workaround.** Before a decision you cannot undo, open the lines the quotes name. A missing item is a reason to look, not proof that the file lacks it. When the session says the deliverable was not read, it gives the path: read it.

**The fix not made.** A second reader judging each sentence against its quotes: it doubles the reading cost of every question for a failure that appears only when a quote is misread.

## Left open after the implementation review

The three issues below were found in the implementation review of 2026-12-16
and left open. **How often** gives what 70 test runs on real hosts showed
(Claude Code 37, Pi 33, short test subjects) and an estimate from the
conditions the issue needs; a count of 0 means not observed, not impossible.
**The fix not made** gives the smallest fix and how much text it would add for
the session (characters divided by 4, as tokens): read on every run, or only
when the case occurs.

### An answer can be recorded for a step that asked nothing

**When it occurs.** The session records your answer to a decision request
or another question under the wrong attempt, or before that attempt's reply arrived (on Claude
Code, also before its denial check).

**What you see.** Nothing at once. The answer is later applied, without asking
you, to a question that attempt raises, or its decision record goes to the
next steps as input and can be named as a basis by a plan that continues the
run.

**How often.** No answer was recorded in the 70 runs (2 of 94 replies asked
for a decision). It needs a decision and a recording slip together: low to
very low.

**Workaround.** When you answer, check that the request and the deliverable
path the session shows belong to the step you mean to answer.

**The fix not made.** `record` refusing an answer for an attempt whose reply
raised no question (`needs-decision`, or a child's other report that waits for
an answer), or whose denial check is still missing. Nothing read
on every run; about 25 tokens in the refusal when it occurs.

### A step's own marks are not checked against its turn

**When it occurs.** A step carries `(agent: …)`, `(pj: …)`, `(model: …)`,
`(effort: …)` or `(thinking: …)`, and the session does not carry it into the
turn; or, in steps the step-design child wrote, a mark moved to another step.

**What you see.** The turn runs with the default agent, no project or another
model. The plan table shows it: the mark stays in the Step cell while the
Agent, Project or Model cell says otherwise. Under `--auto` nobody reads the
table before the run.

**How often.** 6 marks in 4 of 71 plans, all from test subjects, and the
session carried all 6: very low to low. It matters mainly under `--auto`.

**Workaround.** Before you approve, compare each mark in the Step column with
the Agent, Project and Model cells of its row. When the document carries such
marks, launch without `--auto`.

**The fix not made.** `init` comparing each mark with its turn and showing a
difference as a `Warning:` line that stops `--auto`. About 10 tokens read on
every run; about 30 when a warning is shown.

### A stop the code caused is reported as the child's own

**When it occurs.** On Claude Code a child reported `ok` and the denial check
found a denied call.

**What you see.** The stop's reason is `reported`, and the session gives the
child's summary of its work as the reason, while the cause was a denied
permission.

**How often.** None of the 55 denial checks found a denial in the 70 runs:
low.

**Workaround.** For a `reported` stop, read the `report` table: where Child
said is `ok` and Code decided is `blocked`, a call was denied, and the
permission setting is what to change.

**The fix not made.** A separate reason for this stop (such as `denied`),
listed in `SKILL.md`. About 15 to 30 tokens read on every run.
