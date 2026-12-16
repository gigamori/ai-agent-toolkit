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
is refused, and the refusal names the run.

**Why.** The refusal keeps a new launch from dropping the earlier run's
unresolved human gates and its count of automatic re-plans. There is no record
for "this run will not be continued", so a run you chose not to continue looks
the same as one that was forgotten.

**Workaround.** Ask for the plan that continues the named run, saying that it
must be presented and not started, and do not approve it. The named run then
counts as continued, and a launch on the same todolist that continues no run
is accepted.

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
under the wrong attempt, or before that attempt's reply arrived (on Claude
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
is not `needs-decision`, or whose denial check is still missing. Nothing read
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
found a denied call, or a steer was accepted for a child that then reported
`ok`, `failed` or `needs-decision`.

**What you see.** The stop's reason is `reported`, and the session gives the
child's summary of its work as the reason, while the cause was a denied
permission or the steer.

**How often.** None of the 55 denial checks found a denial, and no steer was
used, in the 70 runs: low.

**Workaround.** For a `reported` stop, read the `report` table: where Child
said is `ok` and Code decided is `blocked`, a call was denied, and the
permission setting is what to change; where Code decided is `needs-human`
after a steer, the steered child may not have finished.

**The fix not made.** Separate reasons for these stops (such as `denied`),
listed in `SKILL.md`. About 15 to 30 tokens read on every run.
