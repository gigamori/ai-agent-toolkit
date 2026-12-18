# Continuing a run, and follow-up runs

Read this when `next` returns `replan`, when `init` refuses because a run of the same todolist re-planned and was not continued, or when a message of the user asks for more autonomous work after a run (`SKILL.md`, The user's messages during a run).

## A run that re-planned

`next` returns `replan` when the remaining steps must change: an answer to a decision request changed them (`cause` `{"attempt", "answer"}`), a person rejected the work a gate holds back (`{"gate", "evidence"}`), the user interrupted the run (`{"interrupt"}`), or the host refused a launch because a resolution changed (`{"stale_plan", "detail"}`). The code has collected every turn that was running and judged what could be judged; the run is over, and its remaining work belongs to a new plan that continues it. `remaining_file` (`<run dir>/remaining.md`) holds that work: what was done, what is open, the human gates still unresolved, and the answers the run collected, each answer with the token a step names it by.

1. Run `report` and paste it (`SKILL.md`, The end). Say in plain words why the plan is made again.
2. Make the continuing plan as `SKILL.md` Making the plan says, with these differences:
   - Start is not run again; reuse its results. The observations `init` needs (host, selections, route, agents) are taken again for the new run, as the harness reference says; the launch settings are the first run's, unchanged.
   - Reserve the run directory with the earlier run's slug, and copy the earlier run's `request.md` into it unchanged.
   - The steps are always written by the step-design child (`references/step-design.md`) with `--continue <earlier run dir>/remaining.md` and the document the earlier run's steps came from: its source document with the same heading line, the `from` document of its `steps.md`, or the task file of its Next Steps (`--next-steps`). The child names, on each step, the document items it comes from and the answers that ask for work the document does not.
   - The `init` input carries `"continues": "<earlier run dir>"` and no `auto` or `decider`: both come from the run it continues. Every gate listed under `## Unresolved human gates` is carried by a gate of the new plan, `{"target", "holds", "carries": <its id>}`: the turns that carry the work it held go in `holds`; `target` is the turn that carries its target's work, or `null` when that work was done and only the person's answer is missing.
3. `init` claims the earlier run's continuation once; a second continuation of the same run is refused. Its table shows `Continues:`, a `Basis:` line for each step an answer asks for, and a `Warning:` for every step the code could not match to the earlier run.
4. Approval: when the first launch carried `--auto` and the table's `Continues:` line says the plan may start unapproved, run `approve` with `--kind auto-invocation` and `--evidence` the first launch's `--auto` text, from its `request.md`. Otherwise present the plan and wait for an execution command (`SKILL.md`, Presenting and approval). `approve` refuses an automatic start when any `Warning:` says the plan waits for approval: present it then. A plan made again because a resolution changed always waits.

After the re-plan the earlier run accepts no answer, judgement or turn; the only things added to its ledger are `init`'s claim that it was continued and, for a task's Next Steps, the `settle` claim recorded when the work is written back into the task (`references/taskflow-pj.md`).

**A re-planned run the user does not want continued.** `init` refuses a new plan for the same todolist while a run of it re-planned and was not continued, naming that run. Make the continuing plan and present it; once `init` has claimed the continuation, a new launch for the todolist is no longer refused, whether or not the continuing plan is ever approved.

## Follow-up runs

A message that asks for an autonomous mode's work after a run ended, stopped or re-planned, and carries no explicit designation, starts a follow-up run: a new run of this skill by the same session. It never changes the earlier run's plan, and it is no continuation: it has no `continues`.

- Start is not run again: reuse its results. The observations `init` needs are taken again for this run, and models are resolved anew.
- Carried from the first launch, as its `request.md` records it: `--workflow`, `--decider`, `--roles`, and its model, thinking and agent requests. A request in the follow-up message replaces the carried one for this run. Keep the original wording in the selection's `request` and say in `grounds` that it was carried.
- `--auto` is never carried: the plan is presented and needs an execution command.
- Reserve a new run directory (slug: the earlier run's, or `followup-<the earlier run's slug>` for one built on a workflow) and copy the follow-up message unchanged into its `request.md`.
- An earlier run's deliverables reach the new turns by path: through the document, or through the step text that names them.

**Its todolist**, the first case that applies:

1. The user supplied one: a document, the name of a task file, or text that states the work (with no list line at all, one step in the user's own words, saved unchanged as `input-todolist.md`). Text that only refers to earlier work ("go on", "implement it", "do the steps in 03-plan.md") states none. Step 0 applies unchanged.
2. A deliverable of the earlier run holds a numbered step list: it is the input document. The candidate is the deliverable the follow-up names, else the deliverable of the earlier run's last `plan` turn that was accepted. Read a candidate only to see whether it has a numbered list and under which heading line; when it does, name it as the input document and read it in full as one. A `(model:)`, `(thinking:)`, `(pj:)`, `(agent:)` or auto-* mode in it is no request: leave it to `init`, which refuses what the document does not mark. Its list is taken as written.
3. No input carries a step list. Only when the user asked for work ("go on", "implement it") or for a step table — never on your own initiative — and a workflow spec is active, the step-design child builds the steps on the spec's recommended sequence (`--draft`). Write the rows the earlier run covered, as that fact alone, into a file in the run directory and give it as `--context`; when the earlier steps carried `(workflow-step: ID)` (every id in a mark that lists several is covered) the covered rows follow from them, otherwise judge it and say so under `Warnings:`. A clause the spec tells todolist writers to copy into matching steps belongs in a step only when the follow-up message states its condition. Without an active spec nothing is built: ask for a todolist or `--workflow`.

A task file's `## Next Steps` is never the referent of "next step" in a follow-up; naming the task file makes it case 1. Present the table and wait in every case; nothing but the step-design child is delegated before the execution command.
