# orchestrator — User Guide

This guide is for people who use the `orchestrator` skill on Claude Code or Pi. It covers what you type, what you see, what you decide and what happens next. You do not need to read the skill's execution spec (`skills/orchestrator/SKILL.md`) or its code.

## What it does

You give the skill a document holding a **todolist** (the instructions to carry out) and the context they need. The session you invoked it in, called **the session** below, turns the todolist into a **plan of turns** and runs each turn in a fresh child session.

- A **turn** is the work of one autonomous mode (`survey`, `plan`, `execute`, …) with at most one role. Its prompt starts with a `mode:` header (and `role:`) and carries that mode's rules. Modes and roles are never mixed within a turn.
- Only autonomous modes run. An interactive step stays in the plan as `not run`, and you take it up yourself.
- A child gets its step, the deliverables of earlier turns it reads and the input document, all as absolute paths. It writes one **deliverable** into the run directory and ends its reply with `status: <status>; file: <path>`.

**The session and the code split the work.**

- **The session** judges. It picks each step's mode and role, which turns run together, which step waits for a person, and each turn's model and agent. It decides whether your message approves or answers, and whether a turn's work does what its step asks.
- **The code**, `scripts/delegation_plan.js`, decides everything that follows from the approved plan. It fixes the plan in a ledger (`ledger.jsonl`), derives every call's arguments, picks the next turn, inserts recovery and decision turns, applies every cap, and decides when a step is done and when the run stops. The session never writes the ledger and never sends a call the code did not return.

**A run** is: the session checks the input, presents the plan as a **plan table**, waits for your approval and runs it. After each turn the code gathers evidence (the reply, facts about the deliverable, the commands run, the files changed) and the session judges the turn from it. A **report** closes the run.

## When to use it

Use it for a design doc, plan, handoff or task file whose steps do different jobs (survey, design, implement, review). It fits when you want:

- each step done by a fresh child, under a plan you approved;
- approval gates between steps;
- recovery of failed implementation steps;
- a record you can inspect afterwards.

Do not use it:

- for one quick edit or a question: every turn costs a child session's fixed time and context;
- for interactive work: interactive modes are never run;
- when the session should do the work itself: say so instead (see "How the session reads your messages");
- inside a child session: the skill stops itself there.

Without `--plan` your numbered list is used as written, except in the cases under "How the steps are decided".

## Setup

### What it needs

- **`node`** on both hosts. On Claude Code, also `bash` (the watchdog and the denial check).
- **`git`** where the turns work. Without it, no snapshot can show the files a turn changed (only the files its file tools wrote are listed), and the plan table warns.
- **On Pi**, the skill under the agent directory: `~/.pi/agent/skills/orchestrator/`, or under `$PI_CODING_AGENT_DIR` when that variable is set. The session looks for its scripts there.
- **On Pi**, model settings for the three efforts are recommended: `pi.childSession.model.<basic|pro|ultra>Provider`, `…Model` and `…Thinking`, nine settings in all. A turn of an effort whose setting is complete runs on it and ignores the skill's profile for that effort. Without them, a turn runs on the profile's model, which Pi takes only while `pi.subagent.explicitModels` is open (closed by default); otherwise the run stops `blocked` before approval and says what to set. The same channel is needed whenever you name a model or a thinking level yourself.
- **On Claude Code**, the commands below assume `~/.claude/skills/orchestrator/`.

### Linking the bundled agents

`skills/orchestrator/subagents/` holds three agents:

- **`orchestrator-turn`**: Claude Code's default agent for turns. It has every tool a subagent gets except `Agent`, so a turn cannot delegate again.
- **`orchestrator-step-design`**: the read-only step-design child on both hosts. Its tools are `Read`, `Grep` and `Glob`.
- **`orchestrator-reader`**: the read-only reader on both hosts ("Reading a deliverable"). Its tools are `Read`, `Grep` and `Glob`.

**Claude Code.** Link all three into the user agents directory, then start a new Claude Code process: a running one does not reload agent definitions.

```bash
mkdir -p "$HOME/.claude/agents"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-turn.md" "$HOME/.claude/agents/orchestrator-turn.md"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.claude/agents/orchestrator-step-design.md"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-reader.md" "$HOME/.claude/agents/orchestrator-reader.md"
```

**Pi.** Turns run as the host's `general-purpose`, so link the step-design child and the reader. With `PI_CODING_AGENT_DIR` set, both paths start there instead of at `$HOME/.pi/agent`.

```bash
mkdir -p "$HOME/.pi/agent/agents"
ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"
ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-reader.md" "$HOME/.pi/agent/agents/orchestrator-reader.md"
```

**If the turn or step-design definition is missing**, the skill stops `blocked` before any plan and prints the link command. It never substitutes `general-purpose`. On Claude Code, `orchestrator-step-design` must be listed with exactly `(Tools: Read, Grep, Glob)`.

### Start checks and headless runs

Every invocation starts with two checks.

**The probe.** The session runs exactly one shell command:

```
echo "harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]"
```

A value in the brackets means Claude Code, and empty brackets mean Pi. If the command does not run, the run stops: the host is never guessed.

**The child check.** On Pi, the session asks the host whether it is itself a delegated child; if so, the skill says it cannot run there and stops, whatever its task says. A Pi session without a `delegation_contract` tool stops `blocked`. On Claude Code, a child has no `Agent` tool, so its plan is refused before anything is delegated.

**Interactive Claude Code** may ask you to allow the probe, and may ask again for each turn's watchdog (item 3 below): approve a watchdog prompt at once, since a call not confirmed within 120 seconds stops the run. Whether an interactive session in the `default` or `acceptEdits` mode refuses the watchdog outright, as a headless one does, has not been tried.

**Headless Claude Code.** A headless run (`claude -p`, a wrapper, a nested run) cannot ask, so it needs three things:

1. **A literal allow rule for exactly the probe.** In a settings file the run reads:

   ```json
   { "permissions": { "allow": [ "Bash(echo \"harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]\")" ] } }
   ```

   Or `--allowedTools 'Bash(echo "harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]")'`, single-quoted so the shell leaves `$` alone. A rule for a variant (`printf`, other quoting, `$VAR`) does not match.
2. **The skill directory, added with `--add-dir`.**
3. **`--permission-mode auto`.** Every turn starts a watchdog with `exec bash <skill dir>/scripts/watchdog.sh --deliv … --desc "…" --deadline …`. Claude Code refuses that line under the `default` and `acceptEdits` modes and under `--permission-prompts none`, even with an exact allow rule; it allows it under `auto`. The session must actually run in `auto`: a parent model that does not support it falls back to `default`, and the watchdog is refused again. Where it is refused, the run stops at its first turn.

```bash
claude -p "Use the orchestrator skill on /abs/path/plan.md --auto" \
  --permission-mode auto \
  --add-dir "$HOME/.claude/skills/orchestrator" \
  --allowedTools 'Bash(echo "harness-probe:[${CLAUDE_CODE_SESSION_ID:-}]")'
```

Keep the prompt right after `-p`: `--add-dir` and `--allowedTools` take several values and would swallow a prompt after them. In Git Bash on Windows, a prompt starting with `/` can be rewritten as a path, so start it with words.

**Allow rules for the denial check and the stop observation.** On Claude Code the session runs these two commands for an attempt, and both now carry `--session <id>`: the id of the session that sent the attempt, which after a hand-over is not the current one.

```
bash <skill dir>/scripts/deny_scan.sh --desc "<call id>" --session <id>
node <skill dir>/scripts/stop_observe.js cc --stem <stem> --desc "<desc>" --session <id> --task-stop <…> --cause <…> --deadline <…>
```

A rule that pins these commands without `--session` no longer matches. Where a headless run needs allow rules for them, end each pattern with a wildcard that covers the arguments, for example `Bash(bash */orchestrator/scripts/deny_scan.sh *)` and `Bash(node */orchestrator/scripts/stop_observe.js *)`. These two patterns are untried on a real host (`LIMITS.md`).

Nobody answers a headless run: without `--auto` it ends at the presented plan, a gate or decision question ends the session with the run waiting, and an approval it cannot get stops it `needs-human`. **Prefer a fresh session**: from the invocation until the session ends, the skill's rules about the target hold.

## Invoking it

Claude Code: `/orchestrator path/to/plan.md`, or "Use the orchestrator skill on path/to/plan.md". Pi: `/skill:orchestrator path/to/plan.md`. Flags go in the same message.

### The input document

- **Any format**, passed by path. The session reads all of it; a child gets its path, never its text pasted in.
- **The steps are the numbered list, as written.** A step starts at the beginning of a line with `1.` or `1)` and a space, and runs to the next numbered line, nested lists included; the last step runs to the end of its section (or file), so put nothing after the list there. Only numbered lines at the start of a line and outside code fences start a step. The session names the section holding the list (by its heading), or the whole file.
- **No list line at all**: the document is one step, its whole text.
- **Bullets only** (`-`, `*`, `+`, no numbered line): refused. Number the steps or launch with `--plan`; the session never numbers them.
- **A todolist in your launch message** is your message without its leading tokens (the skill's call, `pj:<name>` and the flags), saved as written as `<run dir>/input-todolist.md` and used as the document. `init` checks that the saved text is a contiguous part of `request.md` and refuses it otherwise (exit 64), so the session cannot write a todolist of its own.
- **`Common to every step:`.** Text before the first numbered line is ordinary context, which turns read through the document. When the first such line that is neither blank nor a heading reads exactly `Common to every step:`, the lines after it, up to the first numbered line, go into every turn's prompt. The mark stands alone on its line: `Common to every step: run the tests` is ordinary context. A mark with nothing after it is refused as a fault in your document.

```markdown
Common to every step:
Work in C:/work/importer. Never push.

1. Survey how the importer handles empty rows. (effort: basic)
2. Design the fix and its tests. A person approves the design before it is built.
3. Implement the design. (model: opus)
```

### The Step 0 gate

Before any plan, the session rejects the input, writing nothing, when:

- no instruction, step or todo is present;
- the steps are too vague to act on or map to a mode;
- the context needed to carry them out is missing.

**How the gate judges.** The last two points are the session's judgement. A result another step or a later run will produce is a prerequisite, not missing context. A step whose wording conflicts with the turn contract (where the status line goes, say) is not rejected: the contract wins at run time.

**On a rejection**, the session names the steps and the missing context; it does not fill gaps. When the second or third point rejected, it adds that `--plan` starts from a question instead.

**With `--plan`**, only the first point rejects. When the session cannot tell what work you want, it asks, naming what is missing. Your next message continues the same launch with the same flags. It never asks how to divide the work.

### Flags

| Flag | What it does |
|---|---|
| _(none)_ | The plan is presented and waits for your execution command. |
| `--auto[=N]` | The first plan starts unpresented, the steps the step-design child wrote included (`Start: automatic`), and so do up to `N` plans made again for any cause but a changed model resolution. `--auto` = 2; `--auto=0` lets only the first go. Only exactly pinned plans qualify (see "Approving and running"). |
| `--replans=N` | The first plan is presented. After you approve it, up to `N` plans made again start unpresented. Not together with `--auto`. With neither flag the limit is 0, or 2 when the plan's source is a taskflow task's Next Steps. |
| `--until=<step>` | Only when starting a presented plan: run the steps through that number, then wait and ask (see "Execution commands"). |
| `--release-gates[=<turn key>,…]` | Only when starting a plan: answer human gates in advance, all of them or those whose target is a listed turn (see "Human gates"). |
| `--plan` | The step-design child decides the steps from whatever you gave. The plan is presented; a later execution command runs it. |
| `--roles`, `--roles=always` | A role is inferred for every turn. By default none is, and a role your todolist states is kept. |
| `--workflow=<name>` | Loads `workflows/<name>.md` as guidance. A spec named in your document counts the same. |
| `--decider=human\|llm` | Who answers `needs-decision` and a child's other reports you can answer: you (default), or an inserted `review-dev` decision turn, which passes on to you what needs a person. |
| `--model=<ultra>,<pro>,<basic>` | A model request: three values per effort (an empty slot is no request), or one value for the whole run. |

**How the code reads flags.** The session hands `init` the tokens of your launch message (`--auto`, `--replans`, `--decider`, `--until`, `--release-gates`) as written. `init` checks that each appears word for word in `request.md` (exit 64 otherwise) and reads them itself; the session no longer states what they mean. A token the session leaves out cannot be detected. `--plan --auto` is allowed and runs without a presentation.

**Settings given when a run starts.** `--auto`, `--replans` and `--decider` can also be written in an execution command, or in your request to continue a stopped run, among its leading tokens: before its path and its text (`--decider=llm <run dir>`, `--decider=llm go on`). They then set that run's settings over the plan's, and plans that continue the run, and follow-ups, carry them. A start that changed them prints a `Settings:` line from `approve` and in `report`; the session is not asked to pass the first one on, so `report` is where you can always read them. The code reads them from your words, not from the session:

- a plan token after the path or inside the text is not applied. In an execution command it stops the start (`needs-human`): put it first, or write it in backticks if you only mean to mention it. In a continuation request the plan waits for your approval with a warning;
- a token in backticks or in a code block is a mention and is not read;
- a re-plan limit counts the re-plans the chain of runs has already used, so a limit given to a continuing plan may leave none.

A token among the leading ones is applied even if you did not mean it as a setting.

There is no `--agent`: use `(agent: NAME)` on a step, or your launch message's words. Flags use `--` because a `mode:` or `role:` token would be taken by the role-mode hook.

**These stop before any plan:**

- `--auto` together with `--replans` (refused with exit 1);
- a flag token that is not in your launch message word for word (exit 64);
- `--model=` together with a free-text model request;
- `--model=` with two values, or four or more;
- a `mode:` token in your launch message that names an autonomous mode. That token means "do it yourself", and a launch asking for delegated turns cannot carry it.

## Modes and step metadata

### Modes

| Kind | Modes | Handling |
|---|---|---|
| Autonomous | `survey`, `plan`, `execute`, `debug`, `review-process`, `review-dev`, `review-doc` | Run as turns. "Implement" is `execute`. |
| Explicit only | `auto-survey`, `auto-plan`, `auto-execute` | Only when the step's first line in your document carries the word; never inferred. Runs its own mode body, otherwise follows its base mode. |
| Interactive | `ask`, `discuss`, `brainstorm`, `organize`, `explain` | Never run: shown `<mode> / not run`, for you to start. |

**Parent steps.** A step no autonomous mode does may be done by the session itself. Its mode shows `—` in the table and `parent` in the report. It runs alone in its group, and no turn reads it as an input.

**Splitting.** A step is split into several turns only where a mode, role or authority, or an explicit model, thinking or agent, cannot hold in one session, or you asked for the split, never on files, tool calls or the name of a deliverable. Each turn of a split gets its own `Part`. For different explicit values, write separate numbered steps.

**What a turn receives:** the call's own text is short: the `mode:` (and `role:`) header and the mode's rules, one sentence telling the child to read its task file first, and the form of its last line. The rest is in the turn's task file in the run directory, `<key>-task.md` (a second attempt of a turn adds an `-attempt<n>` suffix), whose sha256 the attempt's record keeps: `Task:`, the step's text without metadata (and `Part:` for a split); your `Common to every step:` block; for `plan`, `survey` and `execute` turns, a sentence on what you approved; `Context to read:` with its inputs and the document; a project block where it has one; its deliverable path; and its reply contract.

**The reply contract:**

- The reply's last line is the status line; `failed` is for `execute` only.
- An `execute` turn records its checks under `## Verification`.
- An `execute` turn runs the checks its step names, where the step names them, and adds only a check whose result changes what it does next. It records each check and its result (or why there is none) under `## Verification`, and names any other check it thinks worth running, with the reason, instead of running it.
- A small change is made with the file-edit tool; a script is written only to rewrite many files by one rule.
- The turn is told its deadline in seconds from launch: the host ends it there and no reply remains, so a command that may run long goes to the background and the turn reports before the deadline.
- A permission denial means `blocked`.
- An unpermitted irreversible or outward effect (push, publish, delete, send) is not performed: the turn returns `blocked`.

### Step metadata

Metadata goes on a step's **first line**, after the number, each key at most once. On later lines it is ordinary text. The marks are stripped from the `Task:` line.

| Mark | Meaning |
|---|---|
| `(model: VALUE)` | A model request; `basic`, `pro` or `ultra` here is refused, so use `(effort:)`. |
| `(effort: basic\|pro\|ultra)` | The step's effort. |
| `(thinking: LEVEL)` | `off`, `minimal`, `low`, `medium`, `high`, `xhigh` or `max`. |
| `(workflow-step: ID)` | Binds the step to a row of the active workflow spec; a step that does the work of several rows lists them (`(workflow-step: implement, integration-test)`), main row first. |
| `(pj: NAME\|none)` | The step's taskflow project, or none. |
| `(agent: NAME)` | The agent its turns run as. |

These stop the run `blocked` before approval: an empty value, a duplicate key, an effort or level outside its list, an unknown or duplicate workflow ID, or an unresolvable project.

### Effort and model

**Effort** comes from, in order:

1. the step's `(effort:)`;
2. the first workflow row named in `(workflow-step: …)`, when that row pins one;
3. the session's classification, `pro` when unsure.

File count, tool-call count, mode name and deliverable length do not raise effort by themselves.

**The model** comes from the first source that decides it (`references/delegation-contract.md`):

1. **Runtime**: your request in the launch message (whole run, per step, per effort), `--model=`, or a step's `(model:)`. The launch message outranks the document. Two conflicting requests from one source are put to you. A request that settles the model leaves the effort empty.
2. **Environment**: the host's child-model setting (`pi.childSession.model.*`), which Pi publishes per effort and Claude Code does not have. A configured setting for the turn's effort is used, and the profile is not. A setting that exists but is unusable (invalid, ambiguous, unobservable) stops the run `blocked`; only an absent or unset one falls through. A plan whose selection breaks this order (the profile where the setting is configured, the setting where it is not) is refused.
3. **Skill**: the effort's cell in `references/execution-profiles.md`, with no fallback to another effort:

   | Effort | Claude Code | Pi | Pi thinking |
   |---|---|---|---|
   | `basic` | `haiku` | `pi-claude-agent-sdk/haiku` | `medium` |
   | `pro` | `sonnet` | `pi-claude-agent-sdk/sonnet` | `high` |
   | `ultra` | `opus` | `pi-claude-agent-sdk/opus` | `xhigh` |

**Resolution and selections.** A request is resolved against what the host publishes. Its match is one of:

- `exact`: a profile cell, or a request that names the model exactly;
- `alias`, `prefix`, `series` or `nl-interpret` (plain words): these get a `Warning:` and need your approval.

On Claude Code a call carries `sonnet`, `opus`, `haiku` or `fable`. A name only another host knows is not translated: it stops the run `blocked`. Turns riding the same request share one named **selection**.

**When the winning source cannot run.** Pi takes a model name, or a thinking request, only through the explicit model channel (`pi.subagent.explicitModels`, closed by default); a request by effort alone needs no channel. If the source that won needs the channel and it is closed, the run stops `blocked` before approval and says so. It never moves to another source: your request is not dropped, and the parent's own model is not used instead. For the profile, the message names two ways out in order of precedence: set the effort's `pi.childSession.model.<effort>Provider` and `…Model` (the environment then wins, and the plan is made again), or open the channel.

### Thinking

**On Pi**, thinking is pinned per call.

- **Where a request comes from:** your launch message, a step's `(thinking:)`, or a model request ending in `:<level>`, which counts as two requests (`gpt-6.2-sol:xhigh`). Plain words resolve as `nl-interpret` and need approval.
- **Without a request:** the profile model takes its `Pi thinking` cell, an environment model its own setting, and a runtime model none.
- **When the host cannot bind exactly the requested level** (or its build cannot pin thinking at all), the run stops `blocked`. The level is never lowered or dropped.

**On Claude Code** there is no per-call thinking. Any thinking request, a `:<level>` suffix included, stops the run `blocked` before approval, and selections show `thinking undisclosed`.

### Choosing an agent

**Default and named agents.** The default agent is `orchestrator-turn` on Claude Code and `general-purpose` on Pi. Name another with `(agent: NAME)` on a step, or in your launch message; the launch message outranks the document. The session reads each agent from what the host publishes: the agent listing on Claude Code, or the resolver on Pi, which admits project agents only in a trusted workspace. It never reads agent files or settings.

**An agent is unusable**, and the plan is refused, when:

- it is not found;
- its known tools hold no write tool and no shell;
- on Claude Code, it can start a subagent. It must withhold `Agent`: `disallowedTools: Agent`, or a `tools` list without `Agent`, `Task` and `*`.

So the built-in `general-purpose` never runs a turn on Claude Code; any other agent you need there must withhold `Agent`. When an agent is refused, the session asks whether to use another or the default.

**Warnings only:** unknown tools (Pi), another scope than asked (Pi), or a declared `model:` that differs from the turn's. The call carries the approved model anyway, but that last warning keeps `--auto` from starting the plan.

**Not covered by your approval:** a definition changed after planning, and keys the Claude Code listing does not show (`permissionMode`, `hooks`, `mcpServers`).

**Inserted turns.** Diagnosis and decision turns run as the default agent. Re-executions and re-runs run as the agent of the turn they repeat.

## The plan table

`init` prints `OK init plan=r0 hash=<hash> items=<n> turns=<n> gates=<n>` and the table, also saved as `<run dir>/r0-table.md`. The session pastes it unchanged from the `Plan` line on. Each plan has its own run directory and is named `r0`. An excerpt for the example document above (the rows and selections of steps 2 and 3; hash and step text shortened):

```
Plan r0 (hash 7c3a…)

| Step | Turn | Mode / Role | Part | Inputs | Deliverable | Gate | Agent | Model | Deadline | Project | Split | Group | Runs |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 2: Design the fix and its tests. … | 02 | plan | — | 01 | 02-plan.md | gate: holds 03 | default | s-pro: sonnet (exact; thinking undisclosed) | 1200s | none | — | 2 | always |
| 3: Implement the design. (model: opus) | 03 | execute | — | 02 | 03-execute.md | held by the gate on 02 | default | s-opus: opus (exact; thinking undisclosed) | 1800s | none | — | 3 | always |

Route: native subagent on Claude Code (available); default agent orchestrator-turn
Agent orchestrator-turn: found, listed, all tools, without Agent
Selection s-opus: opus (exact; thinking undisclosed); runtime request "(model: opus)"; harness-ref
Selection s-pro: sonnet (exact; thinking undisclosed); skill request "profile pro"; harness-ref
Start: presented (default)
Re-plans: 0 (default)
Decider: human (default)
Cost forecast: source items 3, plan steps 3, delegations 3, parent steps 0, conditional 0, groups 3, step-design launches used 0
Work place: C:/work/importer
Changed files: observed in C:/work/importer
Same todolist: none
Human gate: turn 02 must be approved by a person before turn 03; basis: "A person approves the design before it is built."
```

### Columns

**Turn** is the key (`01`, `02`, …), **Inputs** the keys whose deliverables it reads, **Deliverable** its file in the run directory, **Deadline** seconds, and **Group** its group (turns of one group may run side by side; groups run in order). The others:

| Column | Shows |
|---|---|
| Step | Number and first line; read `steps.md`, if any, for the full steps. |
| Mode / Role | The mode, ` / <role>`, `<mode> / not run` for an interactive step, `—` for a parent step. |
| Part | The share of a split step. |
| Gate | `gate: holds <keys>` on work a person must approve; `held by the gate on <key>` on a turn waiting for it. |
| Agent | `default`, or a name (with `[scope]` on Pi). |
| Model | `<selection>: <model> (<match>; thinking <level or state>)`. |
| Project | The taskflow project, or `none`. |
| Runs | `always`, or `only when step <n> leaves work` for a step that waits on an earlier step (`(when: N)`, only in `steps.md`): the step is skipped when step N reports `followup <step>: none` and the parent accepted that. |
| Split | The step-design child's reason for the boundary before the step (`boundary`, `review`, `parallel`, `capacity`, `deliverable`, `user`, `approval`, with text; `user` and `approval` quote your words; a name outside this list makes `init` refuse and the step-design child redoes the steps); `none needed (marks)` or `(run condition)`; `edited by the user`; else `—`. |

### Lines below the table

| Line | What to check |
|---|---|
| `Route: native subagent on <host> (available); default agent <name>` | Turns use the host's own subagent tool; an unavailable route refuses the plan. |
| `Agent <name>: <state>, <source>, <tools>[, without …]` | One per agent used: do its tools fit the work? |
| `Warning: …` on an agent | Unknown tools, another scope, or a differing declared model; only the last ends `--auto cannot start this plan`. |
| `Environment: basic <state>; pro <state>; ultra <state>` | Pi only: each effort's child-model setting as observed when the plan was made (`configured` with its model and thinking, `absent`, `unset`, …). A configured effort's turns should show an `environment` selection, not `skill`. |
| `Selection <name>: …; <source> request "<words>"; …` | Where each model came from (`runtime`, `environment`, `skill`), in your words. |
| `Warning: selection <name> matched its request as <match>, not exact: --auto cannot start this plan` | Is that the model you meant? |
| `Warning: marks the document gives and no step carries (document item <n>: <marks>): --auto cannot start this plan` | Steps written from your document lost a `(model:)`, `(thinking:)`, `(agent:)`, `(pj:)`, `(workflow-step:)` or auto-* mark you wrote (in a continuing plan, on the items its steps come from, and as `step <m> of <run>: <marks>` on the earlier steps it carries). Approve only if the steps should run without it. |
| `Start:`, `Re-plans:`, `Decider:` | `presented` or `automatic`; the limit of automatic re-plans (0 = none); `human` or `llm`. Each is followed by its source: `<token> from request.md`, `<token> carried from <run>`, `taskflow task default` (re-plans of a taskflow task only), or `default`. |
| `Cost forecast: …` | Source items, plan steps, delegations, parent steps, groups, step-design launches used. Loop-inserted turns are not forecast (`conditional 0`). |
| `Work place:`, `Changed files: observed in <repo>` | Where turns work; editing turns' (`execute`, parent step) changed files will be recorded. |
| `Warning: the changed files of turn(s) … cannot be observed (<reason>)` | No git work tree or no work place: no snapshot can show those turns' changed files. Where the child's record can be read, the list holds only the files the child wrote with its file tools (scope `tool-calls`); changes made by commands are not in it, and an empty list does not mean nothing changed. |
| `Continues:`, `Carries:`, `Basis:`, `Warning: …; this plan waits for the user's approval` | A continuing plan (see "After a run"): whether it may start unapproved, the earlier run's open steps each step carries on (with their first lines), the steps that rest on an answer, parts not matched to the earlier run, and, for a stopped run, any attempt whose end is not confirmed, any `--until` range still unreleased, or a plan token of your request that was not applied. |
| `Same todolist: none` or run directories | Started runs of the same todolist (same text, or same taskflow task file) under `<ws>/tmp/runs/`: the work may be done already. A task's run whose finished work was written back and settled into the task is not listed. A run you approved yourself with an execution command does not stop an automatic start. |
| `Unmatched runs: N` | Run directories beside this one that could not be read (from an earlier skill version, say). |
| `Unreleased scope: --until=N (…)` | A continuing plan only: the earlier run's `--until` range was not released, and the steps outside it are listed. The plan is presented. |
| `Human gate: turn X must be approved by a person before turn Y; basis: "…"` | The run waits after X's work is accepted and asks you. The line quotes what the gate comes from (see "Human gates"): check that it is yours. |

### What the session writes below

- **Paths**: the path of `r0-table.md`; of `<run dir>/steps.md`, when the step-design child wrote the steps (it holds them in full); and of the run directory.
- **`Warnings:`** (or `none`) with what the table cannot show. Examples: steps departing from the workflow spec; a run directory git does not ignore (add `tmp/` to `.gitignore`); an auto-* step delegating that mode's choices; a step reporting a later step's result. It never announces that part of a step will be skipped: that part gets its own step, or you are asked first.
- **How to run the plan**, and for a taskflow task, the task file and when the session was linked to it.

## How the steps are decided

**As written**: by default, your numbered list, unchanged.

**By the step-design child**, only:

- with `--plan`;
- when you asked in words for other steps after a plan was presented;
- in a follow-up run that asks for work no document or earlier list states (with or without a workflow spec);
- in a plan continuing a re-planned or stopped run.

**The child.**

- It runs as `orchestrator-step-design` at effort `ultra`. A non-`exact` model match waits for your approval, even under `--auto`. A whole-run or `ultra` model request of yours applies to it as to a turn.
- When its model cannot be resolved, the run stops `blocked` before any plan and names two ways out: fix the `ultra` setting, or name a model in this launch (a request in the launch beats the environment's setting). It never falls to a lower source, and the session does not write the plan itself unless you ask it to.
- Its deadline is 1200 seconds, fixed.
- On Claude Code it does not see your conversation; the session gives it a file with your words. On Pi it inherits the conversation.
- The code checks its reply. A child that held more than read tools is refused: check your working tree before planning again. An untaken reply gets one more launch; a second failure stops the run `needs-human`. Nothing of the child enters the ledger.

**What it returns**, one of two:

- "your list is the steps", with a reason for each boundary in `split-reasons.md` (the Split column);
- its own steps in `<run dir>/steps.md`: one numbered list, an optional `Common to every step:` block first, no headings between steps, each boundary marked `(split: <reason>)` with a `split-reason:` line.

The table shows only first lines, so read `steps.md` before approving.

**Metadata in `steps.md`.** A step may carry `(model:)`, `(thinking:)`, `(pj:)` or `(agent:)` only if a document step carries the same mark, and an auto-* mode only if the document steps it comes from carry it. With an active spec it may add `(workflow-step: ID)` for a listed ID, or several IDs in one mark; `(effort:)` is free. It may end a step with `(when: N)`, N being an earlier step the step takes as an input: the step then runs only if that step leaves it work. Steps written from a taskflow task's Next Steps each end their first line with `(from: <item numbers>)`, naming the items they come from, so that the run's work can be written back into the task.

**Not checked.** Nothing checks that `steps.md` keeps all your work and adds none: that reading is yours.

**Editing `steps.md`.** You may edit a presented plan's `steps.md` and tell the session. It copies the file into a new run directory and plans from it. The Split column shows `edited by the user`, and boundary reasons are not checked. Metadata your document's steps lack is still refused. A step you leave without `(from: …)` in steps written from a task's Next Steps is accepted, but the run's work is then not written back into the task. The session itself never writes or edits `steps.md`.

## Approving and running

### Execution commands

An execution command is your message asking to run a presented plan: a reply to the presentation, or a later message in the same session. From another session, a message naming the plan's run directory counts, or one of that run's record files (`<plan>-table.md`, `steps.md`, `request.md`, `init-input.json`, `ledger.jsonl`, `remaining.md`; a deliverable is an input document instead). That session runs its own start checks first, and the code reads the run's state and returns one action (see "Continuing a run from another session"). The run directory must sit directly under `<ws>/tmp/runs`, `<ws>` being the starting directory of that session. When the session cannot tell which plan you mean, it shows the table again and waits. It never records an approval you did not give; without `--auto`, a plan left waiting is a correct result.

**`approve` refuses:**

- **An input that changed** since planning (the document, or the one `steps.md` came from): the plan is made again.
- **A plan whose todolist another run started** after this plan was presented: the run stops `needs-human`.
- **A plan already started:** the session just runs it.

**Limiting the work.** When your execution command limits the work to the first N steps of the presented plan ("run through step 10"), the session approves with `--until N`; when the scope is unclear or cannot be said that way, it asks before approving. Steps after N are not sent. When the steps through N are done the run waits and asks whether to go on: approve lifts the limit, reject re-plans, and "stop" ends the run. The code cannot tell that the session misread your range: `approve` and `report` print the range that was applied, so check it. A run that re-plans or stops while its range is still unreleased gets a continuing plan that is presented and waits for you, never started on its own; the range itself is not carried, so give it again in that approval if you want it.

### Continuing a run from another session

A plan or a run can be taken up in a new session by naming its run directory (or a record file), for example after the first session was closed. The code decides by the run's state, and the session does what it returns:

| The run's state | What happens |
|---|---|
| Presented, not started | Your message is the execution command: the table is pasted and the run starts without waiting. A plan that a newer plan for the same todolist replaced is refused, naming the newer run. |
| Going or waiting, no attempt of unknown end | The run goes on from its next action. |
| Going, with an attempt whose end is not confirmed (a reservation still valid, a call sent with no reply, an abandoned attempt, an unconfirmed stop) | Not taken over: the session names the attempt and, for a reservation alone, when it expires. An expiry does not mean the child stopped. |
| Re-planned, not yet continued, or stopped with turns left | A continuing plan (see "After a run"). |
| Ended, with the task write-back not done or only `settle` left | The write-back, or `settle` alone when the body is already replaced. |
| Otherwise ended | The report, with a note that the run is over. |

- **The driving session.** The code records which session drives a run and the time of each hand-over (the id comes from `CLAUDE_CODE_SESSION_ID` on Claude Code, `PI_SESSION_ID` on Pi; where it cannot be read the check is skipped and the report says so). A message in another session that tries to go on without taking the run over is refused, naming the driving session; so is the approval of a plan another session started. Closing the first session in the middle of a turn leaves that attempt unknown, so the run cannot be taken over until the reservation expires.
- **Another host.** Pi and Claude Code do not keep separate runs. A run can go on in the other harness when every model request of its turns still resolves exactly on the new host and every agent passes that host's checks (the model id may change); the code records the move (`rebind`), prints each turn's old and new model, and asks nothing. If one request does not resolve, the code names the turn and the run goes on only in its first harness, or in a new plan. A call a host refused is not moved to another host. On Claude Code, the denial check and the stop observation of a taken-over run read the transcript of the session that sent the attempt, and while one is still pending the run is not moved to Pi.
- **Flags.** A start by run directory, and a task's bare one-shot launch, take `--until` and `--release-gates`, and the plan settings `--auto`, `--replans`, `--decider` as settings of that start (see "Flags"); other flags are named as `ignored-flags`. A plan setting named for a run that already started is refused: leave it out and launch again.
- **For a taskflow task**, see "Taskflow project context".

### Under `--auto`

The first plan starts unpresented (the steps the step-design child wrote under `--plan` included), and the session names `r0-table.md` in its first report. Up to the `Re-plans:` limit, plans made again start unpresented too. The plan is presented instead, or a headless run stops `needs-human`, when:

- a resolution is not `exact`;
- an agent declares another model;
- the steps lost a mark your document gives (`Warning: marks the document gives and no step carries`);
- a continuing plan cannot be matched to its earlier run, the re-plan limit is used up, the plan is stale, or a `--until` range is still unreleased;
- the plan continues a stopped run: `--auto` alone never starts it (see "After a run").

If `Same todolist:` names a started run that you did not approve yourself with an execution command (the runs of one chain count together), the plan is presented instead and a headless run stops `needs-human` before any turn; the first plan of a new chain that lists an unsettled run is presented once, even under `--auto`. Each turn made from steps the step-design child wrote is told that work your document does not ask for is not approved.

**What still stops an unattended run for a person** (`--auto --decider=llm`):

- a choice or an approval your document gives a person: a decision turn passes it on to you, so leave it out of a document meant to run unattended;
- a human gate, which only your own words make (see "Human gates"); `--release-gates` answers one in advance;
- a decision the decider does not take: one with an irreversible or outward-facing effect, one that changes what the run is for, or one it is unsure of;
- a resolution that is not `exact`, an agent declaring another model, a lost mark, an unreleased `--until` range;
- an attempt of a stopped run whose end is not confirmed;
- a continuing plan to which an answer adds work that changes the target (`execute`, or a parent step) where the earlier run planned none; added work that only reads (`survey`, `plan`, `debug`, `review-*`) does not wait.

### Launching the same input again

Suppose a plan of this session waits presented for an input, and you launch that input again with the same `--workflow`, `--decider`, `--roles`, `--model` and free-text requests:

- **without a flag**, the table is shown again;
- **with `--auto`**, that is another launch setting, so a new plan is made. It is the first plan of this launch, so `--auto` approves it, and a check that stops an automatic start shows it and waits. The plan that waited stays unapproved, and once the new plan has started, approving the old one is stopped `needs-human`;
- **with `--plan`**, a new plan is made.

Other settings make a new plan, `--replans=N` and `--decider` among them. To change them for a plan already presented, write them in the execution command instead (see "Flags").

### Changing a presented plan

A change always makes a new plan in a new run directory:

- you ask in words for other steps (the step-design child revises them);
- you edit `steps.md`;
- the input document changes.

Every new plan is presented. If your message also asks to run it, the session does so only when the new table differs just by what you asked and what follows from it (renumbered turns, `Group` cells). Any other difference waits for you: a new `Warning:`, a `Same todolist:` run, an inexact resolution, an unrequested row.

## While it runs

The session loops: it gets the next action from the code, carries it out with the host's tools and records what it saw. `record` returns the next action in the same answer, so the session asks for one separately only at the start of a run or when none came back. One input file may hold several facts as an ordered array: the code appends them in order, and on a refusal keeps the earlier ones and names what it appended, so the session deals only with the rest. When the batch holds your decision, no next action follows: the session applies your ruling first and then asks. A `response` may leave out its copy of the reply when the code can read the child's own record; where it cannot, the code refuses and asks for the copy. On Claude Code it ends its turn while turns run and wakes on a completion notification or a watchdog verdict, so you can type meanwhile. Ask for the report at any time.

### Groups

Turns share a group only when their inputs are ready, neither needs the other's result, and neither can change a file or state the other uses. In a group, at most one `execute` turn runs checks, git or installs; others only edit the files the plan names. When unsure, turns stay in order. A group's calls go out together; whether children run side by side is up to the host. Parallel `execute` turns share one working tree.

### Human gates

A step saying a person must approve work before later steps go on (a design before it is built, a release sign-off) becomes a **gate**. Only your words make one: in steps the step-design child writes, the step that waits carries `(split: approval)` and quotes them, and the code finds the quote in your document, your launch or continuation message, or an answer you gave in a run the plan continues. A deliverable or a decision request that proposes an approval makes none; its choice goes to the decider. Once its target turn's work is accepted, the session asks you, naming the work, its deliverable and the turns held. Answer in words:

- **approve**: the held turns start, each told that a person approved that work;
- **reject**: the run re-plans, with the work you ask for in the next plan.

The code builds the question and the session pastes it unchanged, never a bare path: the target step's first line, the gist of its accepted reply, the deliverable's `## Decision request` verbatim when it has one, what the target's child wrote under `## For the approver` (what you are approving: the choices the work made that the held steps build on; a choice still open comes to you as a decision request instead) verbatim when it wrote any, the first line of the step the gate holds, and the two answers. A gate nobody answers does not stop the work being written back into a taskflow task: the item stays in its Next Steps.

**Where a gate comes from.** Every gate carries a `basis`, quoted on the `Human gate:` line of the plan table: for steps your document gave as they stand, or that you edited, a passage of the target or held step's own text, which `init` finds there; for steps the step-design child wrote, the words of yours the held step quotes for `(split: approval)`; for a gate carried from the run a plan continues, that gate's basis. `init` refuses a gate that has none of these. You see before approving that the gate came from your words.

**Answering before the work is done.** `--release-gates` answers every gate in advance, `--release-gates=02,06` only the gates whose target is turn 02 or 06. The token must appear word for word in your launch message or in the execution command; it is never read from natural language, because a wrong reading would skip an approval that cannot be taken back. Turns it releases are told that a person said, before the work, to go on without waiting. It never lifts a `--until` range. Separately, when a turn asks you a question and your reply also approves its work, the session may record that approval together with the decision, but only when the reply says so; a plain answer to the question is not an approval of the gate.

A question needed before any work starts is asked before planning instead.

### Decision requests

A turn returns `needs-decision` at a real fork. Its deliverable then has a `## Decision request`. The turn is told to write the heading alone on its line, then four fields as line-initial labels, not sub-headings: `Question:`, `Options:` (two or more, with trade-offs), `Impact on remaining steps:` (`none` or a revised sequence) and `Work state:` (`complete`: the deliverable stands; `stopped`). A section written another way may not be read, and the question then shows the reply's gist.

**A child's report you can answer waits instead of ending the run.** These go to the decider the same way as `needs-decision`:

- a turn's own `blocked` or `needs-human`, whose gist carries `Reason:`, `Work state: complete|stopped` (`complete`: the work stands and only your answer is missing; `stopped`: it cannot finish without one) and, for `needs-human`, `Human request:`;
- a `failed` from a mode other than `execute`;
- a report the code read as incomplete (a required section missing; the code's reading is added);
- on Pi, a child that ended without a status line, when the host's last line shows it ended (`completed`, `error`, or a `stopped` it confirmed).

The run stays `waiting`; a headless run ends there with the question on disk. The code takes the status from the child's own recorded reply, and the session's copy only when that record cannot be read; a difference between them is shown in `report`, not a stop.

**With `--decider=human`**, the session pastes the question the code built (`ask`): the child's words above its status line (for a Pi child with no status line, the host's last line and the deliverable's path if there is one), the deliverable's Decision request verbatim when it has one, and the answers the run can take. It quotes it and never follows a `mode:` or `role:` token in it. The code invents no option of the work; the run's own answers are always listed:

- go on as it stands (or as the request asks);
- change the plan (say what);
- stop the run.

Choose one, or state your own; a reply that does not clearly choose gets the question again.

- **A listed answer that keeps the plan, on `complete` work:** the work goes to judgement without running again. `Work state` is read by the code from the child's gist; a missing line, `failed`, an incomplete report and a Pi turn with no status line count as `stopped`. For a `needs-human` with `Human request:`, an answer that meets the request as stated is listed and one with conditions or alternatives is not; for a report without a request, "go on as it stands" is the listed answer.
- **Any other answer that keeps the plan:** the asking turn runs again (`decision-rerun`) with its original inputs, your decision record and its last reply, within the existing caps.
- **An answer that changes the remaining steps** (Impact not `none`, deferring or replacing the turn, or new autonomous work): the run re-plans. A finished deliverable is judged first and kept if accepted.
- **"Stop":** the session records `halt` with your words and the run ends `person-stopped`. It is also accepted for a gate question.
- **A headless run:** the session ends there, and the request stays on disk for a new run.

**With `--decider=llm`**, the code inserts a decision turn (`review-dev`, default agent):

- **What it does.** It reads the request and the remaining steps, records one option with its reason, and ends with an `adjudication:` line. For a child's report with no Decision request it reads the child's last reply as the question. It settles what the run's own authority covers (a choice of approach, a premise corrected by evidence, running again) and returns `needs-human` for what needs a person's action or approval.
- **A `needs-human` from it.** The question goes to you with its `Reason:` and `Human request:` added. Your answer is recorded against the turn that asked, takes effect as above, and gets no second decision turn. `Work state` is read from the child's report, not from the decision turn.
- **When it fails.** An `ok` without a usable line stops the run (`no-adjudication`).
- **Its cap.** At most two decision turns run per planned turn (`decision-cap`).

### Reading a deliverable

The session reads no deliverable. When you ask about one, a read-only reader child (`orchestrator-reader`) reads it and the code checks what it returns. A question the run asks you carries, instead, what the deliverable's own child wrote for you: its `## Decision request`, or at a gate its `## For the approver` section. The code checks nothing in those.

- **When you ask:** ask about a deliverable during a run or after it. The session hands your words to the reader and pastes the checked answer with its quotes.
- **What the answer is:** one sentence per claim, each with one or more exact quotes from the named file and their line numbers. The code finds each quote in the file, line ends read as LF, and gives the lines where it found it; a quote not in the file is dropped, and so is a claim left with no quote, with the number dropped written at the top of the answer. The session pastes the whole answer. What the reader did not find is a separate line, `Not written: <item>`, of which the code checks only the form: it does not show that the deliverable lacks the item, and the answer says the reader found nothing and that this was not checked.
- **When it fails:** an answer with nothing left after the check gets one more launch with the reason; after a second refusal the session says the deliverable could not be read and gives its path. The same happens, with no approval asked and nothing added to the plan, when the reader's model does not resolve `exact` or the reader cannot run. A reader that held more than read tools is `blocked`: its answer is not used.
- **Its model:** always `pro` (`LIMITS.md`).
- **What it does not do:** it extracts only. It accepts no work and approves no gate.

### How the session reads your messages

1. **A designation.** You name an autonomous mode as a token (`mode:execute`), or say "without subagents" or "don't use the orchestrator". The session does that work itself, and presented or waiting runs stay as they are. Without one, autonomous work on the target, reading included, is done only by turns.
2. **An answer to what waits:** an execution command, a decision or gate answer, approval of the step-design child's model, or a `--plan` answer.
3. **A question or complaint during a wait:** you get a reply, and the wait stays open. A question about a deliverable is answered from a reader's checked answer ("Reading a deliverable").
4. **"The remaining steps should change" during a run:** an interrupt. Sent turns are collected, nothing new starts, and the run re-plans. This is how you change a running plan.
5. **Other requests for autonomous work:** a follow-up run.
6. **"Go on" with nothing waiting:** after a stop, a continuing plan of the stopped run; otherwise the session says no step is left and treats it as a follow-up run. A task file's `## Next Steps` is never "the next step".
7. **A new invocation:** it starts from the beginning.

Interactive dialogues you start are fine if they write and delegate nothing. When the session changes the target itself outside a plan, it records the change in the latest run directory (`direct-actions.jsonl`).

### Steering a child (Pi)

On Pi the session steers a running child once, when the `subagent` tool reports it due (`steer.due`), with a text the code builds (`steer_message` of the call). The text says the host ends the turn at its deadline: finish if you can; otherwise stop at a safe point, write what is done and what remains into the deliverable, and return `needs-decision` with a Decision request (continue the rest, split it, drop it). A decision turn is told to return `needs-human` instead. A steered child's reply is read like any other: `ok` goes to judgement, `needs-decision` to the decider, `failed` to recovery. The accepted steer is kept as an observation in the judgement material and in `report`, so a reply that stopped early can be told apart. Claude Code has no steer.

### What the session judges

**The material.** For each turn that closes a step with `ok`, the code hands the session:

- the step's text;
- the reply's status, file and gist, and whether the reply matches the child's own record;
- on Pi, whether the host accepted a steer for the attempt;
- whether the prompt the child received is the one `next` returned (`prompt_sent`: `match`, `mismatch` or `unknown`), read on Claude Code from the transcript and on Pi from the child's session file; a difference is also named in `report` as `Prompt sent differs from the one next returned: <attempts>`. A call that was sent and differs is not stopped or cancelled: the code finds the difference from the child's record;
- whether the child read its task file: `read`, `not read` (its record can be read and shows no read of that path, by a file tool or by a command that names it) or `unknown` (its record cannot be read). Only `not read` sends the turn to the decision step; `unknown` is shown here;
- whether the deliverable exists, with its size and headings;
- its `## Verification` section;
- on Claude Code, the denial check's verdict;
- where observable, the commands the child ran (the last 30, each cut at 200 characters) and the files changed in the work place. Where the work place has no git work tree, the list holds only the files the child wrote with its file tools (scope `tool-calls`); changes made by commands are not in it, and an empty list does not mean nothing changed.

Each fact is marked self-reported, observed or unknown. Diagnosis and decision turns are not judged.

**Accept or reject.** The session accepts when the evidence and the child's report show the work does what the step asks. It rejects, with a reason, when something asked for is missing, contradicted, or reported as not done; observed facts outweigh self-reports. The code itself rejects a missing or empty deliverable.

**What it does not read.** The session reads no whole deliverable, child record or transcript, except a deliverable you ask it about. It checks the material, not the work's quality: put a review step in your plan for that.

## When a turn fails

### The recovery loop

An `execute` turn that reports `failed`, or whose work was not accepted, gets a recovery cycle:

1. **`recovery-debug`** (mode `debug`, default agent). It reads the failed deliverable and any rejection reason, and reports its diagnosis. Only a demonstrated defect calls for a proposed fix and a check. It never applies the fix.
2. **`recovery-reexecute`** (the original mode and agent). It applies only the proposed fix and runs the named checks. Without a proposed fix it verifies the result without changing the target. The parent judges it like the original.

Inserted turns take the key plus a letter (`03a-debug.md`, `03b-execute.md`). After two cycles per planned turn, the run stops `blocked` (`recovery-cap`). A `failed` reply carries a `## Failure report` (Error, Reproduction, Error output, Target file(s), Context), which the diagnosis reads.

### What stops instead

- **A report you can answer** (`blocked`, `needs-human`, a `failed` outside `execute`, an incomplete report, a Pi turn that ended without a status line) does not stop the run: it waits for your answer (Decision requests).
- **A rejected turn of a mode other than `execute`.** Only `execute` recovers; the run stops (`rejected`).
- **Other stops stay.** A child that may still be running, a cause already settled (the deadline, a denial, a cap, a refused launch), and a fault in the run's own records.
- **A permission denial** stops the run.
  - On Claude Code the code scans each turn's transcripts, and those of agents it started, for any refusal: a rule, a hook, the auto-mode classifier, an unapproved prompt. A denied turn is `blocked`, whatever it reported.
  - Turns are told to report `blocked` on a denial and never to get the denied effect another way.
  - On Pi nothing is scannable: a refusal shows only as a refused launch or in the child's report.
- **A refused launch.**
  - A permission refusal or a vanished route: `blocked`.
  - A transient rejection gets one more attempt, then `needs-human`.
  - A changed model resolution re-plans, and that plan always waits for your approval.

### Aborted turns and the restart

A turn is aborted when its reply has no valid final status line, or when its watchdog fires; a `TIMEOUT` never restarts (below).

**On Claude Code** a turn may restart once:

1. The session stops the turn and observes the stop.
2. The denial check runs.
3. A separate judge, which reads the attempt's evidence and writes only its verdict record, decides from the attempt's evidence whether a fresh run could repeat an effect it already had.

Only on the judge's `ALLOW` does the turn run once more, writing `…-attempt2.md`. These stop the run `needs-human` instead: an unconfirmed stop, a denial on a stopped turn, a refusal by the judge, or a second abort.

**On Pi** a stop cannot be observed. When the host's last line shows the child ended (`completed` without a status line, `error`, or a `stopped` it confirmed), the turn waits for your answer like any other report you can answer. When it does not, the child may still be running and the run stops `needs-human` (`stop-unconfirmable`); running the turn again is your call, as a follow-up run. A turn the host stopped at its time limit stops as `deadline` instead, and is still not taken as ended.

### Time bounds

The session sets each deadline from the turn's work. Each turn is told its own deadline in seconds from launch (a retry's too), and that a command which may run long goes to the background so it reports in time; the session adds no deadline text to a call.

- **On Claude Code**, deadlines are at most 3300 seconds, and a watchdog gives one of two verdicts:
  - **`TIMEOUT`**: the deadline passed. The run stops (`deadline`) with no restart: split the step.
  - **`STALL`**: no transcript growth for 600 seconds. The turn is handled as aborted. One long tool call looks the same.
- **On Pi**, the deadline is the call's `timeout`, at most the route's `maxTimeoutSeconds`, and the host ends the child there. A child that ends without a status line waits for your answer, or stops the run `needs-human` when the host's last line does not show it ended (Aborted turns).

## How a run ends

### The report

On end, stop or re-plan, the session pastes `report` unchanged. Its first line:

```
OK report state=<ended|stopped|replan|waiting|not-started> turns=<n> complete=<n> next=<action>
```

`state` is `ended` (every step done), `stopped` (nothing more runs), `replan` (a `Re-planned: remaining turns …; continue from <run dir>` line follows), `waiting` (going, or awaiting an answer) or `not-started` (never approved; then the first line is all `report` prints).

**The table**: `| Turn | Mode | State | Attempt | Child said | Code decided | Parent judged |`, one row per turn and attempt, inserted turns included.

- State is `complete`, `not started`, or the attempt's phase (`reserved`, `sent`, `responded`, `refused`, `cancelled`, `abandoned`).
- The next three columns are `reported=<status>` (`none` for a reply with no status line, `-` before a reply), `effective=<status>` (`-` before a reply) and `judged=accepted|rejected|-`. `effective` differs from `reported` when the code overrode the child, on a denial for example.

**`Parent steps:`** lists steps the session did itself, with their changed files and reports.

**Moves and unknown ends:** each move to another host (time, harness, each turn's old and new model) and each attempt whose end is not confirmed, with its call id.

**Waiting for your answer:** every question nobody has answered (a decision, a gate, a child's report you can answer), each in the form it was asked, so the session pastes it again whenever it comes up and a run's end never leaves one out.

**`writeback=<applies|settle|none>`**, for a run of a taskflow task: `applies` when the task's Next Steps still stand as planned and the code's write-back is yet to be written; `settle` when the body is already replaced and only the settling is left; `none` when neither applies (see the taskflow section).

**`Cost (counted from the ledger and the child records; nothing is estimated):`** lists `Launches` (planned, retries, inserted by kind), `Not launches`, `Human` (answers, and your waiting time where measured), `Parent` (accepted, not accepted, recoveries, parent steps), `Time` (first to last record; children from send to response), `Tokens` (children's input, output and cache tokens, on launches with a matched record) and `Fees` (where child records hold them).

**Not counted:** the session's own tokens and fees, the step-design child's calls (the plan table counts its launches), and in-memory children. Parallel times overlap; `LIMITS.md` (Cost) says what else the numbers leave out.

**Below the report**, the session says what it did itself and what became of any worktree the run owns.

### Stop reasons

For each cause, the session names the step, the reason in plain words, and the approval or input missing and its form; it never invents a question. A stopped run takes no more turns: fix the cause, then ask to continue it (a continuing plan from `remaining.md`, see "After a run") or for a follow-up run.

| Reason | What happened → what you do |
|---|---|
| `reported` | The code made a turn `blocked` for a denial it found, whatever the turn reported; the session quotes the child's gist, which may not name the denial. → Change the permission. A child's own `blocked` or `needs-human` does not stop here: it waits for your answer. |
| `person-stopped` | You told the run to stop at a question (`halt`). → Nothing; ask for a follow-up run to go on. |
| `rejected` | A non-`execute` turn was not accepted, or its deliverable is missing or empty. → Sharpen the step or its inputs. |
| `recovery-cap` | Two recovery cycles did not fix it. → Read the `debug` deliverables; fix or split. |
| `decision-cap`, `no-adjudication` | Decision turns did not settle it. → Decide yourself. |
| `deadline` | Out of time. → Split the step. |
| `launch-refused`, `relaunch-cap` | The host refused a launch (quoted), or rejected it twice. → Fix the permission, route or host. |
| `stop-unconfirmable` | On Pi, a turn ended without a status line and the host's last line does not show it ended (a stop at its time limit is `deadline`). → Check what it left; rerun if safe. |
| `stop-unconfirmed`, `stop-not-denial`, `restart-cap`, `restart-refused` | On Claude Code, an aborted turn's stop was unconfirmed, showed a refusal that may be the stop itself, aborted again, or the judge refused. → Check what it changed. |
| `reservation-expired`, `abandoned` | A call was not confirmed sent within 120 seconds, or the session gave up an attempt (unknown whether sent, never returning, or its watchdog refused). → Check whether the child ran; see "Setup" for the watchdog. A continuation of such a run is presented with a warning and needs your approval. |
| `conflicting-results`, `late-reply` | A recorded reply contradicts another reply or a recorded stop. → Inspect the attempt first. A reply that differs from the child's own record is not a stop: the record decides, and the difference shows in `report`. |
| `no-eligible-turn` | No turn of the current group could start. → Read the report's table. |

## After a run

### Re-planned runs and continuing plans

**When a run re-plans.** Its remaining steps must change when:

- a decision answer changed them;
- a person rejected a gate;
- you interrupted;
- the host refused a launch over a changed resolution.

Running turns are collected and the run ends. `<run dir>/remaining.md` holds `## Done`, `## Open`, `## Unresolved human gates` and `## Answers`. The session pastes the report, says why, and makes a **continuing plan** (`references/continuing.md`).

**The continuing plan.**

- **Directory**: a new run directory with the same slug and a copy of `request.md`; the settings are the ones the earlier run used.
- **Steps**: always written by the step-design child from the same document and `remaining.md`. It changes only what the answers ask and leaves out finished work. A step that carries on an open step of the earlier run says so with `(carries: N)`, the mark `remaining.md` gives that open step: it takes that step's document items as its own, a mark of that step it drops is shown as a warning, and the mark alone grounds it, so a run of a document with no numbered line can be continued. `remaining.md` also gives each step's first line.
- **Gates**: every unresolved gate carries over.
- **Table**: `Continues:`, `Basis:` and any unmatched-part `Warning:` lines.
- **Once only**: a run can be continued only once.
- **Starting**: it starts unapproved only when the run's `Re-plans:` limit (from `--auto`, `--replans=N`, or the default 2 for a taskflow task's Next Steps) has one left, the cause was not a changed resolution, the plan is not stale, no `--until` range is still unreleased, and no warning says it waits. A re-plan you caused (a rejected gate, your interrupt, your answer) uses the limit too. Otherwise it is presented.

**A run that stopped.** When `next` stops a run whose source is a document it writes `<run dir>/remaining.md`, built as for a re-plan. Asking to continue makes a continuing plan from it: the new `request.md` is the old one plus your words, and a step that your words add beyond the document is marked `(basis: request)`, and plan tokens among the leading ones of your words set the new plan's settings. Your request starts the plan without a second approval (the table is pasted, not waited on) only when the table has no ambiguity, every selection is exact, the stopped run holds no attempt whose end is unconfirmed (`reservation-expired`, `abandoned`, a Pi `stop_unconfirmed`) and no `--until` range is unreleased. Otherwise it is presented with a warning and you approve it yourself. It does not use the re-plan limit, and `--auto` alone never starts it. A taskflow task's stopped run is written back into the task's Next Steps, and the next plan starts from them (its step-design child also reads the stopped run's `remaining.md`); when the write-back was refused and Next Steps still stand as planned, the continuing plan is used instead, and the task's Next Steps stay as they are until that run ends.

### Follow-up runs

A request for more autonomous work after a run ended, stopped or re-planned starts a **follow-up run**: a new run in the same session with its own plan and approval. It never changes the earlier plan.

- **Carried**: `--workflow`, `--decider`, `--roles`, and your model, thinking and agent requests. A request in the follow-up message replaces the carried one. The plan settings (`--auto`, `--replans`, `--decider`) the earlier run used, those its start set included, are carried too unless the follow-up message gives its own, so a follow-up of an `--auto` run starts unpresented. `--until` and `--release-gates` are never carried: step numbers and gates belong to one plan.
- **Its todolist**, the first case that applies:
  1. **You supply one**: a document, a task file's name, or text stating the work ("go on" and "implement it" state none).
  2. **An earlier deliverable holds a numbered list**: the one you name, else the last accepted `plan` deliverable, taken as written.
  3. **You asked for work and nothing carries a list**: the step-design child decides the steps, on the spec when one is active, reading the earlier run's table and the deliverable you name (else the last accepted one) by path. The session asks for a todolist only when you asked for no work, and never writes one itself.
- **Earlier deliverables** reach new turns by path, through the document or the step text.

### A re-plan never continued

If a re-planned run never got its continuing plan, a later launch on the same todolist is refused, naming that run. `KNOWN_ISSUES.md` gives the workaround.

### Runs begun before this version

This version records the settings a start took and the steps a continuing plan carries. A run or plan made before it is not read: naming it is refused, it cannot be continued, and a new launch on its todolist counts it under `Unmatched runs:` and is not stopped by it. Nothing converts it (`KNOWN_ISSUES.md`).

## Taskflow project context (optional)

**The session's task as the todolist.** You invoke the skill with no document and no stated work, and the invoking turn's `[Progress Session]` header names a project. The `## Next Steps` of the task this session is linked to (the task whose log holds this session's newest entry; it must be in `1_in_progress/`) become the todolist.

- Item n is step n (bullets allowed); Step 0 and the metadata rules apply. The slug is the task file's name without its date and extension, and the session names the task and when it was linked below the table.
- No linked task, two tasks linked at the same time, a linked task outside `1_in_progress/` (move it there), or a task with no or empty Next Steps stops the run; the session never picks another task.
- **One launch for the task.** Before planning, the code (`resume --project`) looks at the runs of tasks in the project's `1_in_progress/` and returns one action: a presented plan not yet approved starts (table pasted, not waited on; a guard that would stop an automatic start, such as an inexact selection, presents it instead), a waiting run goes on, a re-planned or stopped one gets its continuing plan, an ended one with a write-back left gets it (`settle` alone when the body is already replaced). One candidate acts; several are listed for you to choose from (a headless run stops `needs-human`); none leaves a new plan from the task's Next Steps, presented, with up to 2 automatic re-plans.
- If `Same todolist:` names an earlier run of this task file, the session warns that these steps may have run, and an automatic start is refused unless you approved that run yourself.
- **While the run is going**, from the presentation of its plan until it ends or stops (after a re-plan, until the run that continues it does), the session leaves the task's `## Next Steps` as they are, though taskflow's guidelines otherwise have them rewritten after every turn that advances the task. The run reads them as its source: a change keeps the plan from starting and its work from being written back.
- **After the run ends or stops**, the session writes its work back into the task: it replaces the task's `## Next Steps` with what the code prints (the items the run, and any run it continues, finished are removed; the numbered ones left are renumbered from 1). An item is removed only when every step made from it was completed, so an item with a dialogue step (`discuss`, …), which no run does, stays; so does an item whose work waits for a gate's approval that was never given (the gate's target did not finish, finished unanswered, or is a carried gate still unresolved). With every item finished, the section keeps only the text that stood before the list, or nothing: an empty Next Steps is taskflow's own completion signal. The rest of the task file, its `updated:` date and its log among them, follows taskflow's own rules. When none of the items left was started, the session then settles the run, and later plans of this task no longer name it under `Same todolist:`. The code refuses the write-back, and the task file stays as it is, when the Next Steps were edited after the run was planned, the task file moved to another folder, a step does not name the task items it comes from (in a `steps.md` you edited), or the run stopped holding an answer that changes its remaining steps and that no re-plan took up (a decision, a rejected gate or your interrupt, recorded before the run stopped): carry that answer into the Next Steps yourself. In each case the session says why in its end report, and later plans of this task still name the run under `Same todolist:`. `report` says which step applies (`writeback=`, in the report section). A run that re-plans writes nothing back; the run that continues it does.
- Text that only narrows the steps ("only the tests") is a scope hint; text stating work is its own todolist. Follow-up runs do not apply this on their own.

**A turn's project** is the first of these that applies:

1. your instruction in the invocation, then the step's `(pj: NAME|none)`;
2. the invoking turn's header project;
3. none.

Projects are fixed at planning; an unknown one stops the run `blocked`.

**What a project turn gets.** A block naming the project's index and rules. The turn follows those rules where they do not conflict with its mode rules and reply contract, and writes under the project directory only what its Task line asks.

**What project rules do not reach.** The session's own run files: `request.md`, `input-todolist.md`, `init-input.json`, record files, step-design context files and `worktree.md`. These are written exactly as the skill prescribes, with nothing a project rule asks to add. If a rule forbids what one of them must hold, the run stops `needs-human`, naming the rule and the file.

## Workflow specs

A **workflow spec** advises on a task type. Turn one on with `--workflow=<name>`, or name it in your document.

**Bundled specs.**

- **`dev`**: investigate → design → design review → implement → class disposition → integration test → implementation review → remediate → docs-sync judgement → docs-sync apply. You copy its defect-fix clauses into the matching steps.
- **`research`**: evidence-led rounds (method, gather, validate, reason, draft, challenge, plus optional rows). Its turn policy reaches a turn only when your todolist passes the spec file to it.

**What a spec does.** Your todolist stays authoritative and Step 0 is unchanged. A spec acts only in these ways:

- departures from its sequence appear under `Warnings:`;
- a row's effort pin applies only to a step naming it first in `(workflow-step: ID)`; a spec can list rows that never share a step, and mark rows needed only if an earlier row finds something (a `when` column), which the step-design child builds as `(when: N)` steps;
- a follow-up run may build its steps on it.

Spec text never enters a turn's prompt. To write one, read `WORKFLOW_SPEC_AUTHORING.md`.

## The run directory

Each run is reserved under `<ws>/tmp/runs`. `<ws>` is where the session started, never a worktree made later. When this directory does not exist yet, the skill creates it once with a visible `mkdir -p "<ws>/tmp/runs"` and reserves again. In Browser Access Restricted access the host refuses that `mkdir`, so the administrator prepares the directory beforehand and adds it to the writable paths; the workspace root need not be writable. The skill uses the host's file tools to read its installed files. For each plan it passes the concrete absolute candidate `<ws>/tmp/runs/<YYYY-MM-DD>_<slug>` to `run_dir.js new --run-dir`; the helper still goes through shell review and does not create the parent directories.

The date is the local date when making the plan. The slug is the input file's name without its extension (characters other than ASCII letters, digits, `.`, `_` and `-` become `-`; leading `.` and `-` and trailing `.` are dropped; an empty slug becomes `run`), or `input-todolist` for a todolist in the launch text. A taskflow task's name also drops its date, and a follow-up built on a spec uses `followup-<earlier slug>`. The helper adds `-2`, `-3`, … on collision. The path it prints is the one used for the run. The skill never reuses, deletes or moves a run directory or its contents.

| File | Content |
|---|---|
| `ledger.jsonl` | The run's record, written only by the code. |
| `request.md`, `input-todolist.md` | Your launch message (with `--plan` answers); a todolist written in it. |
| `steps.md`, `split-reasons.md`, `step-design-<n>.json`, `step-design-<n>-reply.md` | The step-design child's output, launches and replies. |
| `r0-table.md` | The plan table. |
| `r0-task-sources.json` | The steps as the code read them. It is checked against the plan before each call, and a change stops the run. |
| `<key>-<mode>.md` | A deliverable, with no `auto-` prefix (`03-execute.md`). Later attempts are `-attempt<n>.md`; inserted turns are `03a-debug.md`, `03b-execute.md`. |
| `<key>-reason.md`, `<key>-decision-<n>.md`, `<key>-remaining.md`, `remaining.md` | A rejection reason; a decision with its answer; a decision turn's remaining steps; the work left after a re-plan or a stop (the continuing plan of a stopped document run reads it). |
| `…-last-reply.md`, `…-tree-before.json` | An attempt's last reply; the work tree before an editing turn. |
| `<key>-<n>-stop.json`, `-evidence.json`, `-judge-prompt.md`, `-judge.md` | Claude Code: a stop observation and the restart judge's records. |
| `direct-actions.jsonl`, `worktree.md` | The session's own changes outside a plan; a worktree this run owns. |

`node <skill dir>/scripts/delegation_plan.js audit --run <run dir>` checks a ledger afterwards: `OK audit …`, or `VIOLATION` lines and `FAILED <n> violation(s)`. Leave the input document alone during a run: Task lines are fixed at planning, but turns read the document by path.

**Worktrees.** The skill sets up none.

- One the session creates for a run is owned by it: created after approval and recorded in `worktree.md`. `<ws>`, worktrees you made and the run directory are never owned, so never deleted.
- An owned `delete-after-final` worktree is deleted only after `state=ended`, or when you explicitly discard the run, and only under a separate removal rule in the session's context. Otherwise the deletion stays pending, with its reasons (no such rule, uncommitted tracked changes, unconfirmed ownership). A run that stopped, waits or re-planned gets no cleanup.

## What it does not do

- **No rollback or checkpoint around `execute` turns.** Working-tree safety is your git hygiene.
- **No interruption inside a running step.** A turn already running is waited on, never cut. A run goes on from its next action ("Continuing a run from another session"); a stopped run is continued only by a new continuing plan.
- **No migration of earlier runs.** This version changed the ledger's records (the plan, the start, the reservation, and the new `drive` and `rebind` records). A run begun before it that is waiting, unapproved or not yet continued is no longer read: finish or drop it before you install this version. Nothing converts a ledger, and `Same todolist:` only counts such a run.
- **No version pinning.** An edit to the installed skill reaches every running run and every waiting plan.

## Related docs

- `LIMITS.md`: what the code cannot see or enforce, and how each point is observed.
- `KNOWN_ISSUES.md`: issues left open on purpose, with workarounds.
- `WORKFLOW_SPEC_AUTHORING.md`: writing a workflow spec.
- `AUTHORING_CONTRACT.md`: the maintenance contract, for people who change the skill.
- `skills/orchestrator/SKILL.md` and `references/`: the execution spec the session follows.
