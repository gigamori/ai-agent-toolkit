# Continuing a run, and follow-up runs

Read this on `replan` or `continue`, when `init` names an uncontinued re-plan, or for new autonomous work after a run.

## A run that re-planned

`next` returns `replan` when the remaining steps must change: an answer to a decision request changed them (`cause` `{"attempt", "answer"}`), a person rejected the work a gate holds back (`{"gate", "evidence"}`), the user interrupted the run (`{"interrupt"}`), or the host refused a launch because a resolution changed (`{"stale_plan", "detail"}`). The code has collected every turn that was running and judged what could be judged; the run is over, and its remaining work belongs to a new plan that continues it. `remaining_file` (`<run dir>/remaining.md`) holds that work: what was done, what is open, the human gates still unresolved, and the answers the run collected, each answer with the token a step names it by.

1. Run `report` and paste it (`SKILL.md`, The end). Say in plain words why the plan is made again.
2. Make the continuing plan as `SKILL.md` Making the plan says, with these differences:
   - Start is not run again; reuse its results. The observations `init` needs (host, selections, route, agents) are taken again for the new run, as the harness reference says; the launch settings are the first run's, unchanged.
   - Reserve a new directory with the earlier slug and copy the earlier `request.md`.
   - The steps are always written by the step-design child (`references/step-design.md`) with `--continue <earlier run dir>/remaining.md` and the document the earlier run's steps came from: its source document with the same heading line, the `from` document of its `steps.md`, or the task file of its Next Steps (`--next-steps`). The child names, on each step, the document items it comes from and the answers that ask for work the document does not.
   - Set `continues` to the earlier run directory. Code carries the plan settings, not start limits or gate flags. Carry each gate in `## Unresolved human gates` as `{"target", "holds", "basis", "carries": <its id>}`: the turns that carry the work it held go in `holds`; `target` is the turn that carries its target's work, or `null` when that work was done and only the person's answer is missing.
3. `init` claims the earlier run's continuation once; a second continuation of the same run is refused. Its table shows `Continues:`, a `Basis:` line for each step an answer asks for, and a `Warning:` for every step the code could not match to the earlier run.
4. If `Continues:` permits automatic start, use `approve --kind auto-invocation`. Otherwise, or on a refusal by an approval guard, present and wait. Never carry `--until` to a different plan.

After the re-plan the earlier run accepts no answer, judgement or turn; the only things added to its ledger are `init`'s claim that it was continued and, for a task's Next Steps, the `settle` claim recorded when the work is written back into the task (`references/taskflow-pj.md`).

**A re-planned run the user does not want continued.** `init` refuses a new plan for the same todolist while a run of it re-planned and was not continued, naming that run. Make the continuing plan and present it; once `init` has claimed the continuation, a new launch for the todolist is no longer refused, whether or not the continuing plan is ever approved.

## A stopped run

Only on `resume`'s `continue` for a stop: use steps 1–3 above, appending the user's continuation request verbatim to the copied `request.md`. Instead of step 4, use `approve --kind continue-request`. On success paste the new table and proceed without waiting. If a guard refuses, present and wait for `user-plan`. Never substitute `--auto`.

For a task, follow `resume`: write-back normally leaves a new task launch to plan the remaining Next Steps, not a continuation.

## Follow-up runs

New autonomous work without explicit designation is a follow-up. Set `follows` to this session's preceding run directory, never `continues`.

- Start is not run again: reuse its results. The observations `init` needs are taken again for this run, and models are resolved anew.
- Carried from the first launch, as its `request.md` records it: `--workflow`, `--roles`, and its model, thinking and agent requests. A request in the follow-up message replaces the carried one for this run. Keep the original wording in the selection's `request` and say in `grounds` that it was carried.
- Pass only the new message's `flags`. Code carries omitted plan settings including automatic start; use the new table's `Start:`.
- Reserve a new run directory (slug: the earlier run's, or `followup-<the earlier run's slug>` for one built on a workflow) and copy the follow-up message unchanged into its `request.md`.
- An earlier run's deliverables reach the new turns by path: through the document, or through the step text that names them.

**Its todolist**, the first case that applies:

1. The user supplied one: a document, the name of a task file, or text that states the work (with no list line at all, one step in the user's own words, saved unchanged as `input-todolist.md`). Text that only refers to earlier work ("go on", "implement it", "do the steps in 03-plan.md") states none. Step 0 applies unchanged.
2. Check for a numbered step list with `node <scripts>/task_sources.js follow-up --run <earlier run dir> [--name <named deliverable>]`. The default candidate is the last accepted `plan` deliverable. Use the returned `heading_line` for the requested list; if several match, ask which. Only then read the chosen document as input. A `(model:)`, `(thinking:)`, `(pj:)`, `(agent:)` or auto-* mode in it is no request: leave it to `init`, which refuses what the document does not mark. Its list is taken as written.
3. No input carries a step list. Only when the user asked for work ("go on", "implement it") or for a step table — never on your own initiative — and a workflow spec is active, the step-design child builds the steps on the spec's recommended sequence (`--draft`). Write the rows the earlier run covered, as that fact alone, into a file in the run directory and give it as `--context`; when the earlier steps carried `(workflow-step: ID)` (every id in a mark that lists several is covered) the covered rows follow from them, otherwise judge it and say so under `Warnings:`. A clause the spec tells todolist writers to copy into matching steps belongs in a step only when the follow-up message states its condition. Without a workflow, for a request for work or steps use `--plan` on the new `request.md`. Pass as `--context` the previous plan table and the named deliverables, or its last accepted deliverable if none was named. Do not read them yourself. Without a request for work or steps, ask for the todolist.

A task file's `## Next Steps` is never the referent of "next step" in a follow-up; naming the task file makes it case 1. Use `SKILL.md` Presenting and approval for all three cases.
