# orchestrator — non-runtime docs

Non-runtime documentation for the `orchestrator` skill. The LLM-facing
execution spec is `SKILL.md` under `skills/orchestrator/` (not here).

| Doc | Audience | Purpose |
|---|---|---|
| [USER_GUIDE.md](USER_GUIDE.md) | End users | How to use the skill: flags, modes, effort, model and thinking selection, explicit workflow-step binding, optional taskflow project context, the launch flags (`--auto`, `--replans`, `--until`, `--release-gates`), the failure and decision loops (`needs-decision`, a child's other reports that wait for an answer, and `--decider`), continuing a run from another session or harness, stopped runs and follow-ups, reading a deliverable (the reader child), workflow specs, artifacts. |
| [USER_GUIDE_ja.md](USER_GUIDE_ja.md) | End users (JA) | Japanese version of the user guide. |
| [KNOWN_ISSUES.md](KNOWN_ISSUES.md) | End users | Issues the skill leaves open on purpose: when each occurs, what you see, and the workaround. |
| [LIMITS.md](LIMITS.md) | Maintainers, users | What the code cannot see or enforce, how each point is observed instead, and where the results go. |
| [WORKFLOW_SPEC_AUTHORING.md](WORKFLOW_SPEC_AUTHORING.md) | Spec authors | How to author a `workflows/<name>.md` spec: required sections, optional turn-facing policy, explicit workflow-step binding, effort precedence, and adding a task type. |
| [AUTHORING_CONTRACT.md](AUTHORING_CONTRACT.md) | Skill maintainers | The obligations of a change and the invariants it must keep: principles, what to re-read and run for each file on both hosts, and the boundaries with role-mode, taskflow, the decision and model-tier contracts, and xml-wf. |

Runtime files (read or run during execution) live inside the skill dir:

- `SKILL.md`, read on every run, and `references/`, each read when `SKILL.md`
  sends the parent there: `harness-cc.md` or `harness-pi.md` (chosen by the
  start probe), `execution-profiles.md`, `delegation-contract.md`,
  `step-design.md`, `continuing.md`, `resume.md`, `reader.md` and `taskflow-pj.md`.
- `modes/` (the role-mode bodies a turn's prompt carries), `workflows/` (the
  bundled `dev` and `research` specs) and `subagents/`: `orchestrator-turn.md`,
  Claude Code's default agent for a turn, which withholds the `Agent` tool, and
  `orchestrator-step-design.md`, the read-only step-design child on both hosts,
  and `orchestrator-reader.md`, the read-only reader of a deliverable on both
  hosts. On Claude Code the user links all three into the user agents
  directory, on Pi the step-design child and the reader (see the user guide).
- `scripts/`: `delegation_plan.js`, the entry to the run's operations (`init`,
  `approve`, `next`, `record`, `report`, `audit`, `resume` and `rebind` (taking a run up in another session or harness), and for a taskflow task's
  Next Steps `next-steps` and `settle`) and the modules it loads;
  `step_design.js`, `reader.js`, `run_dir.js`, `parent_step.js`,
  `split_model_flag.js` and `taskflow_pj.js`, which the parent runs; and, on Claude Code only,
  `watchdog.sh` (a turn's time bound), `deny_scan.sh` (permission denials in a
  turn's transcript), `stop_observe.js` and `judge_gate.js` (stopping a turn and
  judging whether it may run again).

The `*_test.sh` suites beside the scripts are not runtime: they build their own
fixtures and call no model, and `AUTHORING_CONTRACT.md` says how to run them.
