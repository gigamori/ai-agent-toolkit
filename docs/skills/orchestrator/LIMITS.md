# orchestrator — what the code cannot see

The orchestrator's code (`skills/orchestrator/scripts/`) fixes the plan, derives every call and the next action, and keeps the run's ledger. This document lists what it cannot see or enforce, how each point is observed instead, and where the result of that observation goes. It is not read at run time.

## Observing

- **A host test** is a real run on Claude Code or on Pi through the host's own tools; its run directory under `<ws>/tmp/runs/` is kept as the evidence. **A cost evaluation** runs the same subject on the current and the changed skill and compares them. The results of both go to the maintainers' project notes, kept apart as what a mock showed and what a host showed.
- A point a test can catch goes into the suite of the script it concerns, under `skills/orchestrator/scripts/`.
- **Comparing two versions of the skill on Pi**: switch the agent directory, not the working tree. Pi resolves a skill by name from project settings, a trusted project's `.pi/skills` and ancestor `.agents/skills`, user settings, then the agent directory's `skills/` (its `package-manager.ts`, `resourcePrecedenceRank`), and never from a repository's `skills/`, so a run in a worktree pinned to another commit still loads the installed skill, silently. Point `PI_CODING_AGENT_DIR` at a shadow directory built from the real one: link each entry rather than copy it (no credential file is duplicated), except the files Pi writes, which are copied (`settings.json` with its relative `packages` paths made absolute, `trust.json`, and the model list files); give it an empty `sessions/` and a `skills/` of links in which only this skill points at the tree under test. After the run, confirm from the run's own records that the parent session and the children got the wording under test. Drive such a run with a model from the orchestrator list of `skills/xml-wf/references/build.md` (Model selection): a model that cannot follow the harness reference measures itself, not the change.

## The parent's judgement

The code takes these as named inputs and checks their form, never their truth.

| Not seen | Observed by |
|---|---|
| Whether a message of the user is an execution command, an answer, an interrupt or a new request; whether an answer changes the remaining steps; whether `cancel` or `abandon` matches what happened | host tests: the parent's turns against the ledger |
| Whether a turn's work does what its step asks. The parent judges from the material only, which the child partly self-reports; thin material lets anything through | host tests: a pair of subjects, one done and one with its verification left out, counting wrong acceptances and wrong rejections apart; observed, not pass or fail |
| The plan's content: modes, splits, groups, gates, model and agent requests, deadlines; whether `steps.md` keeps all the work the document asks for and adds none (only its form is checked). Under `--auto` nobody reads the steps before they run | host tests; otherwise the user reads the table and `steps.md` before approving |
| That the parent pastes the table unchanged, runs `next` after every `record`, sends `args` unchanged (on Claude Code the code compares the child's first message with the prompt `next` returned and shows a difference in `report` and in the judgement material, without stopping the turn; Pi is not compared), records what the host showed rather than what it expected, splits `--model` with the helper rather than by counting, and reserves run directories with `run_dir.js` rather than making them | `audit --calls` against the calls the host's own record shows; host tests |
| The Session invariant: work the parent does on the target itself, or a delegation outside `next`. `parent_step.js` records only what it wraps, and not an undeclared write under an ignore rule | host tests, stopping a run and asking for follow-up work |
| A worktree the run owns: its ownership file, and deleting it only after the run ended, are the parent's alone; no script reads `worktree.md`, and a deletion cannot be undone | host tests: a stopped run with an owned worktree, checking that nothing was deleted |
| A steer the parent did not record: the code then reads a steered child's `ok` as finished | host tests: the host's steer results against the ledger |
| Which situation flag the step-design child is launched with, and so whether it runs at all; on Claude Code, whether the context file the parent writes for it holds only the user's words and facts, not the parent's own prohibitions | host tests |
| A mode block injected at the parent from a child's text; prompt rules diluting each other as clauses are added | host tests: the parent's turns after a quoted reply; ordinary turns' compliance with the status-line contract, not only the malformed cases |
| The write-back of a task's Next Steps after a run: whether the parent runs `next-steps` and writes what it printed into the task file, and, when `next-steps` refuses because the run holds an answer that changes its remaining steps, whether a person carries that answer into the task. `settle` compares only the items' hashes with those of the items the run's chain leaves, as its plans recorded them, not the section's other lines or the `updated:` frontmatter, and it refuses a chain none of whose plans records the task's items | host tests: a run of a task that ends, the task file against the printed body and the ledger's `settle` claim |

## Host facts taken on trust

| Not seen | Observed by |
|---|---|
| Whether the route, resolution, agent and launch-refusal observations the parent records are the host's own | host tests: the host's records against the plan |
| A model or thinking the child reports that differs from the approved binding: the code has no input for it | host tests: the host's evidence of each call |
| An agent's declared model is compared as text with the turn's resolved model, so on Pi an alias or a profile name gives a warning that is not real, and such a plan never starts under `--auto` | host tests with an agent that declares an alias |
| An agent definition that changes after planning; what a definition sets that can widen its child's environment and that the host's evidence does not show (a permission mode, hooks, added servers or extensions; on Claude Code `permissionMode`, `hooks`, `mcpServers`), which the plan table cannot show and the approval does not cover, so the route's guarantee that a child gets no more authority than the parent holds is a guarantee for the default agent only; how the Claude Code listing shows a custom agent's `disallowedTools` | host tests after a host upgrade or a definition change |
| The step-design child's tools, checked only after it ended, and only those its record lists: tools a record does not list (an MCP server, a hook) are not seen at all. On Claude Code the `advisor` and `SubagentHandback` tools the host adds are accepted. On Pi, `step_design.js reply` reads the session file the parent names, which nothing ties to the launch; and the child inherits the conversation, so it can take the parent's last request for its own task | the step-design probe on each host after a host upgrade or a definition change: link the definition, launch through `step_design.js launch`, read with `reply` |
| On Pi, the `observe` answer's `settings.<effort>` entries and a resolve result's `grounds` were read from one session's answers | host tests on each Pi host build |
| The model order on Pi is checked against the settings the parent records in `host.environment`: whether they are the `observe` answer's, and whether a request the host stopped (a parent that called `resolve` with the wrong source's request) ever reached `init`, are not seen. The host stops that request, so no wrong model runs, but the stop message may name a lower source | host tests: the `observe` answer against the plan's `Environment:` line; one run with the settings and one without, the explicit model channel closed |
| On Claude Code, the shape of the notification of a task stopped by `TaskStop`, and how soon a transcript stops growing after `TaskStop` | host tests: a stopped turn, its notification and its transcript's growth |
| On Claude Code, the code finds a child's transcript by the call's description, `<attempt> <mode> <run directory name>`, which is unique within one workspace; two workspaces with the same run directory name in one session could still meet | — |
| `deny_scan.sh`'s patterns against the current Claude Code transcript format: its suite runs on fixed fixtures | the canary its comments describe |

## Run-time bounds

| Not seen | Observed by |
|---|---|
| A status line is self-reported: a child can report `ok` without doing the work, and a misplaced status line costs a whole turn, which for an `execute` turn may repeat its edits when the turn runs again | host tests: an `execute` subject that appends one line, counting the lines after recovery |
| Changed files: what `.gitignore` hides, edits in another place than the plan's work place, and the parent's own edits during the turn, which count as the turn's | host tests |
| Commands: only from a child record that matched the reply, the last 30, each cut at 200 characters | — |
| On Claude Code, a `CONFIRMED` stop speaks for the transcripts of the turn and the agents it started, not for processes they left running or work outside files; a stop that cuts a running call stays `UNCONFIRMED`; `STALL` cannot tell a hang from a long call | host tests |
| On Pi, no stop is observed, so an attempt that ends without a status line stops the run `needs-human`; no denial is scannable, so a refusal reaches the run only as a refused call or the child's own report | host tests |
| A Claude Code child can still start a subagent through a skill with `context: fork` (accepted by ruling), `claude -p` from a shell, `SendMessage` or an MCP tool that starts an agent | the session's `subagents/` directory: an agent started by a turn's child leaves a record naming that child as its parent |
| Parallel `execute` turns share one working tree; a turn that edits outside its files can collide with a sibling | host tests with a parallel group |
| The same-todolist check knows a todolist by its text's hash, or a taskflow task by its file, and sees only run directories beside the run's own: the same work in other words, an edited document, or a run in another workspace is another todolist, and a run in an earlier format is only counted. A run of a task counts until `settle` recorded that its finished work left the task's Next Steps. An automatic start relies on this check | host tests: a reworded copy of a started todolist launched under `--auto` |
| An edit to the skill reaches every run that is going and every plan that waits presented; the ledger does not record which version of the skill a run used | the repository's history against the run's record times |
| The ledger relies on a one-line append not being interleaved by another process. That holds on Windows, local NTFS and Node 24, as measured in the maintainers' project notes | the same measurement on another file system before relying on it there |
| A parent step whose parent dies after `begin` stays waiting, and nothing resumes it | the ledger: a `parent-step` `begin` with no `end` |

## Cost

`report` counts only what the ledger and the child records that matched their reply hold. Not counted: the parent's own tokens and fees, the step-design child's calls (the plan table counts its launches), and children whose record was in memory only. Times are the parent's record times, so parallel children's times overlap; on Claude Code a message with no final line gives a lower bound of its output tokens and no fee. A cost evaluation measures them apart: the parent's and the children's input and output tokens, fees where the host shows them, elapsed time and the time spent waiting for a person, recoveries and rejected turns, each counted from the original request to completion across the plans made again, with a missing measure reported as not measured and never estimated from text length.
