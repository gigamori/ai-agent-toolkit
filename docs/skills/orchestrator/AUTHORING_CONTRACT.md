# Maintenance contract — orchestrator

The obligations of whoever changes the `orchestrator` skill, and the invariants a change must not break. Everything else lives where it belongs:

| Not in this contract | Its place |
|---|---|
| Why each part is the way it is, the history of changes, measurements | the maintainers' project notes |
| An observed failure | a regression case in the suite of the script concerned when a suite can reproduce it; otherwise the maintainers' project notes |
| A fact about the world outside this repository that a test depends on | [`docs/dev/test-constraints.md`](../../dev/test-constraints.md) |
| The inputs the parent gives the code, and the records the code writes | the code, its suites, and `skills/orchestrator/SKILL.md` |
| What the code cannot see, how each point is observed, and where results go | [`LIMITS.md`](LIMITS.md) |

Add to this contract only an obligation or an invariant.

## Principles

- **Code and the LLM divide the work.** Order, counts, caps, when a step's turns are closed, which action is allowed next, and the arguments of every call are the code's. The parent LLM keeps the reading of requests and answers, the plan's judgements, whether a turn's work does what its step asks, the dialogue with the user, and the host's tools. A judgement of the parent reaches the code only as a named input of an operation.
- **A prompt condition is added only for a judgement the code cannot take; a check is added only when a test case exercises the path it stops.** A condition removed is recorded in the project notes with what its removal gives up.
- **What replaces a rule removes it in the same change**: the old text, the old code and their tests. Record formats carry no version name, no code reads an earlier format, and a ledger that does not read is refused, never guessed at.
- **Nothing pins a version of the skill.** The skill in use is the installed one, which on both hosts is this repository's checkout reached through a link: an edit reaches every run that is going and every plan that waits presented.

## Invariants

1. A turn is one fresh child session, one autonomous mode and at most one role, and it reports through the last line of its reply. Interactive modes are never run.
2. A child receives its inputs as paths, its own deliverable path and the plan's document included; the one text every turn's prompt carries from the document is its block common to every step. The parent reads no deliverable, child record or transcript, except where `SKILL.md` Context discipline names it.
3. A plan runs only after `approve` recorded its one start for its exact hash. An `auto-invocation` start is refused, among the other conditions `approve` checks, when a selection is not an exact match. A human gate is released only by a person's answer.
4. Only the code writes `ledger.jsonl`, one line per append. The parent never writes it or a turn's call arguments: every turn call it makes is one that `next` returned, derived from the approved plan alone, and the step text a child gets is read by the code from the source, never taken from the parent's input. Two other calls are built by the parent from a helper's output and lie outside `next` and `audit --calls`: the restart judge (`judge_gate.js issue`, `references/harness-cc.md`) and the step-design child (`step_design.js launch`, `references/step-design.md`).
5. Every delegated turn carries a deadline. A turn that started and ended without reporting runs again only on Claude Code, only after its stop was observed and a judge allowed it, and only once.
6. A refusal is never routed around, through another shape, a CLI or another agent. What keeps a child from delegating again: Pi calls carry `nested: false`, and every agent a Claude Code run uses holds no `Agent` tool; `LIMITS.md` lists the paths these do not close.
7. The caps are the code's: two recovery cycles and two decision turns per planned turn, one more attempt of a turn after a restart or after a launch the host rejected, and no turn dispatched again after it was accepted.
8. A run's records and deliverables are never deleted or moved: a helper replaces only its own earlier output that is unchanged since it wrote it, `init` rewrites its `<plan>-sources-input.json` while the run directory holds no plan, and the parent rewrites only its own `record` input file and, after `init` refused it, its `init-input.json`. A run that stopped or re-planned is never extended with turns.
9. A helper's exit code says who can act: 64, the input the caller wrote is wrong, and the same call can be made again once it is corrected; 1, a refusal after reading run state, approved text or the user's document, which the caller never gets past by altering approved input; 70, a defect, or an input of a shape no check covers: a check exists only where a test exercises the path it stops, so a malformed input may end in 70 rather than 64. `gate_util.js` (`runCli`) holds this mapping for every node helper but `taskflow_pj.js`, which keeps 0, 1 and 2.

## Obligations

**Every change.** From the checkout root, run `uv run --no-project tests/lint_test_knowledge.py`, then every suite with a loop that names each failure:

```
rc=0; for t in skills/orchestrator/scripts/*_test.sh; do bash "$t" >/dev/null 2>&1 || { echo "FAILED $t"; rc=1; }; done; echo "rc=$rc"
```

Run a suite that failed again on its own to read why. The suites build their own fixtures and call no model; the rules for test files are in [`docs/dev/test-gate.md`](../../dev/test-gate.md). Then `uv run --no-project tests/test_tracked_path_hygiene.py`.

**Both hosts.** The skill runs unmodified on Claude Code and on Pi from one directory (Pi reaches it through a link), so a change reaches both at once, and neither is correct because the other is. Before landing a change, read what each host's reference says about the part you changed and judge whether it still holds; a change scoped to one reference states that scope.

| You change | Read again | Besides the suites |
|---|---|---|
| `SKILL.md` | every reference under `references/`, for a contradiction or a duplicate; the review guide pass the repository's instructions require for a prompt | — |
| `references/harness-cc.md` | `SKILL.md` (the action and record tables), `harness-pi.md` | keep the watchdog launch line at the start of a line: `watchdog_test.sh` reads it there |
| `references/harness-pi.md` | `SKILL.md` (the action and record tables), `harness-cc.md` | — |
| `references/delegation-contract.md` | `SKILL.md` (Making the plan, 4), both host references (what `init` needs from the host), `scripts/binding.js` | — |
| `references/step-design.md` | `scripts/step_design.js`, both host references (the step-design child) | — |
| `references/continuing.md` | `SKILL.md` (The end; The user's messages during a run), `scripts/plan_ops.js` (`continues`), `scripts/exec_state.js` (the re-plan) | — |
| `references/taskflow-pj.md` | `scripts/taskflow_pj.js`, `scripts/task_sources.js`, `scripts/writeback_ops.js` | — |
| `references/execution-profiles.md` | both host references | — |
| `scripts/delegation_plan.js`, `scripts/gate_util.js` | `SKILL.md` (the operations and their exit codes), `references/taskflow-pj.md` (`next-steps`, `settle`), every reference that reads an exit | — |
| `scripts/plan_ops.js`, `binding.js`, `task_sources.js`, `turn_call.js` | `SKILL.md` (Making the plan), `references/delegation-contract.md`, both host references (what `init` needs from the host); the `Common to every step:` label, defined in `task_sources.js` and in `assemble_turn.js`; `scripts/writeback_ops.js` (`originsOfItem`, `rootOf`, `taskFileOf`, `extractTaskflow`, `itemSha256` and the `item_sha256` of a task's `source.from`) | — |
| `scripts/exec_ops.js`, `exec_state.js`, `run_state.js`, `run_cost.js`, `work_tree.js`, `audit_ops.js` | `SKILL.md` (Running the plan), `harness-cc.md` (Delegation, Waiting and results, The denial check, Stop and restart), `harness-pi.md` (Delegation), `references/continuing.md`, `scripts/writeback_ops.js` (`decide`'s `completeKeys` with its skipped turns, `views` and `gates` with their states; `answersOf`; the re-plan's `remaining.done`) | — |
| `scripts/assemble_turn.js`, `scripts/prompt_fragments.json` | `modes/`, `SKILL.md` | — |
| `scripts/step_design.js`, the `stepDesign*` fragments, `subagents/orchestrator-step-design.md` | `references/step-design.md`, both host references (the step-design child) | after a change to the definition or a host upgrade, the step-design probe on both hosts (`LIMITS.md`) |
| `scripts/child_record.js`, `scripts/cc_transcripts.js` | both host references | — |
| `scripts/parent_step.js` | `SKILL.md` (Session invariant; Judging a turn, whose changed files `work_tree.js` takes from it) | — |
| `scripts/run_dir.js` | `SKILL.md` (Making the plan, 1) | — |
| `scripts/split_model_flag.js` | `SKILL.md` (Flags), `references/delegation-contract.md` | — |
| `scripts/watchdog.sh` | `references/harness-cc.md` | — |
| `scripts/deny_scan.sh` | `references/harness-cc.md` | the canary its comments describe, when they say |
| `scripts/stop_observe.js`, `scripts/judge_gate.js` | `references/harness-cc.md` (Stop and restart); xml-wf's restart gate (Boundaries) | — |
| `scripts/taskflow_pj.js` | `references/taskflow-pj.md`, `scripts/writeback_ops.js` (`itemLines`, `sectionBody`, `stepsOf`); the taskflow registry row (Boundaries) | — |
| `scripts/writeback_ops.js` | `references/taskflow-pj.md` (After a run of the task ends), `references/continuing.md`, `scripts/plan_ops.js` (`scanRuns`) | — |
| `subagents/orchestrator-turn.md` | `references/harness-cc.md` | a host test: it must be listed with `Agent` withheld |
| `workflows/*.md` | [`WORKFLOW_SPEC_AUTHORING.md`](WORKFLOW_SPEC_AUTHORING.md) | — |
| A mode added or removed | `SKILL.md` (the mode catalog), `modes/`, `scripts/plan_ops.js` (`MODES`), `scripts/task_sources.js` (`INTERACTIVE_MODES`), `scripts/assemble_turn.js` (its mode set) | — |

**A change to what a run does on a host** (a call's shape, a record the parent gives, a stop or a restart) is confirmed by a host test on each host it touches: a real run through the host tools, its directory kept. Results go where `LIMITS.md` says. A suite does not stand in for it, and neither does a run on the other host.

**Documents.** A change to behavior, an input, a flag or a file updates, in the same change, what it makes wrong: `SKILL.md` and its references (runtime), this contract and `LIMITS.md` (maintenance), [`USER_GUIDE.md`](USER_GUIDE.md) and `USER_GUIDE_ja.md` (users; the two stay equivalent), [`KNOWN_ISSUES.md`](KNOWN_ISSUES.md), [`WORKFLOW_SPEC_AUTHORING.md`](WORKFLOW_SPEC_AUTHORING.md), [`index.md`](index.md), and the skill's rows in the repository's `README.md` and `README_ja.md`. `SKILL.md` and its references hold no maintenance content: no history, no measurement, no reason given for a maintainer.

## Boundaries

The registry of the `generate-sibling-handoff` skill (its `references/families.md`) owns the consumers and the follow of each family below. Consult it when a change series that touches one closes, as the repository's `consumer_propagation` rule says; an in-repo copy the registry marks same-commit (role-mode's `modes/`) is updated in the same commit as its canonical. Do not copy the registry's content here.

- **role-mode** (`role-mode` family). `modes/` is a copy of the role-mode plugin's mode bodies (`plugins/role-mode/prompts/modes/`). What this skill alone needs of a child (status lines, ask routing, recovery and gate sentences) is in `scripts/prompt_fragments.json` and `scripts/assemble_turn.js`; never edit `modes/` for it.
- **taskflow** (`taskflow` family, the orchestrator project resolver row): what `scripts/taskflow_pj.js` and `references/taskflow-pj.md` depend on in taskflow, and what to do when each changes. A rule about how a project reaches a turn, or about what the parent may write for one, goes into `references/taskflow-pj.md`, never into `SKILL.md`, which reaches every run with or without a project; `SKILL.md`'s first sentence, under its title, says when to read the reference.
- **decision contract** (`decision-contract` family): what this skill's decider, cap and escalation wording shares with xml-wf. How each skill implements it, and makes a plan again after an answer, differ on purpose; do not bring them toward each other.
- **model tiers** (`model-tier` family): the names `basic`, `pro`, `ultra` are xml-wf's (`skills/xml-wf/references/build.md`, Model selection); the model each binds to is this skill's own (`references/execution-profiles.md`). The order of a model's sources on Pi (a model named outright, then the environment's setting for the tier, then the skill's binding, with no fall to a lower source; `references/delegation-contract.md` §2) is the same as xml-wf's (`references/run-llm.md`, Preparation step 4): whoever changes it on one side reads the other.
- **xml-wf.** No shared file and no propagation obligation, but three things are read on the other side when one changes. The restart gate: `stop_observe.js` and `judge_gate.js` here and `wfrun stop` and `wfrun judge` there implement one contract twice, and xml-wf's `AUTHORING_CONTRACT.md` lists what they share. The step-split criterion: the `stepDesignCriteria` fragment here, `references/build.md` and `references/spec.md` there, and `skills/create-skill/`; they differ on purpose (here a difference of mode or effort is no reason to split, there a change of role, mode or rules is a boundary), so do not align them. The decision contract above. A change here that looks generally useful is a suggestion to xml-wf's maintainer, not an obligation.
- **The orchestrator family** in the same registry tracks citations of this skill by name or path in other repositories, and the host literals this skill reads: the child check's `scope` value (`SKILL.md`, Start) and Pi's model settings, their states and the explicit model channel (`scripts/binding.js`, `references/delegation-contract.md` §2, `references/harness-pi.md`). A rename or a move of `SKILL.md`'s sections, or a change to what this skill reads of those literals, reaches the other side through it.
