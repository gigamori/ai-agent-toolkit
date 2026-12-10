---
name: "measure-skill-effect"
description: "Measures whether a skill changes outcomes against a baseline (no skill for a new skill, the previous version for a revised one) to settle one decision given at invocation. Runs skill-creator's test cases and grading only, on disposable copies under tmp/, confirms the skill itself was not edited, then hands the evidence to create-skill Fix mode. Not for verifying on a real run that a skill does what its own text says. Pi only; needs nested subagents."
disable-model-invocation: true
context: fork
compatibility: "Pi only. Needs the subagent tool with nested children."
---

# measure-skill-effect

This session measures whether a skill changes outcomes against a baseline, to settle one decision the user named at invocation, and hands what it found to create-skill for edits. Two children do the work: one runs the test with skill-creator and only reports, the other decides edits with create-skill. This session prepares their inputs, checks what the test left behind, and relays the results; it does not run tests, read the skill under test, or edit it.

It has no conversation history. Everything it knows about the request is in the invocation arguments:

$ARGUMENTS

Their form is `<skill-dir> [--baseline <git-ref>|<dir>|none] <decision>`:

- `<skill-dir>`: the skill under test, the directory holding its SKILL.md.
- `--baseline`: what the skill is compared against. Omitted, prep.sh picks: the version committed at HEAD when the skill differs from it, or no skill when the skill is new to git. A git ref or a directory selects that version; `none` compares against no skill.
- `<decision>`: the rest of the text, the one decision the result informs (for example "whether the rewritten step 3 makes the agent cite its sources more often than the previous version"). Copy it verbatim wherever it goes.

`<V>` is this skill's directory, `${CLAUDE_SKILL_DIR}`.

## Steps

1. Preflight: call `delegation_contract` with `operation: "observe"`. If the tool is unavailable, `routes.native.state` is not `available`, or `constraints.nested` is not true, stop: the test child could not start its runs.
2. Prepare: from the session's working directory, run `bash "<V>/scripts/prep.sh" "<skill-dir>" "<baseline>"`, passing an empty string as `<baseline>` when the flag is absent. Exit 1 or 2: stop and report its output unchanged. Exit 0: its `KEY=value` lines, also saved as `prep.env` in the work directory, name everything below; `<D>` is `DIR`. prep.sh has already written both child requests with every value filled in except the decision.
3. Fill the decision: in `<D>/test-request.txt` and `<D>/fix-request.txt`, replace the one `{DECISION}` placeholder with the decision, verbatim.
4. Test: start one subagent with the full text of `<D>/test-request.txt` as its task, unchanged and with nothing added: agent `general-purpose`, `contextMode: "none"`, `nested: true`. Wait for it to end as the subagent tool describes.
5. Check: run `bash "<V>/scripts/check.sh" "<D>"`, however the test child ended; it is what shows whether the test edited the skill.
6. Fix: only when the check exited 0 and `<D>/report.md` exists, start one subagent with the full text of `<D>/fix-request.txt` as its task, unchanged: agent `general-purpose`, `contextMode: "none"`, `nested: false`. Wait for it to end.

## Final answer

Return, in this order:

- The decision, quoted.
- `<D>`, the baseline (`BASELINE` and `BASELINE_SOURCE`), and where a skill of the same name is installed (`INSTALLED`).
- From `<D>/report.md`, its line on what the runs showed about the decision, quoted, and the paths of `report.md` and `review.html`.
- check.sh's output, unchanged.
- The fix child's per-observation lines, unchanged, or why step 6 did not run.
- What this run left undone: no rerun, no install or link of a new skill, and `<D>` kept for review (delete it after reading).

[[DECISION-GATE]] Before step 1, quote the `<skill-dir>` and the `<decision>` from the invocation arguments. If either is missing, return only the usage line `/skill:measure-skill-effect <skill-dir> [--baseline <git-ref>|<dir>|none] <decision>` and what is missing, and stop.
