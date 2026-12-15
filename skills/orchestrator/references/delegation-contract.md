# Delegation contract

Read this when you make a plan (`SKILL.md`, Making the plan, 4). It says how a delegation keeps a child within the parent's authority, where a turn's model, thinking and agent requests come from and which wins, how a request is resolved and what its approval covers, and how to read a host's answer to a call. Concepts are named here, not a host's API: the harness reference says how its host shows each one. What these choices become in the plan — `selections`, `agents`, `route` — is checked by `init`, and every call `next` returns carries exactly what the plan fixed.

## 1. The route and the invariant

**A delegation never gives a child more authority than the parent session has.** That is not a state read before the call: a refusal is decided per call at the host's call boundary (permission rules and hooks on Claude Code, guards and `tool_call` handlers on Pi) and cannot be read ahead. It holds because of the route: the native subagent route carries the host's mandatory guards into the child, so a parent doing the same work itself is under the same guards. So no permission state is computed, and the presence of a handler, a load error or an extension never decides whether to delegate. The guarantee is the route's, for the agent this skill runs by default: a named agent's own definition can change its child's environment (§2.2).

The only route question asked before delegating is whether the native route is available, with its published constraints and reason. It is asked once per run, through the observation the harness reference names, and becomes `init`'s `route`. The skill never searches a private settings file for it, never launches a real agent to find out, and never starts a child through a CLI or a free shell, the restart judge included. A refused or disabled capability is not re-created by a CLI that could run it, and a refused operation is not retried in another shape.

A child never delegates again: every call carries the host's per-call recursion suppression where the host has one (Pi `nested: false`), and the agents a Claude Code run may use hold no `Agent` tool. A child may load skills; this skill stops itself in a child (`SKILL.md`, Start).

A parent step (`mode: null`) is not a delegation: it starts no child and carries no model, and nothing here applies to it.

## 2. Model request sources

Priority: **runtime → environment → skill**. The source that wins becomes the selection's `source`.

- `runtime`: a request made at execution time, whole-run, per-step or per-effort, in the launch prompt, or normalized from a `(model: VALUE)` in the input document the user designated for this run. Keep the original wording verbatim in the selection's `request`. Quotations inside the document, past-run records and artifact mentions are not requests. A direct launch-prompt request outranks a document one. Two requests from the same source that conflict with no readable target are confirmed with the user, never averaged.
  - `--model=<ultra>,<pro>,<basic>` is another way to write the launch prompt's request, not a source of its own: each slot is the same request as that text in free text. Three values are per-effort requests by position, one value a whole-run request; an empty slot is no request for that effort. The selection's `request` is the slot's text exactly as written. A step whose own `(model:)` loses to it still gets its effort in the usual order.
  - A `--model` flag together with a free-text model request in one launch prompt is `blocked` before plan approval, whether or not their targets overlap.
  - A follow-up run carries the first launch's request, flag and free text alike; one in the follow-up message replaces it for that run (`references/continuing.md`).
- `environment`: the setting by which the environment chooses models for child-agent calls, including any per-effort mapping. Its state is `configured`, `absent` (the host publishes no such setting), `unset` (it exists, nothing is selected), `invalid`, `unobservable`, `ambiguous` or `unresolved`. Only `absent` and `unset` fall through to the skill default; any other state is `blocked`, never silently replaced by a lower source. The state is read per effort: a `configured` setting for the turn's effort is that turn's model source, and the profile is not used for that effort. `init` checks the order against the settings the plan records: a selection bound to the profile where the setting is `configured`, or to the environment where it is not, is refused, and a selection of either source names its effort and is used only by turns of that effort.
- `skill`: `references/execution-profiles.md`, the mandatory default. Its rows are `basic`, `pro`, `ultra`, each with a model in `CC` and in `Pi` and a `Pi thinking` cell (a level, or `-` for no request). A malformed profile is `blocked`: a higher source never hides a broken profile. There is no cross-effort fallback. The profile is used for an effort only while the environment's state for it is `absent` or `unset`.

A source that wins and that the host cannot realize stops the plan `blocked` before approval, with the reason the harness reference gives. It never gives way to a lower source, and it is never dropped or replaced by the parent's own model or by a call with no binding: the user's request is not the profile's to override, and a setting the user made on the machine is not the skill's to override.

An explicit model that makes effort unnecessary leaves the turn's `effort` absent. "Everything with X" in a runtime request is not overridden by a mode name or an inferred effort. Mode, role and effort classify work; a model name, a thinking setting and a source are not identified with them.

### 2.1 Thinking requests

Choose a runtime thinking request apart from the model's source, by the same rules: whole-run, per-effort and per-step scope, direct launch wording over designated document metadata, confirming a conflict, and no request read from quotations, earlier runs or artifacts. Never infer one from the work's mode, effort or difficulty.

The level vocabulary is `off|minimal|low|medium|high|xhigh|max`. Step metadata requires one exact token. A request in natural language can be resolved to the vocabulary, as `nl-interpret`, never `exact`, and needs approval (§4). A model request of the launch prompt whose text after its last `:` is exactly one token of the vocabulary is two requests: the model before that `:`, and an `exact` thinking request with the model request's scope (`gpt-6.2-sol:xhigh` is `gpt-6.2-sol` at `xhigh`). Any other `:` belongs to the model name.

Without a runtime thinking request, thinking comes only from the model's source: an environment candidate carries its own, the skill's Pi model pairs with its row's `Pi thinking` cell, and a runtime model takes thinking from neither. Where a host cannot realize a runtime thinking request, the request stops the plan, as its harness reference says.

### 2.2 Agent requests

The agent a turn's child runs as is chosen apart from its model and thinking, by the same priority.

- `runtime`: an agent named at execution time, in the launch prompt (for the whole run or for a step), or normalized from an `(agent: NAME)` in the input document the user designated. A direct launch-prompt naming outranks a document one; two conflicting namings with no readable target are confirmed with the user; quotations, past-run records and artifact mentions are not requests. There is no `--agent` option.
- `environment`: no host publishes a setting that selects a child's agent, so it is not looked for.
- `skill`: the run's default agent, `init`'s `host.agent` (the harness reference names it).

A turn whose agent is the default names none. The plan carries a record of every agent it uses, from what the host publishes (the harness reference says what and how); a read of agent files or settings is not evidence. `init` refuses an agent that was not found, that by its known tools cannot write its deliverable, or, on Claude Code, that can start a subagent. An agent whose tools are unknown is a warning only. A declared `model:` never changes how the model is chosen: the call carries the approved binding, and a declaration that differs from the turn's model is a warning that keeps the plan from starting under `--auto`. What the host's evidence does not show of a definition (a permission mode, hooks, added servers or extensions) the table cannot show and the approval does not cover; a definition that changes after planning is not detected.

Inserted turns: `recovery-debug` and `decision-turn` run as the default agent; `recovery-reexecute` and `decision-rerun` as the agent of the turn they re-run. The code derives both. A document an earlier run produced requests no agent, and neither does a `steps.md` mark the document does not carry.

## 3. Resolution

Resolution starts once the source is chosen. Existence grounds are the host's published candidates, public aliases or resolver results, never a model recalled from memory. Matching follows the harness reference's published rules; no cross-host fuzzy matching, and no always-newest or never-newest rule.

- `match` records how the request named what it resolved to: `exact`, `alias`, `prefix`, `series` or `nl-interpret`. A profile cell is `exact`. A combined model and thinking resolution is `exact` only when both are.
- `granularity` is `provider-model` (a provider and an existing model id) or `harness-ref` (a reference name the environment publishes). A `harness-ref` is never recorded as physically resolved.
- `thinking` is `fixed` (with its level), `host-inherited` or `undisclosed`. No value is invented for an undisclosed state, and a request whose realization cannot be confirmed is not recorded as satisfied: it is `blocked` before approval.
- A model id resolved from natural language is not streamed into a tool that passes the user's words verbatim.
- Turns that ride the same request and resolution share one selection.

## 4. Approval

An approval ties a plan to a user event, and `approve` records it once, for the plan's exact hash.

- `user-plan`: the user approved a presented plan; the evidence is their message. A message that asks for a change to a presented plan and approves in the same breath approves the new plan only as `SKILL.md` (Presenting and approval) says. A launch with `--auto` for an input whose plan waits presented is a `user-plan` approval of that plan, with the launch as its evidence.
- `auto-invocation`: the user's `--auto[=N]` invocation, its evidence that text. It starts the invocation's first plan, and a plan made again when the run it continues was granted an automatic start (`references/continuing.md`). The code counts the plans made again unapproved, up to `N`; one made again because a resolution changed is never one of them. It is refused unless every selection's `match` is `exact`, no agent declares a model other than its turn's, and the code could match a continuing plan to the run it continues. A mechanical or unique resolution is not a user approval, and neither is a model writing that something was approved.

A plan's approval covers its parent steps and every turn the recovery and decision loops insert into it. When the scope's reading or the match kind cannot be confirmed, approval is not skipped.

## 5. Reading a host's answer to a call

The call carries the approved binding: the resolution reference, or the model name, the plan fixed. Record what the host shows, and let the code decide what follows:

| The host shows | Record |
|---|---|
| The route is unavailable, or the observation route is gone, before any call | nothing: `init` refuses the plan, or, during a run, the next call's refusal below |
| A call refused at the host's call boundary, never started (a permission rule, a hook, a guard) | `launch-refused`, `permission`: the run stops `blocked` |
| The approved resolution no longer matches at the launch entry, never started | `launch-refused`, `stale`: the run re-plans, and the new plan waits for approval whatever `--auto` says |
| A transient launch failure, or an argument the tool rejected, with not-started confirmed | `launch-refused`, `rejected`: one more attempt, then `needs-human` |
| The route vanished at the call | `launch-refused`, `unavailable`: `blocked` |
| A started child's result | `response`, as the harness reference says |
| A steer the host accepted for the attempt | `steer-accepted`: its `ok`, `failed` or `needs-decision` counts as `needs-human` |

A refusal is never routed around: no other shape, no CLI, no other agent. When the host cannot show that a call never started, it started: record what came back as its `response`. The code records no report of the model a child ran. When the host's evidence of a call shows a model or thinking other than the approved binding, that is a contract violation: say so in your report, naming the attempt and the evidence.

**The step-design child** is planning, not a turn: nothing of it is in the ledger and no approval stands in front of it. Its model is effort `ultra`, resolved as a turn's; a resolution that is not `exact` needs the user's approval first, `--auto` included. Its agent is the bundled read-only `orchestrator-step-design`, never `general-purpose`. `references/step-design.md` says the rest.
