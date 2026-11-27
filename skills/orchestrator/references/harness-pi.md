# Harness reference — Pi

Read this when Step -1 resolved the harness to Pi. Pi's built-in tools are
`read | bash | edit | write | grep | find | ls`: no subagent tool and no
background commands. A host may publish a `subagent` tool on top of them;
**Route selection** below decides, before the first delegation, whether that
native route is available. A v2 run delegates only through it — the restart
judge included. A fresh `pi -p` process started from the `bash` tool (the CLI
route; **P1 delegation** and **P2 time-bound** go through the `bash` tool)
is described below for its stop-observation mechanics and recorded runs, and
is not a fallback.

## P0 — Paths (resolve once, before the first delegation)

Two absolute paths under two different, non-interchangeable roots. Resolve each
with its own command, record both in the run index (prose above the JSONL
block), reuse them for every turn. A failed command → `blocked`; never search
for the file.

- `<pi-cli-entry>` — root = **the npm global prefix**: `npm prefix -g`, joined
  with `node_modules/@earendil-works/pi-coding-agent/dist/cli.js`.
- `<pi-reply>` — root = **the agent dir**:

```
node -e "console.log(require('path').resolve(process.env.PI_CODING_AGENT_DIR || require('os').homedir() + '/.pi/agent', 'skills/orchestrator/scripts/pi_reply.js'))"
```

  The output is the whole path in platform form and honors
  `PI_CODING_AGENT_DIR` (the shadow-agent-dir lever in
  `docs/skills/orchestrator/AUTHORING_CONTRACT.md`). Never hard-code
  `~/.pi/…`: under `MSYS_NO_PATHCONV=1` the tilde form fails with
  `Cannot find module 'C:\c\Users\…'`.

Every other helper script of this skill sits in the same directory as
`<pi-reply>`; `<pi-scripts>` below means that directory. It is not a third
resolution.

## Route selection — native availability (before the first delegation)

A host may publish a `subagent` tool. One run-level availability read decides
whether a run may delegate at all. What a call reveals is not checked
beforehand: make the call as The subagent route says and classify its result.
A turn does not move to the CLI route.

Once per run, before the first delegation, call the read-only
`delegation_contract` tool with `{"operation":"observe"}`. It returns the
native route's `available|unavailable` with a reason string (delegation disabled by
configuration, profile invalid, tool absent), the constraints it enforces,
the per-effort setting states, and on current builds `requestFields`.
`unavailable` is `blocked` before any
delegation, quoting the reason. No permission is read or computed: whether
a `tool_call` handler (taskflow's, for one) is registered, or an extension
failed to load, decides nothing — a refusal is decided per call at the
host's boundary and classified afterwards (the contract's host-result
table). If the session has no `delegation_contract` tool, the running build
predates the contract and cannot pin a model → `blocked`, naming the old
build. A build that still answers in the earlier vocabulary (overall
`allow|deny|unknown`, route states `permitted|unsupported|denied|unknown`;
pi-extensions `ea1007a` / pi-studio `52a0444`) is read only for its native
route state: `permitted` counts as available; any other value is treated
as `unavailable` and quoted as that build's answer (a transitional stop, no
worse than before). The CLI entry of any answer is ignored. A tool being
present is never itself a ground, and no live agent is launched to
discover any of this.

Route selection does not choose effort, tools, or cwd. Record the route and
reason in the run index prose (above the JSONL block). How far the subagent
route under this contract has been exercised on a live host is under Residual
risks.

### Resolve model and thinking before approval

Choose the source under the Delegation contract, then build `request` for
`delegation_contract` `resolve`:

| Model source | Runtime thinking present | No runtime thinking |
|---|---|---|
| runtime | `{model, thinking}` | `{model}` (host-inherited) |
| environment (`configured`) | `{effort, thinking}` | `{effort}` (candidate thinking) |
| skill | `{model, thinking}` | `{model, thinking}` from the chosen profile row, or `{model}` if its thinking cell is `-` |

For any request containing `thinking`, first require the run's `observe`
result to include `thinking` in `requestFields`. Otherwise stop planning as
`blocked`: `host build predates request.thinking; update it`. This applies
to both runtime and skill requests. A thinking request needs the explicit
model channel. Use the host's `blocked`, `invalid` or `unavailable` reason
if resolution fails; do not clamp the level or retry without thinking.

On `resolved`, check that `binding.thinking.policy` is `fixed` and
`binding.thinking.level` equals the requested level whenever `request`
contains `thinking`. A missing or mismatched binding is `blocked` before
approval, even if the host returned a reference. Use the checked binding
and the opaque returned `resolutionRef` in the plan. For example, a configured
`basic` profile and `(thinking: high)` send `{effort: "basic", thinking:
"high"}`; do not select a candidate model yourself.

### The subagent route

- One launching `subagent` call per turn, single mode (`agent` and `task`), with
  `nested: false`: generate the complete argument object using `references/turn-assembly.md`, save it, run `dispatch-check` on the saved file (Execution step 2), and pass it unchanged. `task` is the assembled prompt, the binding is the approved
  `expectedResolution` (resolve with `delegation_contract`
  `{"operation":"resolve"}` — `agent`, `request` as above and
  `requiredEffort` when classified — approve, then pass the returned
  `resolutionRef` alone as the selection; no `model`, `effort` or `thinking`
  on `subagent`. Give the call the same `agent` and
  `agentScope` as the resolve), and the top-level `timeout` is the turn's deadline (P2),
  counted from the call. A build without the published contract has no pinning field, and
  the run has already stopped at Route selection: a call is never made with an
  unpinned free-form model.
- The call that launches the child may return before the child has finished,
  with a status instead of the child's text. The tool's own description says
  how to wait for the child, poll it, steer it and stop it: follow that
  description, and never take a status for the turn's result. The rules below
  read the result the tool returns once the child has ended.
- A parallel group (SKILL.md, Execution) launches one such call per turn,
  each generated, saved and `dispatch-check`ed on its own, with its own
  `timeout`, and waits for each child as the tool's description says; a
  turn's result is read only once its own child has ended. The children run
  concurrently when the launching call returns before its child ends, and
  when one message's calls overlap: measured 2026-11-28 on a Pi Studio host
  (settings revision `5fc85f3b`, a build whose call returned the finished
  result), two calls from one message started 2 ms apart, ran their commands
  in the same seconds, and each returned its own control line and result.
  Each finished result's control line carries its own `run=`, `started=` and
  `returned=`; record them in the run index prose, where children that ran
  one after another show up. A host whose results cannot be told apart per
  call runs the group in order. Never the `tasks` array, the CLI or another
  binding to get concurrency.
- Past any status header the tool prints first (one JSON line and a blank
  line), the leading `[subagent]` lines of the returned content are the
  tool's, not part of the turn's reply: on a pinned call `evidence=…` comes first, then the
  control line `outcome=…` (with `run=…` once a child session exists). Split
  them off. Read the turn's status from the child's own text, by Execution
  step 3, only when the control line says
  `outcome=completed` and shows no `unconfirmed_descendants`. Any other outcome
  (`stopped`, `stop_unconfirmed`, `error`, `not_started`), `completed` with
  `unconfirmed_descendants`, no control line, or one that does not parse, is a
  turn that reported nothing: `aborted`. The exception is a result whose
  evidence shows the turn never started: the contract's host-result table
  classifies it (a refusal is `blocked`, a changed resolution `stale-plan`).
- This route has no stop observer, so an `aborted` attempt on it has an
  `UNCONFIRMED` stop and Execution step 4's restart gate refuses it:
  `needs-human`. The control line's outcome goes in the run index prose (above
  the JSONL block); the delegation record's `call_ref` follows the `call_ref` rule of the Delegation contract (delegation records).

## P1 — Delegation (CLI route)

A v2 run never dispatches through this route, and the restart judge does not
use it either (Route selection). The mechanics below remain for the restart
gate's stop-observation tooling, for reading recorded runs, and for any future
pinned CLI launcher the host may publish.

A blocking, non-interactive `pi -p` call from the `bash` tool; the assembled
prompt is the **positional message argument**.

<!-- pi-cli-launch-contract:begin -->
**Pi CLI launch contract.** The CLI route starts a fresh, non-interactive pi
process from one `bash` call. These rules are common to every skill that does
it; the options each skill adds follow the block.

- **Entry.** `<pi-cli-entry>` is
  `<npm prefix -g>/node_modules/@earendil-works/pi-coding-agent/dist/cli.js`.
  Resolve it once per run with `npm prefix -g`; a failed command stops the run.
  Never search for the file.
- **Straight to node.** Launch `node <pi-cli-entry>`. Never `pi`, `pi.CMD`,
  `pi.ps1` or any shell-resolved launcher: the cmd.exe layer of the npm shim
  cuts the argument at its first newline, with exit 0 and no stderr.
- **Non-interactive, message on argv.** `-p`, then the message as the positional
  argument. Never `@<file>`: pi treats the include as content to reason about
  and may refuse it as prompt injection.
- **Stdin closed.** `< /dev/null`, always. pi reads stdin whenever it is not a
  TTY (`readPipedStdin()`, no timeout): an open stdin hangs the child with empty
  stdout and stderr, and a stdin that carries bytes is prepended to the prompt
  with no separator.
- **No skills.** `--no-skills`. Never `--skill`: a child that can load a skill
  can start the next orchestrator.
- **Transcript kept.** `--session-dir <session-dir>` keeps the child's session
  on disk, out of the real session store. A skill's own text names any launch
  that keeps none (`--no-session`).
- **Model.** `--model <resolved name>` on every launch: pi has no inherited-model
  path.
- **Git Bash.** Put `MSYS_NO_PATHCONV=1` in front: a positional argument that
  begins with a POSIX-looking path is otherwise rewritten. Never
  `MSYS2_ARG_CONV_EXCL='*'`, which breaks node's own path. Write every path
  handed to node in Windows form (`C:/...`). Assign the message to a shell
  variable in its own statement first and pass `"$PROMPT"`: an inline
  multi-line message dies at bash parse time.
- **Deadline.** Pass the `bash` call's `timeout` (seconds) explicitly: the tool
  has no default. When it passes, the tool kills the call's whole process tree.
  That kill is the stop request; it does not confirm the stop.
- **Record the processes.** Run the CLI in the background of the same call, take
  its `$!`, translate that and the shell's own `$$` to Windows PIDs with
  `/proc/<pid>/winpid`, and hand both to the skill's recorder before the call
  waits for the CLI: a stop is confirmed only against the processes recorded
  here. A recorder that fails must not stop the launch; that attempt then can
  never confirm a stop. Keep the call several statements long: when the whole
  call is one command, bash can replace itself with it, and `$$` then names
  that command instead of the shell.
<!-- pi-cli-launch-contract:end -->

What this skill adds to the contract:

- `ORCHESTRATOR_DEPTH=1` — recursion guard, layer 1. Step -1 stops on it. Pi's
  `bash` tool passes `process.env` to children (verified end-to-end).
- `--no-skills` is layer 2. Both layers are required; an unbounded recursive Pi
  subagent swarm has happened.
- `--model` — pass the turn's approved binding on every launch. A rejected model → the
  extractor does not run → missing status → `aborted`; the CLI had started, so
  the restart gate decides (`aborted` handling below).
- `--mode json` — event JSONL, one object per line: `session`, `agent_start`,
  `turn_start`, then `message_start` / `message_update`* / `message_end` per
  message, then `turn_end`, `agent_end`, `agent_settled`. `pi_reply.js` takes
  the **last** `turn_end` (one per tool round), requires
  `.message.stopReason === "stop"`, concatenates its `{"type":"text"}` blocks
  in order, and drops `thinking`. `.message.usage` carries
  `{input, output, cacheRead, cacheWrite, totalTokens, cost:{...,total}}`.
- `--session-dir <run-dir>/sessions` keeps the child transcript on disk (Execution
  step 4's promise). Never `--no-session`.
- The recorder is `stop_observe.js pids` (its header says what it records and
  when it refuses). `<stem>` is `<run-dir>/<turn-key>-<attempt>`, one per
  attempt, in the existing run directory. It is silent on success. A stop is
  observed against this record (`aborted` handling below).

**Prepare the message before this call.** Use the file-writing tool, not a
shell heredoc, to save the assembled prompt as UTF-8 at
`<run-dir>/<turn-key>-<attempt>-prompt.md`. Use that attempt's own path for
normal, recovery, decision and re-run turns; never overwrite an earlier
attempt's file. Retain it with the run. The judge's launch message has a
separate path, specified below. This short call reads the file into the
positional argument; it does not use Pi's `@file` include or stdin. Keeping
only the path in the command avoids truncating a long Git Bash `-c` script;
it does not remove the OS limit on the later node argument vector.

A failed write stops the run `blocked` before calling the shell. In the call,
read failure or empty content exits 64 with the fixed diagnostic prefix
`orchestrator: prompt preflight failed`. Treat that diagnostic as
`blocked`, not `aborted`: record the path, failure stage and actual diagnostic
in run index prose, then stop. There is no delegation, attempt record, stop
observation, judge or retry. This takes precedence over the direct re-run
rule for commands rejected before launch. Do not classify an arbitrary exit
64 without that prefix as this preflight failure. Once the CLI starts, its
failures keep the existing `aborted` handling.

Invocation shape (substitute the P0 values; do not re-derive them):

<!-- pi-cli-launch-line -->
```
PROMPT_FILE="<run-dir>/<turn-key>-<attempt>-prompt.md"
PROMPT=$(< "$PROMPT_FILE") || {
  printf 'orchestrator: prompt preflight failed: cannot read %s\n' "$PROMPT_FILE" >&2
  exit 64
}
[[ -n "$PROMPT" ]] || {
  printf 'orchestrator: prompt preflight failed: empty %s\n' "$PROMPT_FILE" >&2
  exit 64
}
MSYS_NO_PATHCONV=1 ORCHESTRATOR_DEPTH=1 node <pi-cli-entry> -p --mode json \
   --model <the turn's resolved model> \
   --no-skills --session-dir <run-dir>/sessions "$PROMPT" \
   < /dev/null > <run-dir>/raw/<turn-key>-<attempt>.jsonl &
child=$!
node <pi-scripts>/stop_observe.js pids --stem <run-dir>/<turn-key>-<attempt> \
   "$(cat /proc/$child/winpid)" "$(cat /proc/$$/winpid)" \
   || echo "processes not recorded" >&2
wait $child \
   && node <pi-reply> <run-dir>/raw/<turn-key>-<attempt>.jsonl
```

- **You read only the extractor's stdout** — the reply text. The `--mode json`
  stream is megabytes per run and overflows the `bash` result budget into a
  temp log; never parse it in a turn.
- `<run-dir>/raw/` and `<run-dir>/sessions/` are created with the run
  directory; `>` does not create directories. The raw path is the attempt's
  `delegation_ref`; its first `session.id` joins it to the child transcript.
- `wait $child` hands the CLI's exit status to `&&`: a CLI that failed never
  reaches the extractor.
- Extractor exit non-zero → one stderr line, empty stdout → no `status:` line
  → `aborted` via Execution step 4. Exit 3: no `turn_end`. Exit 4: the terminal
  `turn_end` did not stop cleanly (`stopReason` / `errorMessage` named). Exit 2:
  usage or read error. Tests: `scripts/pi_reply_test.sh`.

Cold start is ≈15 s per one-shot `pi -p`; a turn under a minute old is not
stalled.

## P2 — Time-bound (the turn's deadline)

Every delegated turn has a deadline: the value the approved plan shows for it
(`SKILL.md`, Turn plan and index).

- The subagent route: the call's top-level `timeout` is the deadline. It is at
  most the `constraints.maxTimeoutSeconds` that `delegation_contract` `observe`
  returned at Route selection.
- The CLI route: pass the deadline as the `bash` call's `timeout` (seconds)
  explicitly — the tool has no default; its maximum is
  `MAX_TIMEOUT_MS = 2_147_483_647`.
- An inserted decision turn's deadline is decided like any other turn's. A
  `--decider=human` wait makes no call.
- A re-run passes the seconds on its gate's `ALLOW` line instead (Re-run
  keying).
- A stop inside a turn — a hang, a stalled generation — is found by polling
  the child as the tool's own description says, and by the deadline.
- On the CLI route a timeout runs `killProcessTree` and the tool result is the
  string `Command timed out after <N> seconds`, verbatim.
- On the CLI route nothing arrives late: P2 *is* the `bash` call, so the
  orchestrator holds either the reply or the timeout, never one after the
  other. The completion check after the stop (`aborted` handling) is the last
  look at the turn. No grace window.

## `aborted` handling (Execution step 4) — CLI route

A v2 run does not reach this section. Its turns go through the subagent
route, whose `aborted` attempt has an `UNCONFIRMED` stop and ends
`needs-human` ("The subagent route" above), so on this facet the restart gate
never issues a judge. The moves below, including the native judge launch in
move 4, apply to recorded CLI-route runs and to a subagent route that one day
gains a stop observer; `issue` still takes the CLI raw stream (`--raw`), which
the subagent route does not produce. Until both change, no judge runs here.

The moves of `SKILL.md`'s restart gate on this route, after a call that
returned `Command timed out after <N> seconds`, or one whose extractor gave no
reply ending in a well-formed `status:` line. `<S>` is the attempt's stem,
`<run-dir>/<turn-key>-<attempt>`. Read only what the scripts and the extractor
print: the child's partial output stays on disk under `--session-dir`; record
the session path in the run index.

1. **Stop request** — already made: the timeout killed the call's process
   tree, and a call that returned before its timeout has ended.
2. **Observe the stop.** It blocks for at most 60 s, plus up to 20 s when the
   check of a recorded process, begun before the window ended, has not returned:

   ```
   node <pi-scripts>/stop_observe.js pi-cli --stem <S> --cause <deadline|ended> --deadline <the timeout passed on the call>
   ```

   `--cause deadline` after the timeout message, `ended` otherwise.
   `CONFIRMED` (exit 0) only when every process the launch line recorded is
   gone. An attempt whose launch recorded none (`processes not recorded`) is
   `UNCONFIRMED`, and so is anything but the word `CONFIRMED`. A verdict
   missing from the tool result: run the same command again — the first
   verdict answers every later call.
3. **Completion check**, after a timeout: `node <pi-reply>
   <run-dir>/raw/<turn-key>-<attempt>.jsonl`. A reply ending in a well-formed
   `status:` line means the turn finished before the kill: classify it by
   Execution step 3 and record the timeout as superseded. Otherwise the turn is
   `aborted`.
4. **Gate.** No denial check exists here. `UNCONFIRMED`, or a turn key that
   already ran again → no restart, `needs-human`. Otherwise, before issuing
   the judge, save this fixed launch message with the file-writing tool as
   UTF-8 at `<S>-judge-launch-prompt.md`:

   `Read <S>-judge-prompt.md and execute its instructions. Use only these tools: read, grep, write. Reply to me with the single line it asks for.`

   `<S>-judge-prompt.md` is the instruction file `issue` will create, not the
   launch message: never write over it. A launch-message write failure stops
   `blocked` without issuing a judge. Once the message is saved, issue once:

   ```
   node <pi-scripts>/judge_gate.js issue --stem <S> --deliv <the attempt's deliverable path, or -> --raw <run-dir>/raw/<turn-key>-<attempt>.jsonl --session-dir <run-dir>/sessions
   ```

   It prints one line, `<prompt> (judge, model=ultra, tools=Read,Grep,Write,
   record=<record>, timeout=<seconds>, description=<d>)`; anything else (a
   refusal, exit 1; exit 64 or 70) is `needs-human`. The timeout counts from
   `issue`, so launch the judge in the very next call, through the subagent
   route ("The subagent route" above): one `subagent` call whose `task` is the
   already-written launch message (the content of `<S>-judge-launch-prompt.md`),
   binding the `ultra` policy class's model and thinking — resolved and
   approved before `issue` under the same source and realization rules above,
   the profile row being the default — by passing the approved `resolutionRef` as
   `expectedResolution`, with `timeout` the printed timeout. Never the CLI. If
   the model resolution, approval or launch preparation is not complete before
   `issue`, do not issue: stop. No file-writing call is placed between `issue`
   and launch. The judge's tool restriction (read, grep, write) is in the
   launch message only; the host does not enforce it. Split off the leading
   `[subagent]` lines as above; the rest of the child's text is the judge's reply; check it:

   ```
   node <pi-scripts>/judge_gate.js check --stem <S> --reply "<the judge's reply, verbatim>"
   ```

   `ALLOW <seconds> <record>` (exit 0) → re-run, keyed as below. `REFUSED`
   (exit 1), no verdict word, or a judge call that timed out or gave no reply
   → `needs-human`. Record one line in the run index prose: the judge's raw
   path, the check's output line, the record path.

### Re-run keying

- A re-run is the next attempt number of the same turn key: regenerate the
  same prompt with `references/turn-assembly.md`, except its deliverable line, which names the attempt's own path
  (Execution step 4; the `attempt` record's `file`); its own raw path and
  stem; the `bash` `timeout` from the `ALLOW` line. No
  keyed watchdog exists, and nothing of an earlier attempt is overwritten: raw
  paths and stems are numbered per attempt, child sessions are UUID-named.
- A prompt-file write failure or the preflight diagnostic is terminal
  `blocked` as P1 specifies; it never takes this direct re-run path.
- A command the shell rejected started nothing: record it
  (`reported_status: null`, `effective_status: "aborted"`, `file: "-"`) and
  re-run it directly as the next attempt number (Execution step 4), with the
  turn's own `timeout`. Re-issuing under the same key makes two commands name one
  attempt (`U-COMMAND-ATTEMPT` in the adaptive audit).

## `--decider=human` waiting

Works as on Claude Code with nothing built: the orchestrator blocks on `bash`
only during a delegation, so ending its turn at a step boundary presents the
request — an interactive `pi` session continues on the answer, `pi -p` ends the
run (the intended degradation). Unrelated to the `-p` on the delegation line:
every delegated turn is headless and never waits.

## Denial check

None. Core pi has no permission layer of its own. A host such as Pi Studio
adds guards (shell guard, workspace sandbox, permission gate, protected paths)
that a native child also carries, and an extension may refuse a call from a
`tool_call` handler — but none of them publishes a transcript form this skill
can scan, so there is no `deny_scan.sh` counterpart. For `blocked` this means
SKILL.md's machine-detected source does not exist here; a refusal reaches the
run only as a refused call or in the child's own report, and otherwise the
weight sits on the self-judged clause in the injected prompt, including its
"unless a rule permits it" half. Do not carry over Claude Code intuitions.
There is no pre-delegation permission check either: refusals are classified
afterwards (the contract's host-result table). Route selection reads
availability, not permission.

## Residual risks specific to this harness

- On a build whose `subagent` call blocks until its child ends and that runs
  the calls of one message one after another, a call already issued in that
  message still starts after an earlier one returned a non-`ok` status, so
  "launch no further planned turns" can be broken there.

- The call's own behavior is not checked before the first call. A shortfall
  in enforcement of recursion suppression or skill disablement surfaces only
  at or after launch. The planning-time thinking capability check above is
  separate.
- `timeout` kills a legitimately slow turn exactly as hard as a hung one; what
  finds a stop inside a turn before the deadline is the parent's poll (P2).
- Both recursion layers live on the same command line; a delegation written
  without them defeats the guard at once, and nothing outside that string
  enforces them.
- A `CONFIRMED` stop speaks only for the processes the launch line recorded
  (the CLI's node and the shell around it): their descendants, detached or
  not, and anything done outside files are not observed. That the recorded
  node is the process doing the work is unverified on a real host.
- Builds that publish native `available|unavailable` with a reason
  (pi-extensions `ea497f6`, pi-studio `00bcd6a`) carried one live run in a
  taskflow-enabled session (a `tool_call` handler loaded): observe
  `available`, resolve, approval, pinned launch, evidence with approved =
  dispatched = reported, a completed turn, and a ledger that validated and
  audited. One run of one survey turn; recovery, decision and parallel paths
  were not exercised live. Older builds (pi-extensions `ea1007a`, `fd9a789`;
  pi-studio `52a0444`) still compute a permission state that reads `unknown`
  under any `tool_call` handler; Route selection reads them as stated
  there, and a run in such a session stops before delegating. Further
  published limits to carry into any claim: the
  launch-time payload guard holds only for providers honoring the before-send
  payload callback (not a universal transport boundary), and the unpinned
  legacy model path still expands aliases/prefixes — v2 runs never use it,
  since the binding must be pinned.
- From pi-extensions `c647291` a taskflow child (`child-ledger` mode) runs
  taskflow's project-notes scan denial too; on older builds that denial does
  not reach the child. The denial judges the `grep` tool only: a scan through
  `bash` or `find`/`read` is not judged, in the parent or the child, so it does
  not make a project-notes scan impossible in a child.
