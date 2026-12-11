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
block), reuse them for every turn. A follow-up run (`SKILL.md`, Follow-up runs)
reuses both and records them in its own index. A failed command → `blocked`;
never search for the file.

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

That read is the `observe` answer `SKILL.md` Step -1's child check kept from
the read-only `delegation_contract` tool (`{"operation":"observe"}`). Read it
once per run: the invocation's first run uses that answer, and a follow-up run
(`SKILL.md`, Follow-up runs) makes one new `observe` call at its start,
because route availability can change between runs and Step -1's probe is
not repeated. Within a run, do not call it again. It returns the
native route's `available|unavailable` with a reason string (delegation disabled by
configuration, profile invalid, tool absent), the constraints it enforces,
the per-effort setting states, and on current builds `requestFields`.
`unavailable` is `blocked` before any
delegation, quoting the reason. No permission is read or computed: whether
a `tool_call` handler (taskflow's, for one) is registered, or an extension
failed to load, decides nothing — a refusal is decided per call at the
host's boundary and classified afterwards (the contract's host-result
table). If the session has no `delegation_contract` tool — an old build, or a child whose agent's `tools:` allowlist leaves it out —
no model can be pinned and Step -1's child check could not run → `blocked`, naming
the missing tool. A build that answers in the earlier vocabulary (overall
`allow|deny|unknown`, route states `permitted|unsupported|denied|unknown`) is
read here only for its native route state (Step -1 reads its `scope` as on any
build): `permitted` counts as available; any
other value is treated as `unavailable` and quoted as that build's answer. The CLI entry of any answer is ignored. A tool being
present is never itself a ground, and no live agent is launched to
discover any of this.

Route selection does not choose effort, tools, or cwd. Record the route and
reason in the run index prose (above the JSONL block). How far the subagent
route under this contract has been exercised on a live host is under Residual
risks.

### Resolve model and thinking before approval

Choose the source under the Delegation contract, then build `request` for
`delegation_contract` `resolve`. This resolve is the turn's model binding and
names `general-purpose` whatever agent the turn runs as (a resolution reference
does not pin the agent); the agent has its own check below.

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

A runtime model request whose text ends in `:<level>`, the level a token of
the thinking vocabulary (a `--model` slot or free text; Delegation contract
§2.1), is split before `request` is built: `{model: <text before the colon>,
thinking: <level>}`. `selection.request` and the resolution's `grounds`
keep the whole text. Any other `:` stays in the model name.

On `resolved`, check that `binding.thinking.policy` is `fixed` and
`binding.thinking.level` equals the requested level whenever `request`
contains `thinking`. A missing or mismatched binding is `blocked` before
approval, even if the host returned a reference. Use the checked binding
and the opaque returned `resolutionRef` in the plan. For example, a configured
`basic` profile and `(thinking: high)` send `{effort: "basic", thinking:
"high"}`; do not select a candidate model yourself.

When the result of this resolve holds an `agent` whose `source` is `user` or
`project`, `general-purpose` is the user's or the project's own definition, not
the built-in: once per run, write an `agent` record (Delegation contract §5)
with `name: "general-purpose"` and `scope: null` (no `agentScope` was passed),
the other fields copied as Agent existence and definition (below) says. A
`built-in` source, or a result with no `agent`, writes no record.

### Agent existence and definition (before approval)

A turn whose agent is not `general-purpose` (Delegation contract §2.2) gets its
`agent` record from `delegation_contract` `resolve`, never from reading agent
files or settings. Once per distinct agent and scope of the plan, before the
plan is presented, call `{"operation":"resolve"}` with `agent: <NAME>`,
`agentScope: "both"`, and a `request` (and `requiredEffort` when classified) of
the shape one turn that uses the agent sends for its model. `both` lets a
project agent in only where the host judges the workspace trusted: otherwise
the host falls back to user scope, and `scope.effective` says so. Take nothing
from that call's `state`, `binding` or `resolutionRef`: the turn's model is
bound by its own resolve (Resolve model and thinking), which names
`general-purpose` with no `agentScope`, so a missing agent never decides the
model. Record the scope you passed as the turn's `dispatch_plan.agent_scope`.

Write the record (Delegation contract §5) from the outcome:

- The call fails with `Unknown agent: <NAME>` → `state: "not-found"`, `scope`
  the one passed, every other definition field `null`, `grounds` quoting the
  failure. Any other failure is `blocked` before approval, quoting it.
- The result holds `agent` → `state: "found"`; `agent.scope.requested`,
  `.effective`, `.projectTrusted` become `scope`, `effective_scope`,
  `project_trusted`; `source`, `tools`, `disallowedTools` and `model` are copied
  as returned (`source` `built-in` has `filePath` `null`); `agent.filePath`
  becomes `file`; `description` is `null`; `name` is the requested name.
- The call succeeds and its result holds no `agent` (a host build that predates
  the field) → `state: "tools-unknown"`, `source`, `file`, `model`,
  `effective_scope` and `project_trusted` `null`, `grounds` saying the result
  carried no agent record. The agent exists, so its tools cannot be checked and
  the table warns.

When `effective_scope` differs from `scope`, say so under `Warnings:`. The
record has no `extensions:`: `resolve` returns none, so the `Agents:` line does
not show an agent's extensions.

The step-design child's agent (`SKILL.md`, Step design) is checked with the
same `resolve` call, once per invocation, before its first launch, but with
`agent: "orchestrator-step-design"`, `agentScope: "user"` (the scope its
launch call carries) and the request of its own model (effort `ultra`); it
writes no `agent` record: the ledger does not hold that child. Pi loads
user-level agents from `agents/` in its agent directory (`~/.pi/agent` by
default; `PI_CODING_AGENT_DIR` or `--agent-dir` moves it), so the bundled
definition is found there only once the user links it:

```
ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"
```

With the agent directory moved, both paths start there instead. `Unknown
agent: orchestrator-step-design` is answered with that link: stop `blocked`
and give it. A result whose `agent.tools` is anything but `Read`,
`Grep` and `Glob` (any case; Pi reads `Glob` as `find`), or that carries no
`agent`, is `blocked` too. The `resolve` result is what the definition
declares, not what the child will hold; `step_design.js reply` checks that
from the child's record.

### The subagent route

- One launching `subagent` call per turn, single mode (`agent` and `task`), with
  `nested: false`: generate the complete argument object using `references/turn-assembly.md`, save it, run `dispatch-check` on the saved file (Execution step 2), and pass it unchanged. `task` is the assembled prompt, the binding is the approved
  `expectedResolution` (resolve with `delegation_contract`
  `{"operation":"resolve"}` — `agent: "general-purpose"`, `request` as above and
  `requiredEffort` when classified — approve, then pass the returned
  `resolutionRef` alone as the selection; no `model`, `effort` or `thinking`
  on `subagent`. The `subagent` call names the turn's approved agent and, when
  the turn records one, its `agentScope`: the values its agent check passed
  (Agent existence and definition). Record that `agent` in the turn's
  `dispatch_plan.agent` (omitted only for `general-purpose`) and any
  `agentScope` in `dispatch_plan.agent_scope` when the turn record
  is written, before the plan is presented (an approved turn record is never
  edited, so a scope not recorded there is not passed); `dispatch-check`
  refuses a call whose agent or scope differs from them and treats an
  unrecorded scope as none), and the top-level `timeout` is the turn's deadline (P2),
  counted from the call. A `decision-rerun` given a child record (`SKILL.md`,
  Execution 7.3) also carries `contextMode: "handoff"` and a `handoff` that is the
  generator's fixed sentence naming that file; the generator writes both, and
  `dispatch-check` refuses them on any other turn or naming a file outside the run
  directory. The sentence holds no project tag: the project still reaches the child
  only through the prompt's project block (`references/taskflow-pj.md`). A build without the published contract has no pinning field, and
  the run has already stopped at Route selection: a call is never made with an
  unpinned free-form model.
- The call that launches the child may return before the child has finished,
  with a status instead of the child's text. The tool's own description says
  how to wait for the child, poll it, steer it and stop it: follow that
  description, and never take a status for the turn's result. The rules below
  read the result the tool returns once the child has ended.
- **The child's session path.** A child's `childSessionPath` appears only in the
  status header (the first JSON line) of a `wait` or `status` result, never in a
  `stop` result or a `run` result. Take it from the first such result that
  carries it (a `status` call right after the launch, or the next `wait`) and
  write it at once in the run index prose: `child-session: <turn key> attempt
  <n>; path: <childSessionPath>`. Before a `stop` for an attempt that has no such
  line yet, call `status` once and take the path from it. A child whose results
  never carry the field has its session in memory only (the parent session has no
  file): once it has ended, write `path: none (in-memory)`. Take nothing else
  from those results into the index.
- **Child records.** `<source>` (`SKILL.md`, Child records) is `--pi-session
  <the path on that attempt's child-session: line>`. An attempt whose line reads
  `none (in-memory)`, or that has no line, has no record: extract nothing.
- A steer is yours to send only as that description says, and its wording is
  the tool's, not this skill's. A steer counts as sent only when its own result
  says so (`ok: true`, with its `runId` and `sentAt`); a result with `ok: false`
  is no steer. When one was sent, write its `runId` and `sentAt` in the run
  index prose at once: the child's finished result, including its control line,
  carries nothing about it. Execution step 3 then reads that attempt as
  `needs-human`, whatever its status line says.
- A parallel group (SKILL.md, Execution) launches one such call per turn,
  each generated, saved and `dispatch-check`ed on its own, with its own
  `timeout`, and waits for each child as the tool's description says; a
  turn's result is read only once its own child has ended. The children run
  concurrently when the launching call returns before its child ends, and
  when one message's calls overlap.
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
- **The step-design child** (`SKILL.md`, Step design) is one `subagent` call
  too, with the argument object `step_design.js launch` printed passed
  unchanged: the bundled agent with `agentScope: "user"`, `contextMode: "inherit"` (the child gets this
  conversation, so a constraint the user stated reaches it), `nested: false`
  (without it the host adds the `subagent` tool, whatever the definition
  says), the `expectedResolution` of its own `ultra` resolve, and the fixed
  `timeout`. There is no `dispatch-check` and no ledger record. Wait for it as
  for a turn; take its `childSessionPath` from a `wait` or `status` result as
  above (write no `child-session:` line: the `step-design:` line `reply`
  prints names the record), and once
  it has ended, whatever its outcome, run `step_design.js reply --run <run-dir>
  --pi-session <that path>` and read what it prints as `SKILL.md` Step design
  says. A child whose session is in memory only has no record to check: its
  reply is not taken, and the plan stops `blocked`.
- This route has no stop observer, so an `aborted` attempt on it has an
  `UNCONFIRMED` stop and Execution step 4's restart gate refuses it:
  `needs-human`. The control line's outcome goes in the run index prose (above
  the JSONL block); the delegation record's `call_ref` follows the `call_ref` rule of the Delegation contract (delegation records).
- Before reporting that stop, make the `aborted` attempt's child record file
  (`SKILL.md`, Child records), with no `--deliverable`. The stop report
  (Execution step 8) always carries the record line that `child_record.js`
  printed (`child-record: <turn key> attempt <n>; file: <file>; reply:
  <complete|cut|none>`), copied as it is and written as a line of its own that starts at column 0 (no leading whitespace), not
  inside a list item or inline code, and says in words what it means: for
  `complete`, that the child's last reply ended cleanly and is kept
  as it was; for `cut`, that the last reply was cut off and is kept as it was;
  for `none`, that the child gave no reply (a last message whose text is empty
  counts as none, and no earlier message's text stands in for it). For an
  attempt with no record, it says that no record exists. Running
  the turn again is the user's to ask for, as a follow-up run (`SKILL.md`,
  Follow-up runs); the file goes into no later call's `handoff` or inputs unless
  that run's todolist names it.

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

- `ORCHESTRATOR_DEPTH=1` — this route's recursion guard. Step -1 stops on it.
  Pi's `bash` tool passes `process.env` to children (verified end-to-end).
- No skill option: the launch passes neither `--no-skills` nor `--skill`, so
  the child may load skills (Delegation contract §1, Recursion and skills). A
  CLI child is not a host-marked child session, so `ORCHESTRATOR_DEPTH=1` is
  what stops this skill there.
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
   --session-dir <run-dir>/sessions "$PROMPT" \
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
- `<run-dir>/raw/` and `<run-dir>/sessions/` are created inside the run
  directory before the first launch (`run_dir.js new` creates only the
  directory itself); `>` does not create directories. The raw path is the attempt's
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
  returned in the run's `observe` read (Route selection).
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
the subagent route does not produce. While the subagent route has no stop observer and produces no raw stream, no judge runs here.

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
  attempt.

## `--decider=human` waiting

Works as on Claude Code with nothing built: the orchestrator blocks on `bash`
only during a delegation, so ending its turn at a step boundary presents the
request — an interactive `pi` session continues on the answer, `pi -p` ends the
run (the intended degradation). Unrelated to the `-p` on the delegation line:
every delegated turn is headless and never waits. The answer to this request is
one of the waits `SKILL.md` names (Follow-up runs, Which input is which), so
it continues the same run; once the run has ended, any other input that asks
for an autonomous mode's work is a follow-up run (`SKILL.md`, Follow-up runs),
not a continuation of this wait.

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

- A `status` or `wait` result taken while the child still runs carries the
  tool's `recentOutput`, a live tail of the child's output, beside
  `childSessionPath`. Every poll already returns it; the session-path capture
  adds at most the one `status` call after launch, and keeps none of it in the
  index. A child record file never reaches the parent's context this way: only
  `child_record.js` reads the session.
- A child record's last reply is the first text block of the last assistant
  message on the session's current branch that has one, as the subagent tool
  reports its output; that the two agree on a live host is held by the
  extraction rule, not checked on each attempt.

- On a build whose `subagent` call blocks until its child ends and that runs
  the calls of one message one after another, a call already issued in that
  message still starts after an earlier one returned a non-`ok` status, so
  "launch no further planned turns" can be broken there.

- The call's own behavior is not checked before the first call. A shortfall
  in enforcement of recursion suppression surfaces only at or after launch.
  The planning-time thinking capability check above is separate.
- `timeout` kills a legitimately slow turn exactly as hard as a hung one; what
  finds a stop inside a turn before the deadline is the parent's poll (P2).
- The CLI route's recursion guard is one variable on its command line
  (`ORCHESTRATOR_DEPTH=1`); a launch written without it defeats the guard at
  once, and nothing outside that string enforces it.
- A `CONFIRMED` stop speaks only for the processes the launch line recorded
  (the CLI's node and the shell around it): their descendants, detached or
  not, and anything done outside files are not observed. That the recorded
  node is the process doing the work is unverified on a real host.
- Recovery, decision and parallel paths of the subagent route are not
  exercised live. A build that answers in the earlier vocabulary reads
  `unknown` under any `tool_call` handler; Route selection reads it as stated
  there, and a run in such a session stops before delegating. Further
  published limits to carry into any claim: the
  launch-time payload guard holds only for providers honoring the before-send
  payload callback (not a universal transport boundary), and the unpinned
  legacy model path still expands aliases/prefixes — v2 runs never use it,
  since the binding must be pinned.
- A taskflow child (`child-ledger` mode) runs taskflow's project-notes scan
  denial too. The denial judges the `grep` tool only: a scan through
  `bash` or `find`/`read` is not judged, in the parent or the child, so it does
  not make a project-notes scan impossible in a child.
