# Harness reference — Claude Code

Read this when Start resolved the harness to Claude Code. It says where the helpers are, how to observe what `init` needs on this host, how to make a call `next` returns and what to record about it, and what to do for the actions only this host has: the denial check, and stop and restart.

`<scripts>` is `<this skill's dir>/scripts`, `<this skill's dir>` being the directory this file was read from, one level up. Not at hand: `blocked`; never scan for a script. The watchdog and the denial check need bash, every other helper `node`.

## What `init` needs from this host

**`route`.** The native route is the `Agent` tool. Listed in this session: `{"state": "available", "constraints": null, "grounds": "the Agent tool is listed in this session"}`. Not listed: `{"state": "unavailable", …}` naming the absence, and `init` refuses the plan: `blocked`. That is also what stops this skill inside a Claude Code child, whose agent is withheld `Agent`: it delegates nothing. No permission state is read: Claude Code publishes none, and a refusal is decided per call at the tool boundary, after a call was attempted. Never launch a real agent, scan settings or read private configuration to find out earlier.

**`host`.** `{"harness": "cc", "agent": "orchestrator-turn"}`, with a default `deadline` in seconds if you want one. Claude Code publishes no limit; keep every deadline at or under 3300 seconds, the watchdog's own default. `orchestrator-turn` is the agent this skill bundles (`subagents/orchestrator-turn.md`): it inherits every tool except `Agent`, so a turn cannot delegate again. Every turn that names no agent runs as it, and so do the inserted `recovery-debug` and `decision-turn` turns and the restart judge.

**`selections`.** A Claude Code call carries a model reference name and nothing for thinking.
- `model`: `sonnet`, `opus`, `haiku` or `fable` — the profile's `CC` cell for the turn's effort, or what a runtime request resolves to among those names. A name only another host resolves is not translated; a request this host cannot resolve is `blocked` before approval.
- `granularity`: `harness-ref`; `thinking`: `{"state": "undisclosed"}`; no `resolutionRef`.
- `source`: `runtime` or `skill`. Claude Code publishes no environment child-agent model setting, so that source is `absent` and falls through: `host` carries no `environment`, and `init` refuses a selection bound to it. A `skill` selection names its `effort` (the profile row's), and the turns that use it carry the same effort.
- `request`: a runtime request's wording, verbatim, or `profile <effort>`; `match`: `exact` for a profile cell or a request that names the model exactly; `grounds`: the profile row, or where the request was made.
- A runtime thinking request, including a model request that ends in `:<level>`, is `blocked` before approval: Claude Code's `Agent` call publishes no per-call thinking. Do not drop the request. Ignore the `Pi thinking` cells.

`selections` in `init-input.json` is an object: each key is a name you choose, the one a turn gives as its `selection`, and each value is one selection with the fields above. Several turns may name the same selection. For example:

```json
"selections": {"pro-skill": {"source": "skill", "effort": "pro", "request": "profile pro", "match": "exact", "granularity": "harness-ref", "model": "sonnet", "thinking": {"state": "undisclosed"}, "grounds": "<the profile row>"}},
"turns": [{"key": "t1", "mode": "execute", "inputs": [], "selection": "pro-skill", "effort": "pro"}]
```

**`agents`.** One record for every agent the plan uses, the default `orchestrator-turn` always among them, taken from the agent listing in this session's system messages: the lines `- <type>: <description> (Tools: <tools>)`. You read it; never scan agent files, settings or plugins for it, and never answer from memory of agent names.
- A line for the name: `{"name": <the type as listed, plugin:name forms included>, "state": "found", "tools": …, "disallowedTools": …, "grounds": <the listing line>}`, every other field absent. From `(Tools: …)`: `*` or `All tools` → `tools: null`; `All tools except X, Y` → `tools: null` and `disallowedTools: ["X", "Y"]`; a list → `tools` that list as written.
- A listing with no line for the name: `{"name", "state": "not-found", "grounds": <saying the listing has no such type>}`.
- No such listing in your context: `blocked` before approval, naming the missing listing.

`init` refuses a plan whose agent is not found, cannot write its deliverable, or can start a subagent: its record must show `Agent` withheld, either `disallowedTools` holding `Agent` as a whole-tool entry or a `tools` list holding none of `Agent`, `Task` and `*`. The built-in `general-purpose` (`(Tools: *)`) can therefore never run a turn here; a step that needs another agent needs a definition that withholds `Agent`, which the user provides. Claude Code applies the call's `model` over an agent's own `model:`. Do not read agent files for what the listing does not show.

The bundled agents are listed only after the user links their files into the user agents directory and starts a new Claude Code process (agent definitions are not reloaded in a running one). Without a line for one, give its command and stop `blocked`; never fall back to `general-purpose`:

```
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-turn.md" "$HOME/.claude/agents/orchestrator-turn.md"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.claude/agents/orchestrator-step-design.md"
```

## Delegation

For each call of a `dispatch` action, in one message:

1. The `Agent` call with `args` exactly as given: `description`, `prompt`, `subagent_type`, `model`, `run_in_background: true`.
2. Its watchdog, as a background command:

```
exec bash <this skill's dir>/scripts/watchdog.sh --deliv <the call's deliverable> --desc "<args.description, verbatim>" --deadline <the call's deadline>
```

Then record `sent` for each call, `call_id` being `args.description` verbatim, within 120 seconds of reservation. A group's calls and their watchdogs go in one message; each call has its own description and watchdog, and each completion notification belongs to its own call.

- `exec` is load-bearing: without it, stopping the task kills only the wrapper shell, and the watchdog keeps polling and fires a stale verdict into a finished run.
- The description is the key the watchdog, the denial check, the stop observer and the code itself find the child's transcript by. Never change it.
- A child starts in the session's current working directory, which a `cd` in an earlier Bash call moves: never `cd`, and give every command absolute paths.
- **A watchdog that does not start leaves the turn unbounded.** If its command is refused (a permission rule, a prompt not approved, or a headless `claude -p` refusing `exec` even under an exact allow rule) or it exits at once, TaskStop the turn's Agent task right away, record `abandon` for the attempt, and say in the report which command was refused. Never start the watchdog without `exec` to get past a refusal.
- **A call refused before any subagent started.** The `Agent` call returns an error instead of a task: stop its watchdog and record the `launch-refused` observation, `detail` being the host's error text. `reason`: `permission` when a permission rule, a hook or an unapproved prompt refused it; `unavailable` when the `Agent` tool is gone; `rejected` for any other rejection (an argument the tool refused, for one), which the code gives one more attempt.

## Waiting and results

- **`wait` means end your turn.** Do not poll `next` or the transcripts: a completion notification or a watchdog verdict wakes you.
- **The completion notification** of a call's Agent task carries the child's final reply, or says the report was delivered to you as a message from the agent (its `SubagentHandback` call), and then that message is the reply and counts as the notification. Never wait for a second notification after it. Stop that call's watchdog task, then record `response`, omitting `reply` unless the code asks for the exact notification or handback text. A watchdog verdict landing after that is stale: record nothing for it. A notification that only reports the task stopped or killed after your own TaskStop carries no reply: record nothing for it.
- **A watchdog verdict** is the only asynchronous wake besides a notification, and it is a notice, not a stop: the turn may still run. `TIMEOUT` (exit 1): record the `time-bound` observation with `cause` `deadline`. `STALL` (exit 2, 600 seconds without transcript growth): `cause` `stall`. Use the returned action for the stop observation.
- Writing the deliverable is not a wake.
- **Write every input file for `init` and `record` with the file tool, never a shell heredoc.** Claude Code's shell takes one backslash out of each `\\` inside a heredoc, so a reply that holds `\n` as two characters reaches the ledger with a real newline, and no longer matches the child's record.
- For `deny-scan` and `stop-observe`, use the attempt's `session` from the action, not your own. Omit `--session` only when the id is unavailable.

## The denial check (`deny-scan`)

For each attempt the action lists, run, as the only tool call in its message:

```
bash <this skill's dir>/scripts/deny_scan.sh --desc "<the attempt's call_id, verbatim>" --session <session>
```

Record the `deny-scan` observation with the verdict word: `CLEAN` (exit 0), `DENIED` (exit 1; the count after it is not recorded), or `NO-TRANSCRIPT` (exit 2: no transcript resolved, or an empty one). A command that was itself refused, or that failed before printing a verdict, is `NO-TRANSCRIPT`; a check that could not run is never `CLEAN`. When the verdict is in neither the output nor the tool result, run the same command again: it only reads.

Every refusal counts, whatever issued it: a permission rule, a PreToolUse hook, the auto-mode classifier or its being unreachable, a prompt that was not approved, an interrupted call, in the turn's transcript and in those of every agent the turn started. A `DENIED` turn is `blocked`; on an attempt that was stopped, a `TaskStop` that cut a running call can look like a refusal, so the code reads it as `needs-human`.

## Stop and restart (`stop-observe`, `restart-judge`)

**`stop-observe`** lists attempts with `stem`, `cause`, `task_stop`, `desc` and `deadline`. For each:

1. `task_stop` is `call`: TaskStop the attempt's Agent task now, and keep what it reported: `stopped` (it reports the task stopped or killed), `completed` (nothing was running), or `failed` (TaskStop errored or could not be called). `task_stop` is `completed`: the reply had arrived; call nothing and use `completed`.
2. Observe the stop; it blocks for at most 60 seconds:

   ```
   node <scripts>/stop_observe.js cc --stem <stem> --desc "<desc>" --session <session> --task-stop <stopped|completed|failed> --cause <cause> --deadline <deadline>
   ```

   It writes `<stem>-stop.json` and prints `CONFIRMED` (exit 0) or `UNCONFIRMED` (exit 1). No verdict word, whatever the exit, is `UNCONFIRMED`. A verdict missing from the tool result: run the same command again; the first verdict stands.
3. Record the `stop-observed` observation with that verdict.

**`restart-judge`** lists attempts with `stem` and `deliverable`. The judge reads the stopped attempt's evidence and answers whether running the turn again from the start could repeat an effect the attempt already had. For each:

1. Issue it: `node <scripts>/judge_gate.js issue --stem <stem> --deliv <deliverable>`. It prints one line, `<prompt> (judge, model=ultra, tools=Read,Grep,Write, record=<record>, timeout=<seconds>, description=<d>)`. Anything else (exit 1, 64 or 70) is a refusal: record the `restart-judge` observation with `REFUSED`.
2. In the very next message, since the timeout counts from `issue`: one background `Agent` call with `subagent_type` `orchestrator-turn`, `model` the profile's `CC` cell for `ultra`, `description` `<d>` verbatim, and only this prompt: `Read <prompt> and execute its instructions. Use only these tools: Read, Grep, Write. Reply to me with the single line it asks for.` In the same message its watchdog, `exec bash <this skill's dir>/scripts/watchdog.sh --deliv <record> --desc "<d>" --deadline <seconds>`.
3. On its reply, stop that watchdog and run `node <scripts>/judge_gate.js check --stem <stem> --reply "<the judge's reply, verbatim>"`. `ALLOW <seconds> <record>`: record `restart-judge` with `ALLOW` and those `seconds`. `REFUSED`, no verdict word, or the judge's watchdog firing first (TaskStop the judge): record `REFUSED`.

The judge is not a turn: nothing else about it is recorded, and it is never issued twice for one attempt. On `ALLOW`, `next` returns the turn's next attempt as an ordinary `dispatch` (`restart_of` names the stopped one), with its own description, deliverable and deadline; launch it as above.

**A late reply.** A completion notification that arrives after you recorded the stop observation is still recorded as `response`; the code answers `late` and stops the run, since the stop was not real. TaskStop whatever of that turn still runs: its judge, its next attempt.

## The reader on this host

Use `references/reader.md`. Check the listing for `orchestrator-reader` with `Read, Grep, Glob`. Launch and wait as for step design using the reader's deadline and description, `--deliv -`, and `reader.js reply` instead of `step_design.js reply`.

## The step-design child on this host

- **Its check**, once per invocation before its first launch, from the same listing, writing no agent record: the `orchestrator-step-design` line must show `(Tools: Read, Grep, Glob)`. No line (give its link command above) or other tools: `blocked` before plan approval.
- **Its call**: the object `step_design.js launch` printed, unchanged, as one background `Agent` call, with no ledger record. In the same message its watchdog, with `--deliv -`, `--desc` the call's description and `--deadline` the `deadline` recorded in `step-design-<n>.json`.
- **Its end**: on its completion notification, or on a `TIMEOUT` or `STALL` verdict after you TaskStopped it (it only reads, so it needs no stop observation and no judge), stop the watchdog and run `node <scripts>/step_design.js reply --run <run dir>`. Its record lists the server-side `advisor` and the `SubagentHandback` this host adds besides `Read`, `Grep` and `Glob`; the helper accepts both.

Running this skill under `claude -p` needs permission settings the user guide gives: without them the probe or the watchdog's `exec` is refused, and the run stops.
