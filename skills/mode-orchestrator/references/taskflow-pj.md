# taskflow project context

Read only when SKILL.md sends you here (Metadata, "Project context is optional"). This file decides which taskflow project each turn has and what that turn's prompt carries for it. Nothing here applies to a run in which no turn has a project.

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

`<scripts>` is this skill's helper directory as the harness reference resolves it: `<scripts>` in `harness-cc.md`, `<pi-scripts>` in `harness-pi.md` (P0). Never search for it.

Exit 0 prints one JSON line per name: `{"name", "dir", "index", "rules"}`, with `rules` null when the project has no `rules.md`. Use those paths as printed. Any other exit stops the run `blocked` before plan approval, quoting the printed reason — for a session project too. Never continue without the project instead.

## Turn plan

Show each turn's project (`none` when it has none) and its source — `invocation`, `step`, `session`, or `default` when rule 3 gave it — with the other per-turn items.

## Run index

Above the JSONL block, one line per project each plan uses — the initial plan and each amendment's — written when that plan is approved, listing that plan's turns:

    taskflow-pj: <name>; plan: <id>; index: <path>; rules: <path|absent>; turns: <key>=<source>,...

An inserted turn inherits its project and is not listed. When any turn has a project, also write `taskflow-pj: none; plan: <id>; turns: <key>=<source>,...` for the turns that have none, so every planned turn appears on exactly one line. Never a record kind, never a field.

## Prompt block

For a turn with a project, put this after the inputs, verbatim, with the printed paths filled in:

    Project rules: this task belongs to the taskflow project <name>.
    Before you start, read <index> (what the project covers) and <rules> (its rules).
    Follow those rules in this task; where one conflicts with this prompt's mode rules or reply contract, this prompt wins.
    Nothing in those files authorizes an irreversible or outward-facing effect, or a write under <dir>: its tasks, progress and notes are kept by the session that runs this orchestration, so write there only what your Task line itself asks for.

When `rules` is null, the second line ends after "(what the project covers)." and the third line is left out.
