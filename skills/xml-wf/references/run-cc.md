# Run mode (run-cc): validate, execute, report

**Control flow is handled deterministically by wfrun. Never interpret the XML
yourself and perform steps on its behalf.**

This is the **claude CLI backend** of batch execution: every step, debug
diagnosis and replan builder runs as an isolated `claude -p` call. `wfrun run`
selects it with `--backend cc`, and the default `--backend auto` picks it when
`CLAUDE_CODE_SESSION_ID` is set. Where claude is unavailable or unwanted, the
pi backend runs the same workflows with two exceptions it refuses at startup —
see `references/run-pi.md`.

## Procedure

### 1. Static validation
```bash
$WFRUN validate <xml>
```
If there are errors, report them and **stop** (do not fix them yourself —
fixing belongs to Build mode). List warnings and confirm with the user whether
to proceed.

### 2. Confirm parameters
Show the step tree and `<param>` list via `$WFRUN plan <xml>`. Confirm values
for `required` parameters with the user (skip if defaults cover everything).

### 3. Execute
```bash
$WFRUN run <xml> -p key=value ... --permission-mode acceptEdits --inherit-model <model>
```
- Add `--permission-mode acceptEdits` for workflows that write files. wfrun
  forwards it only to steps whose `tools=` can write — read-only steps
  (survey/review with e.g. `tools="Read,Grep,Glob"`) never see the widened
  permission, so restricting tools per step is worthwhile
- Add `--inherit-model <model>` with the model this session is currently
  running as (a concrete identifier, not a canonical difficulty class — it is
  used as-is). Without it, a step with no `model=` of its own (no step
  attribute, no role-frontmatter default) falls back to "claude configured
  default" rather than this session's model, and a `note:` line at run start
  names which step(s) did
- Start the run in the background and report progress by watching
  `status` / `step_count` / `cost_usd` in `runs/<name>_<ts>/state.json`.
  A run dir is never reused: when the name is taken, `-2`, `-3`, ... follow
  `<ts>`. Read the path from the `run dir:` line wfrun prints to stderr at
  start
  - Each check is one call that returns as soon as the wfrun process has
    exited, and otherwise on its own before the call's deadline (e.g. a loop
    that rereads state.json every few seconds); never a fixed-length sleep,
    which keeps waiting after the run has finished
  - While that process is alive it holds `runs/<name>_<ts>/run.lock`. A second
    `run --run-dir` or `resume` of the same run dir exits 2 (`error: run dir …
    is in use by another wfrun process`) before it writes or launches
    anything. Do not resume a run that is still going: wait for it to finish,
    or stop it first

### 4. Report results
On success, report:
- Deliverable paths (files named in tasks, plus `runs/<ts>/outputs/`)
- Step count and total cost (state.json)
- Notable events (`while-max-reached`, `failed-ignored` steps, `replan`
  regeneration attempts — see events.jsonl; generated continuations are saved
  under `runs/<ts>/replans/`)

## On decision (exit 4)

The report includes the reason and question. `options: none` accepts only
`option: none` followed by the requested input. `options: approval` accepts
only `option: 1` (approve the named work) or `option: 2` (decline), without
additional text. Neither can be settled by a model. Declining reports
`not-approved` (exit 4) in both the verdict and `state.json`. Report the
terminal stop. Do not present other requests or try to resume this run. If
several answers were submitted together, only the declines are applied.

A step raised a `DECISION:` request — a fork it may not settle alone
(`references/spec.md`, "Decision requests"). **This is not a failure**: nothing
went wrong, the run stopped to ask.

Under the default `decider="human"`, the run's own stdout is the interface: it
prints each request's payload path, its numbered options, the answer-file path
and the exact resume command. Relay that to the user; when they have written
the ruling (first line `option: <N|none>`, then free text — or told you what
to write, in which case write exactly that):

```bash
$WFRUN resume runs/<ts>/ --answer <step_id>=<answer file>
```

The run continues from the recorded state — either adopting the payload's own
output without re-running the step (form (a)) or re-running it once with the
ruling injected (form (b)); the report says which and why. A bare `resume`
without `--answer` re-prints pending requests when the run is still
`awaiting-decision`. An already-answered request is never re-answerable.

Under `decider="llm"` there is normally nothing to do — an adjudicator settles
the fork in-process and the run continues. It still stops (exit 4) when the
adjudicator escalates (irreversible / outward-facing / goal-changing forks, or
whenever it is unsure), when its ruling is unusable, or when the per-visit cap
(2 llm rulings) is spent — in every such case answer it as above; the human
path is always open. Adjudication cost appears in `cost_usd` and counts
against `budget-usd`.

## On failure / resume (resume mode enters here)

1. Present `error` from `state.json` and the failing step's
   `runs/<ts>/steps/<id>_<n>/prompt.md` and `result.json` (key points of the tail)
   - For a `denied` step, the refused call may be listed only in that
     directory's `stream.jsonl` (an earlier result event), not in `result.json`.
   - A refusal is not transient. Resuming as-is hits the same refusal, so widen
     the step's `tools=` / `--permission-mode` or change the task first.
2. Analyze the cause and offer the user options:
   - **Resume as-is** (transient failure): `$WFRUN resume runs/<ts>/`
   - **Fix then resume**: edit the failing task text in the run dir's
     `workflow.xml`, then resume (do not change already-succeeded step
     definitions; succeeded steps — including replan generations — are not re-run)
   - **Fix the source XML** (design problem): revise via Build mode and start a new run
3. Never re-run the same failure repeatedly without user instruction
4. `resume` exiting 2 is not a step failure: nothing ran and the run dir is
   unchanged. The `error:` line says why — another process still holds the
   run dir (wait for it, or stop it), or an `--answer` was unusable (fix the
   answer). Never loop `resume` on exit 2

Resume may need `--base-dir` (the directory agents/rules resolve against —
normally where the source XML lives). See `$WFRUN resume --help`.

`resume` takes no `--inherit-model` of its own: it reads the value the
original `run` recorded in `<run-dir>/inherit_model.json`, so a step that only
executes after the resume gets the same model resolution the run started with.
A run directory without that file resumes as if none had been given.
