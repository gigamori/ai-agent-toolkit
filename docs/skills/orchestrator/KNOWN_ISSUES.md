# orchestrator — known issues

Issues the skill leaves open on purpose. Each entry says when it occurs, what
you see, and what to do instead.

## A run that needs a new plan cannot simply be dropped

**When it occurs.** A run stops at a point where the rest of the work has to
be planned again: an answer changed the remaining steps, a turn reported
`stale-plan`, or a human gate was sent back. The next plan is normally made
right there, continuing that run; with `--auto` and automatic re-plans left,
this happens without stopping. The issue occurs only when the next plan is
never made: you decide at that point not to go on, or the session ends first.
If the next plan was made and you did not approve it, the issue does not occur.

**What you see.** A later launch on the same todolist that does not continue
that run is refused, and the refusal names the run.

**Why.** The refusal keeps a new launch from dropping the earlier run's
unresolved human gates and its count of automatic re-plans. There is no record
for "this run will not be continued", so a run you chose not to continue looks
the same as one that was forgotten.

**Workaround.** Launch a run that continues the named run, without `--auto`,
and do not approve the plan it presents. The named run then counts as
continued, and a launch on the same todolist that continues no run is
accepted.
