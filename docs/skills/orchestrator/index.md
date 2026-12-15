# orchestrator — non-runtime docs

Non-runtime documentation for the `orchestrator` skill. The LLM-facing
execution spec is `SKILL.md` under `skills/orchestrator/` (not here).

| Doc | Audience | Purpose |
|---|---|---|
| [USER_GUIDE.md](USER_GUIDE.md) | End users | How to use the skill: flags, modes, effort, model and thinking selection, explicit workflow-step binding, optional taskflow project context, canonical index JSONL, failure loop, decision loop (`needs-decision` and `--decider`), turn watchdog and its thresholds, workflow specs, artifacts. |
| [USER_GUIDE_ja.md](USER_GUIDE_ja.md) | End users (JA) | Japanese version of the user guide. |
| [KNOWN_ISSUES.md](KNOWN_ISSUES.md) | End users | Issues the skill leaves open on purpose: when each occurs, what you see, and the workaround. |
| [WORKFLOW_SPEC_AUTHORING.md](WORKFLOW_SPEC_AUTHORING.md) | Spec authors | How to author a `workflows/<name>.md` spec: required sections, optional turn-facing policy, explicit workflow-step binding, effort precedence, and adding a task type. |
| [AUTHORING_CONTRACT.md](AUTHORING_CONTRACT.md) | Skill maintainers | Dual-harness (Claude Code / Pi) integrity obligations, execution-profile and external adaptive-audit gates, relationship to xml-wf (including the restart gate the two skills align), the Pi CLI launch contract (this skill's alone), `modes/` propagation pointer, the optional taskflow project dependency and the reasons for its prompt conditions, and how to actually pin the skill version when measuring a prompt change on Pi. |

Runtime files (read during execution) live inside the skill dir:
`SKILL.md`, `modes/`, `workflows/` (the bundled `dev` and `research` specs),
`subagents/orchestrator-turn.md` (Claude Code's default delegate agent: it
withholds the `Agent` tool; linked into the user agents directory by the user,
see the user guide), `subagents/orchestrator-step-design.md` (the read-only
step-design child, tools `Read`, `Grep`, `Glob`, used on both harnesses; linked
by the user into each harness's user agents directory, on Pi `agents/` in its
agent directory, `~/.pi/agent` by default; see the user guide),
`references/` (harness-specific delegation and time-bound mechanics — `SKILL.md`
Step -1 resolves Claude Code vs. Pi and reads `harness-cc.md` or
`harness-pi.md` accordingly), `scripts/watchdog.sh` (Claude Code only —
started per turn to bound it in wall-clock time; Pi uses a native `subagent` call's
`timeout` instead, see `references/harness-pi.md`), and
`scripts/deny_scan.sh` (Claude Code only — run after each turn's status line,
and again inside the restart gate for an aborted attempt, to detect permission
denials the turn did not report; Pi publishes no scannable denial evidence, so no
counterpart exists), and the restart gate's `scripts/stop_observe.js` and
`scripts/judge_gate.js` (run on `node` on both harnesses, with the helpers
`gate_util.js`, `proc_identity.js` and `cc_transcripts.js` they load), and, for a
run with a taskflow project, `references/taskflow-pj.md` with the resolver
`scripts/taskflow_pj.js` (run on `node` on both harnesses).

`scripts/watchdog_test.sh`, `scripts/deny_scan_test.sh`,
`scripts/stop_observe_test.sh`, `scripts/judge_gate_test.sh`,
`scripts/pi_reply_test.sh`, `scripts/delegation_plan_test.sh`, and
`scripts/taskflow_pj_test.sh` ship
alongside those scripts but are not
runtime. Run them with `bash scripts/<name>_test.sh` after touching the script
or profile they cover. The profile gate validates execution-profile **shape**,
not content — bound models are freely editable; the watchdog, denial,
restart-gate and delegation-plan suites build their own fake session logs, ledgers and records, and the
project-resolver suite its own project tree, so they need
no `claude` CLI and no prior run. Adaptive routing on the v1 path additionally requires the external evidence checker's
registered `--self-test` (it does not apply to v2 runs); see `AUTHORING_CONTRACT.md`.

Run `bash skills/orchestrator/scripts/pi_launch_test.sh` from the repository
root after changing Pi's documented launch or preflight. It executes the marked
launch with a local CLI fixture and the real extractor, checks prompt-file
refusal/fidelity, and on Windows exercises the real PID recorder and observer.
It does not call a model. Run the test knowledge gate first.
