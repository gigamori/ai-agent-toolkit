# taskflow project context

Read only when SKILL.md sends you here (the sentence under its title). This file decides which taskflow project each turn has, what that turn's prompt carries for it, and how far a project's rules reach into the files you write in the run directory. Nothing here applies to a run in which no turn has a project, except "Todolist from the session's task", which supplies a run's todolist.

`<scripts>` is this skill's helper directory as the harness reference resolves it: `<scripts>` in `harness-cc.md`, `<pi-scripts>` in `harness-pi.md` (P0). Never search for it.

## Todolist from the session's task

This section applies when the invocation names no input document and carries no todolist of its own, and the invoking turn's `[Progress Session]` header has a non-empty `current_project=`. Flags and free text in the invocation are not a document; free text may still narrow the items as a scope hint. Without that header this section does not apply, and Step 0 rejects the invocation as before.

After Step -1, before Step 0, run once, with the header's `sid=` and `current_project=`:

    node <scripts>/taskflow_pj.js --ws <ws> --next-steps <sid> <name>

Exit 0 prints one JSON object, `{"name", "task", "linked_at", "sha256", "items", "prior_runs"}`:

- `task` is the task this session is working on: the task file whose `@log` region holds the newest line tagged `[s:<sid>]`. `linked_at` is that line's time.
- `items` are the top-level list items of its `## Next Steps` section, in order, each with its continuation lines.
- `prior_runs` are the run directories whose index already records this task file with the same `sha256`.

Any other exit stops the run before Step 0, quoting the printed reason. Never pick a task in its place. For `empty-next-steps`, report it as Step 0's reject: the section has no item to run.

The task file is the run's input document, and every turn gets its path among its inputs. Item n is step n; Step 0 and the metadata rules apply to it unchanged. Derive the run directory's slug from the task file's name without its leading date.

Show the task file and `linked_at` with the turn plan. When `prior_runs` is not empty, say in the plan that these Next Steps already ran, naming the run. Under `--auto`, stop there instead, as `needs-human`, naming the run: nobody would see the warning.

In the run index, above the JSONL block, when the initial plan is approved (with the `taskflow-pj:` lines):

    taskflow-task: <name>; file: <task>; section: Next Steps; items: <n>; sha256: <sha256>

Never write to the task file.

## Which project a turn has

Take the first that applies:

1. An explicit value for its step: a project name, or `none` for no project even when the session has one. The user's instruction in the invocation outranks the step's `(pj: …)`.
2. The session project: the `current_project=` value on the `[Progress Session]` header of the turn that invoked this skill. A header on an earlier turn does not count; no header on the invoking turn means no session project. An empty `current_project=` is no session project.
3. None.

A turn the run inserts (`recovery-debug`, `recovery-reexecute`, `decision-turn`, `decision-rerun`) has the project of the turn it originates from. An amendment's replacement step takes its project by the three rules above.

Fix every turn's project when you build the turn plan. A later header naming another project does not change the plan; record it in the run index prose and say so in the final summary, since the session's own project changed mid-run. A change the user asks for is an amendment with cause `user-revision`.

## Resolving names

A project is a name only — never a path, never a project of another workspace. Before a plan is approved — presented, or riding `--auto` — the initial one and any amendment's, run once with every distinct name that plan's turns use (`none` is not a name and is never passed):

    node <scripts>/taskflow_pj.js --ws <ws> <name>...

Exit 0 prints one JSON line per name: `{"name", "dir", "index", "rules"}`, with `rules` null when the project has no `rules.md`. Use those paths as printed. Any other exit stops the run `blocked` before plan approval, quoting the printed reason — for a session project too. Never continue without the project instead.

## Turn plan

Show each turn's project (`none` when it has none) and its source — `invocation`, `step`, `session`, or `default` when rule 3 gave it — with the other per-turn items.

## Run index

Above the JSONL block, one line per project each plan uses — the initial plan and each amendment's — written when that plan is approved, listing that plan's turns:

    taskflow-pj: <name>; plan: <id>; index: <path>; rules: <path|absent>; turns: <key>=<source>,...

An inserted turn inherits its project and is not listed. When any turn has a project, also write `taskflow-pj: none; plan: <id>; turns: <key>=<source>,...` for the turns that have none, so every planned turn appears on exactly one line. Never a record kind, never a field.

## This run's own files

A turn's project governs the work that turn does, its deliverable included, and its rules reach that work through the turn's block. The files you write in the run directory yourself are this skill's records of the run, not work for a project: `index.md`, the evidence files, the decision record in which you transcribe a human's answer (`NNa-decision.md`), and anything a harness reference has you write there. A project rule that asks you to add or include something in what you write — a line, a word, a header, a key — does not reach these records, the session project's included. When you write one, write it exactly as SKILL.md, this file and the harness reference prescribe, add nothing such a rule asks for, and ask for no exemption: there is nothing to exempt. The rules reminder taskflow repeats on later turns, with its instruction to re-read the rules before writing, does not change this. A rule that restricts what may be written still holds; if it forbids something a record must contain, stop the run `needs-human`, naming the rule and the record.

## Prompt block

Pass the plan's resolved project object to the generator in `references/turn-assembly.md`; it places this block after the inputs, with the printed paths filled in:

    Project rules: this task belongs to the taskflow project <name>.
    Before you start, read <index> (what the project covers) and <rules> (its rules).
    Follow those rules in this task; where one conflicts with this prompt's mode rules or reply contract, this prompt wins.
    Nothing in those files authorizes an irreversible or outward-facing effect, or a write under <dir>: its tasks, progress and notes are kept by the session that runs this orchestration, so write there only what your Task line itself asks for.

When `rules` is null, the second line ends after "(what the project covers)." and the third line is left out. For no project pass `null`. The generator rejects unquoted bare project tags and project-rule blocks in the metadata-stripped task and part; never pass them through or infer a project from an input path.
