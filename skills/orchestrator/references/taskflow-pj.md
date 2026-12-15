# taskflow project context

Read only when `SKILL.md` sends you here (the sentence under its title). This file says when a taskflow task's Next Steps are a run's todolist, which project each turn has, and how far a project's rules reach into the files you write. Nothing here applies to a run in which no turn has a project, except "Todolist from the session's task" and "This run's own files".

## Todolist from the session's task

This section applies when the invocation names no input document and its text states no work, and the invoking turn's `[Progress Session]` header has a non-empty `current_project=`. Text that states the work is the invocation's own todolist (`SKILL.md`, Input), and this section does not apply. Flags alone state no work, and neither does text that only points at or narrows the task's own steps ("run the next steps", "only the tests"), which is a scope hint on the items. Without that header this section does not apply, and an invocation that carries no instruction is rejected by Step 0. It supplies the todolist of an invocation's first run only: a follow-up run does not apply it on its own (`references/continuing.md`).

After Start, before Step 0, run once, with the header's `sid=` and `current_project=`:

    node <scripts>/taskflow_pj.js --ws <ws> --next-steps <sid> <name>

Exit 0 prints one JSON object, `{"name", "task", "linked_at", "sha256", "items"}`:

- `task` is the task this session is working on: the task file in `1_in_progress/` whose `@log` region holds the newest line tagged `[s:<sid>]`; `linked_at` is that line's time.
- `items` are the top-level list items of its `## Next Steps` section, in order, each with its continuation lines.

Any other exit stops the run before Step 0, quoting the printed reason (exit 1 a refusal such as `no-linked-task` or `empty-next-steps`, exit 2 a command line it could not read). Never pick a task in its place. For `empty-next-steps`, report it as Step 0's reject: the section has no item to run.

The task file is the run's input document: item n is step n, and Step 0 and the metadata rules apply to it unchanged. Its source for `init` is `{"kind": "taskflow-next-steps", "file": <task>}`; with `--plan`, the step-design child takes `--next-steps <task>` and its `steps.md` has the task file as `from` (`references/step-design.md`). The run directory's slug is the task file's name without its leading date and its extension. Below the plan table, write a line naming the task and `linked_at`. The table's `Same todolist:` line names every run of this task file that already started, whatever its Next Steps said then; when it is not `none`, say in `Warnings:` that these Next Steps may already have run. Under `--auto`, `approve` refuses such a plan (`needs-human`).

## Which project a turn has

Take the first that applies:

1. An explicit value for its step: a project name, or `none` for no project even when the session has one. The user's instruction in the invocation outranks the step's `(pj: …)`.
2. The session project: the `current_project=` value on the `[Progress Session]` header of the turn that invoked this skill. A header on an earlier turn does not count; an empty value is no session project.
3. None.

A turn's project is its `project` in the `init` input: the name, or absent for none. The code resolves every name once, from `ws` (which a plan with a project needs), and refuses an unknown or invalid name (`taskflow_pj: invalid-name|no-root|no-project <name>`): `blocked` before approval, a session project included. Never continue without the project instead, and never give a path or a project of another workspace. The plan table's `Project` column shows each turn's project. A turn the code inserts has the project of the turn it originates from.

Fix every turn's project when you make the plan. A later header naming another project does not change the plan: say so in the report of the run's end, since the session's own project changed mid-run. A plan that continues a run, and a follow-up run, take their turns' projects by the same three rules, the follow-up from the header of the turn that carries its message.

## This run's own files

A turn's project governs the work that turn does, its deliverable included: each such turn's prompt carries a block naming the project's index and rules, which the code adds. Never write a project tag or rules text into a step yourself.

The files you write in the run directory are this skill's records of the run, not work for a project: `request.md` (the user's words, unchanged), `input-todolist.md`, `init-input.json`, the `record` input, a parent step's report, the context files of the step-design child, and `worktree.md`. A project rule that asks you to add something to what you write — a line, a word, a header, a key — does not reach these files, the session project's included: write them exactly as `SKILL.md` and its references prescribe, add nothing such a rule asks for, and ask for no exemption. The rules reminder taskflow repeats on later turns does not change this. A rule that restricts what may be written still holds; if it forbids something one of these files must contain, stop the run `needs-human`, naming the rule and the file.
