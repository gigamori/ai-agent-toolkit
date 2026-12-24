# Harness reference — Pi

Read this when Start resolved the harness to Pi. It says where the helpers are, how to observe what `init` needs on this host, and how to make a call `next` returns and what to record about it. Pi's own tools are `read | bash | edit | write | grep | find | ls`; a host may publish a `subagent` tool and a `delegation_contract` tool on top of them, and a run delegates only through that `subagent` tool. A `pi -p` process started from `bash` is never a route.

## Paths

`<scripts>` is the `scripts` directory next to the `SKILL.md` Pi loaded: on `/skill:orchestrator`, use the `location` of the expanded skill block; if you read the skill yourself, use that file's absolute path. Use forward slashes and the Start file check in `SKILL.md`. If neither path is available, stop `blocked`; do not guess an installation path.

## What `init` needs from this host

**`route`.** Read from the `observe` answer Start's child check kept (`{"operation":"observe"}` of `delegation_contract`). A plan that continues a run, and a follow-up run, make one new `observe` call for themselves; within a run, do not call it again. The answer gives the native route's `available|unavailable` with a reason, the constraints the host enforces (`maxTimeoutSeconds` among them), and on current builds `requestFields`. `available`: `{"state": "available", "constraints": <the constraints, as text, or null>, "grounds": <quoting the answer>}`. `unavailable`: `init` refuses the plan; `blocked`, quoting the host's reason. No `delegation_contract` tool (an old build, or a child whose agent leaves it out): no model can be pinned and the child check could not run, so `blocked`, naming the missing tool. An answer in the earlier vocabulary (route states `permitted|unsupported|denied|unknown`) counts as available only for `permitted`. Whether a `tool_call` handler is registered, or an extension failed to load, decides nothing: a refusal is decided per call at the host's boundary and recorded afterwards. Never launch an agent to find any of this out.

**`host`.** `{"harness": "pi", "agent": "general-purpose", "environment": <settings>}`, with a default `deadline` in seconds if you want one. Every deadline is at most the route's `maxTimeoutSeconds`. `environment` is the `observe` answer's `settings`, as returned (`basic`, `pro` and `ultra`, each with its `state` and, when `configured`, its `candidates`). `init` refuses a plan without it.

**The environment source.** The `observe` answer gives each effort's child-agent model setting, `settings.<basic|pro|ultra>.state`, with its candidate: that is the environment source of `references/delegation-contract.md` §2, read there and nowhere else. `configured` makes it the source for a turn of that effort with no runtime request. `absent` and `unset` leave that effort to the skill's profile; any other state is `blocked`, and the profile never stands in for it. The code checks the selections against `host.environment`, so a turn's selection follows the order of the contract: a `configured` effort is bound as source `environment`, an `absent` or `unset` one as source `skill`.

**`selections`.** Each distinct model request of the plan is resolved with `delegation_contract` `{"operation": "resolve"}`, naming `agent: "general-purpose"` whatever agent the turn runs as (a resolution reference does not pin the agent), and `requiredEffort` when the turn's effort is classified. Build `request` from the source `references/delegation-contract.md` chose:

| Model source | Runtime thinking present | No runtime thinking |
|---|---|---|
| runtime | `{model, thinking}` | `{model}` |
| environment (`configured`) | `{effort, thinking}` | `{effort}` |
| skill | `{model, thinking}` | `{model, thinking}` from the profile row, or `{model}` when its `Pi thinking` cell is `-` |

- A request that holds `thinking` needs `thinking` in the `observe` answer's `requestFields`; otherwise `blocked`: `host build predates request.thinking; update it`.
- A runtime model request that ends in `:<level>`, the level a token of the thinking vocabulary, is split first: `{model: <text before the colon>, thinking: <level>}`. The selection's `request` keeps the whole text; any other `:` stays in the model name.
- On `resolved` with `thinking` requested, `binding.thinking.policy` must be `fixed` and `binding.thinking.level` the requested level; otherwise `blocked` before approval, even with a reference returned. A `blocked`, `invalid` or `unavailable` result is `blocked`, quoting the host's reason; never clamp the level or retry without thinking.
- **The explicit model channel.** The host takes a request that names a model, or that holds `thinking`, only while its `observe` answer carries `explicitModels` (setting `pi.subagent.explicitModels`, closed by default); `{effort}` alone needs no channel. When a turn's request needs it and the answer has none, stop `blocked` before approval and give the reason of the source that won, never a lower source's request, a dropped `thinking` or a call with no binding: for a runtime request, that the model or thinking you named needs `pi.subagent.explicitModels`; for the skill's profile, the two ways out in the order of the layers: set `pi.childSession.model.<effort>Provider` and `pi.childSession.model.<effort>Model` for that effort (it then becomes the environment source and outranks the profile, so make the plan again), or open `pi.subagent.explicitModels`.
- The selection: `source`; `effort` (for source `environment` or `skill`, the effort whose setting or profile row it is; every turn that names the selection has that effort, and a runtime selection needs none); `request` (a runtime request's wording, verbatim; for the other sources, `environment <effort>` or `profile <effort>`); `match` (how the request named the model, as the resolve result's `grounds` states it: `exact`, `alias`, `prefix`, `series` or `nl-interpret`; a profile or environment candidate is `exact`); `granularity` (`provider-model` for a provider and model id, `harness-ref` for a reference name); `model` (what the host resolved); `thinking` (`{"state": "fixed", "value": <level>}` for a fixed binding, else `{"state": "host-inherited"}` or `{"state": "undisclosed"}` as the binding says); `resolutionRef` (the opaque reference returned, unchanged); `grounds` (the result you read it from).

`selections` in `init-input.json` is an object: each key is a name you choose, the one a turn gives as its `selection`, and each value is one selection with the fields above. Several turns may name the same selection. For example:

```json
"selections": {"pro-skill": {"source": "skill", "effort": "pro", "request": "profile pro", "match": "exact", "granularity": "provider-model", "model": "<resolved model>", "thinking": {"state": "fixed", "value": "<level>"}, "resolutionRef": "<the reference returned>", "grounds": "<the result you read it from>"}},
"turns": [{"key": "t1", "mode": "execute", "inputs": [], "selection": "pro-skill", "effort": "pro"}]
```

When a resolve result holds an `agent` whose `source` is `user` or `project`, `general-purpose` is the user's or the project's own definition, not the built-in: write one record for it, `name` `general-purpose`, no `scope`, the other fields as below. A `built-in` source, or a result with no `agent`, needs no record.

**`agents`.** Each agent a turn names other than `general-purpose` gets its record from `delegation_contract` `resolve`, never from reading agent files or settings: once per distinct agent, call it with `agent: <NAME>`, `agentScope: "both"` and the `request` of one turn that uses the agent. `both` lets a project agent in only where the host judges the workspace trusted. Take nothing from that call's `state`, `binding` or `resolutionRef`: the model is bound by the selection. The turns that use the agent carry `"agentScope": "both"`.
- The call fails with `Unknown agent: <NAME>`: `{"name", "scope": "both", "state": "not-found", "grounds": <quoting the failure>}`. Any other failure: `blocked` before approval, quoting it.
- The result holds `agent`: `state` `found`; `scope`, `effective_scope` and `project_trusted` from `agent.scope.requested`, `.effective` and `.projectTrusted`; `source`, `tools`, `disallowedTools` and `model` as returned; `file` from `agent.filePath`; `grounds` naming the result. When `agent` carries no `tools` field at all, `state` is `tools-unknown`, with `tools` and `disallowedTools` null: the table warns that whether it can write its deliverable is unknown.
- The result holds no `agent` (a build that predates the field): `blocked` before approval, naming the host build; the record would have no source.

`init` refuses a plan whose agent is not found or, by its known tools, cannot write its deliverable. The table warns when the scope the host used differs from `both`, and when an agent declares a model other than its turn's: the call carries the approved binding either way, but such a plan never starts under `--auto`.

## Delegation

For each call of a `dispatch` action, one `subagent` call with `args` exactly as given: `agent`, `task`, `expectedResolution`, `nested: false`, `timeout`, and `agentScope`, `contextMode` and `handoff` where present. `timeout` is the turn's deadline, counted from the call; the host ends the child there.

Three slips of the parent have stopped or spoiled Pi runs, so keep to these:

- **Read every action whole, including one returned by `record`.** Its `args` and `token` are in it, and a token cannot be asked for again. Do not pipe the command into `head`, `cut`, `tail` or `grep`, and do not read part of a file the answer was written to. When the host spilled a long answer to a file, `read` that file in full. A reservation not followed by `sent` within 120 seconds expires and the run stops `needs-human`.
- **Add nothing to `args`, `operation` included.** The tool takes an absent `operation` as `start`; a field that is not in the answer makes the call differ from the plan, and `audit --calls` reports it.
- **Cancel only unsent calls.** After sending, even on a mismatch, record `sent` and continue; do not stop a child for a transcription error. After `cancel`, use the new `dispatch`. Its task names the new deliverable (`…-attempt2.md`), and a reply that wrote the old file is rejected by the code.

The call returns at once with a run id, before the child has finished: record `sent` with that run id as `call_id`, within 120 seconds of reservation. The tool's own description says how to wait for a child, poll it, steer it and stop it: follow it, and never take a status for the turn's result. A group's calls may go in one message; each child is waited for on its own.

**Its session file.** A child's `childSessionPath` appears only in the status header (the first JSON line) of a `wait` or `status` result. Take it from the first such result that carries it, and record the `child-session` observation with that path at once; before a `stop` of an attempt that has none recorded yet, call `status` once for it. A child whose results never carry the field ran in memory only: once it has ended, record `child-session` with `path` `none`. The code reads the child's record from that file to check its reply and to give you the commands it ran; take nothing else from those results.

**Its result.** Once the child has ended, the result the tool returns is the turn's. Past any status header (one JSON line and a blank line), its leading `[subagent]` lines are the tool's: an `evidence=…` line on a pinned call, then a control line `outcome=…`. Split them off together with the blank line after them; the child's reply starts at the next character. The child's own record takes precedence.
- `outcome=completed` without unconfirmed descendants: record `response` without `reply` for a reported turn; copy the exact child reply if requested. With no status line, pass the host's `[subagent]` lines as `reply`, including the completed outcome.
- Any other outcome (`stopped`, `stop_unconfirmed`, `error`), `completed` with `unconfirmed_descendants`, or no control line that parses: record `response` with the `[subagent]` lines alone, never an interim message. The code distinguishes a confirmed end from an unconfirmed stop or descendants.
- `outcome=not_started`, or a result whose evidence shows the child never started: record the `launch-refused` observation, `detail` quoting the host. `reason`: `permission` for a refusal at the host's call boundary (a guard, a handler); `stale` when the approved resolution no longer matches at the launch entry; `unavailable` when the route is gone; `rejected` for a transient launch failure with not-started confirmed, which the code gives one more attempt.

**Steering.** When `steer.due` is true for a running turn, steer once with the call's `steer_message` as `message`. On `ok: true` record `steer-accepted`. Keep waiting for the actual result.

A child that never ends leaves `next` waiting. When you cannot reach it any more (its run id unknown to the tool, the session lost), record `abandon` for the attempt; the run stops `needs-human`.

## Denial check

None. Core pi has no permission layer of its own. A host such as Pi Studio adds guards that a native child also carries, and an extension may refuse a call from a `tool_call` handler, but none of them publishes a transcript form this skill can scan. A refusal reaches the run only as a refused call (`launch-refused`) or in the child's own report.

## The reader on this host

Use `references/reader.md`. Check `orchestrator-reader` as below with the requested effort, not the step-design effort. Send its isolated call (`contextMode: "none"`) unchanged. Pass its `childSessionPath` to `reader.js reply`; an unavailable session record cannot confirm read-only tools.

## The step-design child on this host

- **Its check**, once per invocation before its first launch: `resolve` with `agent: "orchestrator-step-design"`, `agentScope: "user"` and the request of its own `ultra` model, writing no agent record. `Unknown agent: orchestrator-step-design` means the bundled definition is not linked: stop `blocked` and give the command below (with `PI_CODING_AGENT_DIR` set, both paths start there). A result whose `agent.tools` is anything but `Read`, `Grep` and `Glob` (any case; Pi reads `Glob` as `find`), or that carries no `agent`, is `blocked` too.

  ```
  ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"
  ```

- **Its call**: one `subagent` call with the object `step_design.js launch` printed, unchanged (`agentScope: "user"`, `contextMode: "inherit"` so it sees this conversation, `nested: false`, its own `expectedResolution`, a fixed `timeout`). There is no ledger record. Wait for it as for a turn and take its `childSessionPath` the same way.
- **Its end**: once it has ended, whatever its outcome, run `node <scripts>/step_design.js reply --run <run dir> --pi-session <that path>`. A child whose session was in memory only has no record to check: its reply is not taken, and the plan stops `blocked`.
