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
- **`git`** where the turns work. Without it, the files a turn changed cannot be observed, and the plan table warns.
- **On Pi**, the skill under the agent directory: `~/.pi/agent/skills/orchestrator/`, or under `$PI_CODING_AGENT_DIR` when that variable is set. The session looks for its scripts there.
- **On Pi**, model settings for the three efforts are recommended: `pi.childSession.model.<basic|pro|ultra>Provider`, `…Model` and `…Thinking`, nine settings in all. A turn of an effort whose setting is complete runs on it and ignores the skill's profile for that effort. Without them, a turn runs on the profile's model, which Pi takes only while `pi.subagent.explicitModels` is open (closed by default); otherwise the run stops `blocked` before approval and says what to set. The same channel is needed whenever you name a model or a thinking level yourself.
- **On Claude Code**, the commands below assume `~/.claude/skills/orchestrator/`.

### Linking the bundled agents

`skills/orchestrator/subagents/` holds two agents:

- **`orchestrator-turn`**: Claude Code's default agent for turns. It has every tool a subagent gets except `Agent`, so a turn cannot delegate again.
- **`orchestrator-step-design`**: the read-only step-design child on both hosts. Its tools are `Read`, `Grep` and `Glob`.

**Claude Code.** Link both into the user agents directory, then start a new Claude Code process: a running one does not reload agent definitions.

```bash
mkdir -p "$HOME/.claude/agents"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-turn.md" "$HOME/.claude/agents/orchestrator-turn.md"
ln -s "$HOME/.claude/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.claude/agents/orchestrator-step-design.md"
```

**Pi.** Turns run as the host's `general-purpose`, so link only the step-design child. With `PI_CODING_AGENT_DIR` set, both paths start there instead of at `$HOME/.pi/agent`.

```bash
mkdir -p "$HOME/.pi/agent/agents"
ln -s "$HOME/.pi/agent/skills/orchestrator/subagents/orchestrator-step-design.md" "$HOME/.pi/agent/agents/orchestrator-step-design.md"
```

**If a definition is missing**, the skill stops `blocked` before any plan and prints the link command. It never substitutes `general-purpose`. On Claude Code, `orchestrator-step-design` must be listed with exactly `(Tools: Read, Grep, Glob)`.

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

Nobody answers a headless run: without `--auto` it ends at the presented plan, a gate or decision question ends the session with the run waiting, and an approval it cannot get stops it `needs-human`. **Prefer a fresh session**: from the invocation until the session ends, the skill's rules about the target hold.

## Invoking it

Claude Code: `/orchestrator path/to/plan.md`, or "Use the orchestrator skill on path/to/plan.md". Pi: `/skill:orchestrator path/to/plan.md`. Flags go in the same message.

### The input document

- **Any format**, passed by path. The session reads all of it; a child gets its path, never its text pasted in.
- **The steps are the numbered list, as written.** A step starts at the beginning of a line with `1.` or `1)` and a space, and runs to the next numbered line, nested lists included; the last step runs to the end of its section (or file), so put nothing after the list there. Only numbered lines at the start of a line and outside code fences start a step. The session names the section holding the list (by its heading), or the whole file.
- **No list line at all**: the document is one step, its whole text.
- **Bullets only** (`-`, `*`, `+`, no numbered line): refused. Number the steps or launch with `--plan`; the session never numbers them.
- **A todolist in your launch message** is saved unchanged as `<run dir>/input-todolist.md` and used as the document.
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
| `--auto[=N]` | The first plan starts unpresented, and so do up to `N` plans made again for any cause but a changed model resolution. `--auto` = 2; `--auto=0` lets only the first go. Only exactly pinned plans qualify (see "Approving and running"). |
| `--plan` | The step-design child decides the steps from whatever you gave. The plan is presented; a later execution command runs it. |
| `--roles`, `--roles=always` | A role is inferred for every turn. By default none is, and a role your todolist states is kept. |
| `--workflow=<name>` | Loads `workflows/<name>.md` as guidance. A spec named in your document counts the same. |
| `--decider=human\|llm` | Who answers `needs-decision`: you (default), or an inserted `review-dev` decision turn. |
| `--model=<ultra>,<pro>,<basic>` | A model request: three values per effort (an empty slot is no request), or one value for the whole run. |

There is no `--agent`: use `(agent: NAME)` on a step, or your launch message's words. Flags use `--` because a `mode:` or `role:` token would be taken by the role-mode hook.

**These stop before any plan:**

- `--plan` with `--auto`;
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

**What a turn receives:** the `mode:` (and `role:`) header and the mode's rules; `Task:`, the step's text without metadata (and `Part:` for a split); your `Common to every step:` block; for `plan`, `survey` and `execute` turns, a sentence on what you approved; `Context to read:` with its inputs and the document; a project block where it has one; its deliverable path; and its reply contract.

**The reply contract:**

- The reply's last line is the status line; `failed` is for `execute` only.
- An `execute` turn records its checks under `## Verification`.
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
Automatic: none
Decider: human
Cost forecast: source items 3, plan steps 3, delegations 3, parent steps 0, conditional 0, groups 3, step-design launches used 0
Work place: C:/work/importer
Changed files: observed in C:/work/importer
Same todolist: none
Human gate: turn 02 must be approved by a person before turn 03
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
| Split | The step-design child's reason for the boundary before the step (`boundary`, `review`, `context`, `parallel`, `capacity`, `deliverable`, `user`, with text); `none needed (marks)` or `(run condition)`; `edited by the user`; else `—`. |

### Lines below the table

| Line | What to check |
|---|---|
| `Route: native subagent on <host> (available); default agent <name>` | Turns use the host's own subagent tool; an unavailable route refuses the plan. |
| `Agent <name>: <state>, <source>, <tools>[, without …]` | One per agent used: do its tools fit the work? |
| `Warning: …` on an agent | Unknown tools, another scope, or a differing declared model; only the last ends `--auto cannot start this plan`. |
| `Environment: basic <state>; pro <state>; ultra <state>` | Pi only: each effort's child-model setting as observed when the plan was made (`configured` with its model and thinking, `absent`, `unset`, …). A configured effort's turns should show an `environment` selection, not `skill`. |
| `Selection <name>: …; <source> request "<words>"; …` | Where each model came from (`runtime`, `environment`, `skill`), in your words. |
| `Warning: selection <name> matched its request as <match>, not exact: --auto cannot start this plan` | Is that the model you meant? |
| `Warning: marks the document gives and no step carries (document item <n>: <marks>): --auto cannot start this plan` | Steps written from your document lost a `(model:)`, `(thinking:)`, `(agent:)`, `(pj:)`, `(workflow-step:)` or auto-* mark you wrote (in a continuing plan, on the items its steps come from). Approve only if the steps should run without it. |
| `Automatic:`, `Decider:` | `none` or `--auto=N`; `human` or `llm`. |
| `Cost forecast: …` | Source items, plan steps, delegations, parent steps, groups, step-design launches used. Loop-inserted turns are not forecast (`conditional 0`). |
| `Work place:`, `Changed files: observed in <repo>` | Where turns work; editing turns' (`execute`, parent step) changed files will be recorded. |
| `Warning: the changed files of turn(s) … cannot be observed (<reason>)` | No git work tree or no work place: those turns are judged without that evidence. |
| `Continues:`, `Basis:`, `Warning: …; this plan waits for the user's approval` | A continuing plan (see "After a run"): whether it may start unapproved, the steps that rest on an answer, and parts not matched to the earlier run. |
| `Same todolist: none` or run directories | Started runs of the same todolist (same text, or same taskflow task file) under `<ws>/tmp/runs/`: the work may be done already. A task's run whose finished work was written back and settled into the task is not listed. |
| `Unmatched runs: N` | Run directories beside this one that could not be read (from an earlier skill version, say). |
| `Human gate: turn X must be approved by a person before turn Y` | The run waits after X's work is accepted and asks you. |

### What the session writes below

- **Paths**: the path of `r0-table.md`; of `<run dir>/steps.md`, when the step-design child wrote the steps (it holds them in full); and of the run directory.
- **`Warnings:`** (or `none`) with what the table cannot show. Examples: steps departing from the workflow spec; a run directory git does not ignore (add `tmp/` to `.gitignore`); an auto-* step delegating that mode's choices; a step reporting a later step's result. It never announces that part of a step will be skipped: that part gets its own step, or you are asked first.
- **How to run the plan**, and for a taskflow task, the task file and when the session was linked to it.

## How the steps are decided

**As written**: by default, your numbered list, unchanged.

**By the step-design child**, only:

- with `--plan`;
- when you asked in words for other steps after a plan was presented;
- in a follow-up run built on a workflow spec;
- in a plan continuing a re-planned run.

**The child.**

- It runs as `orchestrator-step-design` at effort `ultra`. A non-`exact` model match waits for your approval, even under `--auto`.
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

An execution command is your message asking to run a presented plan: a reply to the presentation, or a later message in the same session. From another session, only a message naming the plan's run directory counts; that session runs its own start checks first, and a different host or starting directory stops it `blocked`. When the session cannot tell which plan you mean, it shows the table again and waits. It never records an approval you did not give; without `--auto`, a plan left waiting is a correct result.

**`approve` refuses:**

- **An input that changed** since planning (the document, or the one `steps.md` came from): the plan is made again.
- **A plan whose todolist another run started** after this plan was presented: the run stops `needs-human`.
- **A plan already started:** the session just runs it.

### Under `--auto`

The first plan starts unpresented, and the session names `r0-table.md` in its first report. The plan is presented instead, or a headless run stops `needs-human`, when:

- a resolution is not `exact`;
- an agent declares another model;
- the steps lost a mark your document gives (`Warning: marks the document gives and no step carries`);
- a continuing plan cannot be matched to its earlier run, or was not granted an automatic start.

If `Same todolist:` names a started run, the run stops `needs-human` before any turn. Steps the step-design child wrote ride `--auto` only in a continuing plan, and each such turn is told that work your document does not ask for is not approved.

### Launching the same input again

Suppose a plan of this session waits presented for an input, and you launch that input again with the same `--workflow`, `--decider`, `--roles`, `--model` and free-text requests:

- **without a flag**, the table is shown again;
- **with `--auto`**, that is another launch setting, so a new plan is made. It is the first plan of this launch, so `--auto` approves it, and a check that stops an automatic start shows it and waits. The plan that waited stays unapproved, and once the new plan has started, approving the old one is stopped `needs-human`;
- **with `--plan`**, a new plan is made.

Other settings make a new plan.

### Changing a presented plan

A change always makes a new plan in a new run directory:

- you ask in words for other steps (the step-design child revises them);
- you edit `steps.md`;
- the input document changes.

Every new plan is presented. If your message also asks to run it, the session does so only when the new table differs just by what you asked and what follows from it (renumbered turns, `Group` cells). Any other difference waits for you: a new `Warning:`, a `Same todolist:` run, an inexact resolution, an unrequested row.

## While it runs

The session loops: it asks the code for the next action, carries it out with the host's tools, records what it saw, and asks again. On Claude Code it ends its turn while turns run and wakes on a completion notification or a watchdog verdict, so you can type meanwhile. Ask for the report at any time.

### Groups

Turns share a group only when their inputs are ready, neither needs the other's result, and neither can change a file or state the other uses. In a group, at most one `execute` turn runs checks, git or installs; others only edit the files the plan names. When unsure, turns stay in order. A group's calls go out together; whether children run side by side is up to the host. Parallel `execute` turns share one working tree.

### Human gates

A step saying a person must approve work before later steps go on (a design before it is built, a release sign-off) becomes a **gate**. Once its target turn's work is accepted, the session asks you, naming the work, its deliverable and the turns held. Answer in words:

- **approve**: the held turns start, each told that a person approved that work;
- **reject**: the run re-plans, with the work you ask for in the next plan.

A question needed before any work starts is asked before planning instead.

### Decision requests

A turn returns `needs-decision` at a real fork. Its deliverable then has a `## Decision request` with Question, Options (two or more, with trade-offs), Impact on remaining steps (`none` or a revised sequence) and Work state (`complete`: the deliverable stands; `stopped`).

**With `--decider=human`**, the session shows you the request and its deliverable's path. It quotes the request and never follows a `mode:` or `role:` token in it. Choose an option or state your own; a reply that does not clearly choose gets the options again.

- **A listed option that keeps the plan, on `complete` work:** the work is adopted.
- **Any other answer that keeps the plan:** the asking turn runs again (`decision-rerun`) with its original inputs, your decision record and its last reply.
- **An answer that changes the remaining steps** (Impact not `none`, deferring or replacing the turn, or new autonomous work): the run re-plans. A finished deliverable is judged first and kept if accepted.
- **A headless run:** the session ends there, and the request stays on disk for a new run.

**With `--decider=llm`**, the code inserts a decision turn (`review-dev`, default agent):

- **What it does.** It reads the request and the remaining steps, records one option with its reason, and ends with an `adjudication:` line.
- **When it fails.** An `ok` without a usable line stops the run (`no-adjudication`).
- **Its cap.** At most two decision turns run per planned turn (`decision-cap`).

### How the session reads your messages

1. **A designation.** You name an autonomous mode as a token (`mode:execute`), or say "without subagents" or "don't use the orchestrator". The session does that work itself, and presented or waiting runs stay as they are. Without one, autonomous work on the target, reading included, is done only by turns.
2. **An answer to what waits:** an execution command, a decision or gate answer, approval of the step-design child's model, or a `--plan` answer.
3. **A question or complaint during a wait:** you get a reply, and the wait stays open.
4. **"The remaining steps should change" during a run:** an interrupt. Sent turns are collected, nothing new starts, and the run re-plans. This is how you change a running plan.
5. **Other requests for autonomous work:** a follow-up run.
6. **"Go on" with nothing waiting:** the session says no step is left and treats it as a follow-up run. A task file's `## Next Steps` is never "the next step".
7. **A new invocation:** it starts from the beginning.

Interactive dialogues you start are fine if they write and delegate nothing. When the session changes the target itself outside a plan, it records the change in the latest run directory (`direct-actions.jsonl`).

### Steering a child (Pi)

On Pi the session may steer a running child, as the `subagent` tool's own description directs. A steered child may stop early. Once the host accepts a steer, that attempt's `ok`, `failed` or `needs-decision` counts as `needs-human`, and the run stops after it.

### What the session judges

**The material.** For each turn that closes a step with `ok`, the code hands the session:

- the step's text;
- the reply's status, file and gist, and whether the reply matches the child's own record;
- on Claude Code, whether the prompt the child received is the one `next` returned (`prompt_sent`: `match`, `mismatch` or `unknown`); a difference is also named in `report` as `Prompt sent differs from the one next returned: <attempts>`;
- whether the deliverable exists, with its size and headings;
- its `## Verification` section;
- on Claude Code, the denial check's verdict;
- where observable, the commands the child ran (the last 30, each cut at 200 characters) and the files changed in the work place.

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

- **`blocked` or `needs-human` from a turn.** Its gist carries `Reason:`, and `Human request:` for `needs-human`.
- **A `failed` or rejected turn of a mode other than `execute`.** Only `execute` recovers.
- **A permission denial.**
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

**On Pi** a stop cannot be observed, so an aborted turn stops the run `needs-human` (`stop-unconfirmable`). Running it again is your call, as a follow-up run.

### Time bounds

The session sets each deadline from the turn's work.

- **On Claude Code**, deadlines are at most 3300 seconds, and a watchdog gives one of two verdicts:
  - **`TIMEOUT`**: the deadline passed. The run stops (`deadline`) with no restart: split the step.
  - **`STALL`**: no transcript growth for 600 seconds. The turn is handled as aborted. One long tool call looks the same.
- **On Pi**, the deadline is the call's `timeout`, at most the route's `maxTimeoutSeconds`, and the host ends the child there. A child that ends without a status line stops the run `needs-human`.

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

**`Cost (counted from the ledger and the child records; nothing is estimated):`** lists `Launches` (planned, retries, inserted by kind), `Not launches`, `Human` (answers, and your waiting time where measured), `Parent` (accepted, not accepted, recoveries, parent steps), `Time` (first to last record; children from send to response), `Tokens` (children's input, output and cache tokens, on launches with a matched record) and `Fees` (where child records hold them).

**Not counted:** the session's own tokens and fees, the step-design child's calls (the plan table counts its launches), and in-memory children. Parallel times overlap; `LIMITS.md` (Cost) says what else the numbers leave out.

**Below the report**, the session says what it did itself and what became of any worktree the run owns.

### Stop reasons

For each cause, the session names the step, the reason in plain words, and the approval or input missing and its form; it never invents a question. A stopped run is over: fix the cause, then ask for a follow-up run.

| Reason | What happened → what you do |
|---|---|
| `reported` | The turn ended `blocked` or `needs-human`, by its report or the code's reading (a denial, a missing required section, a steer, a `failed` outside `execute`). → Supply what the session's stop message names (the child's `Reason:` or `Human request:` when it gave them). |
| `rejected` | A non-`execute` turn was not accepted, or its deliverable is missing or empty. → Sharpen the step or its inputs. |
| `recovery-cap` | Two recovery cycles did not fix it. → Read the `debug` deliverables; fix or split. |
| `decision-cap`, `no-adjudication` | Decision turns did not settle it. → Decide yourself. |
| `deadline` | Out of time. → Split the step. |
| `launch-refused`, `relaunch-cap` | The host refused a launch (quoted), or rejected it twice. → Fix the permission, route or host. |
| `stop-unconfirmable` | On Pi, a turn ended without a status line. → Check what it left; rerun if safe. |
| `stop-unconfirmed`, `stop-not-denial`, `restart-cap`, `restart-refused` | On Claude Code, an aborted turn's stop was unconfirmed, showed a refusal that may be the stop itself, aborted again, or the judge refused. → Check what it changed. |
| `reservation-expired`, `abandoned` | A call was not confirmed sent within 120 seconds, or the session gave up an attempt (unknown whether sent, never returning, or its watchdog refused). → Check whether the child ran; see "Setup" for the watchdog. |
| `conflicting-results`, `record-mismatch`, `late-reply` | A recorded reply contradicts another reply, the child's own record, or a recorded stop. → Inspect the attempt first. |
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

- **Directory**: a new run directory with the same slug and a copy of `request.md`; your launch settings are unchanged.
- **Steps**: always written by the step-design child from the same document and `remaining.md`. It changes only what the answers ask and leaves out finished work.
- **Gates**: every unresolved gate carries over.
- **Table**: `Continues:`, `Basis:` and any unmatched-part `Warning:` lines.
- **Once only**: a run can be continued only once.
- **Starting**: it starts unapproved only when the first launch had `--auto`, re-plans are left, the cause was not a changed resolution, and no warning says it waits. Otherwise it is presented.

### Follow-up runs

A request for more autonomous work after a run ended, stopped or re-planned starts a **follow-up run**: a new run in the same session with its own plan and approval. It never changes the earlier plan.

- **Carried**: `--workflow`, `--decider`, `--roles`, and your model, thinking and agent requests. A request in the follow-up message replaces the carried one. `--auto` is never carried: a follow-up plan is always presented.
- **Its todolist**, the first case that applies:
  1. **You supply one**: a document, a task file's name, or text stating the work ("go on" and "implement it" state none).
  2. **An earlier deliverable holds a numbered list**: the one you name, else the last accepted `plan` deliverable, taken as written.
  3. **A workflow spec is active**, you asked for work, and nothing carries a list: the step-design child builds steps on the spec. Without a spec, the session asks for a todolist or `--workflow`.
- **Earlier deliverables** reach new turns by path, through the document or the step text.

### A re-plan never continued

If a re-planned run never got its continuing plan, a later launch on the same todolist is refused, naming that run. `KNOWN_ISSUES.md` gives the workaround.

## Taskflow project context (optional)

**The session's task as the todolist.** You invoke the skill with no document and no stated work, and the invoking turn's `[Progress Session]` header names a project. The `## Next Steps` of the task this session is linked to (the task whose log holds this session's newest entry; it must be in `1_in_progress/`) become the todolist.

- Item n is step n (bullets allowed); Step 0 and the metadata rules apply. The slug is the task file's name without its date and extension, and the session names the task and when it was linked below the table.
- No linked task, two tasks linked at the same time, a linked task outside `1_in_progress/` (move it there), or a task with no or empty Next Steps stops the run; the session never picks another task.
- If `Same todolist:` names an earlier run of this task file, the session warns that these steps may have run, and `--auto` refuses to start.
- **While the run is going**, from the presentation of its plan until it ends or stops (after a re-plan, until the run that continues it does), the session leaves the task's `## Next Steps` as they are, though taskflow's guidelines otherwise have them rewritten after every turn that advances the task. The run reads them as its source: a change keeps the plan from starting and its work from being written back.
- **After the run ends or stops**, the session writes its work back into the task: it replaces the task's `## Next Steps` with what the code prints (the items the run, and any run it continues, finished are removed; the numbered ones left are renumbered from 1). An item is removed only when every step made from it was completed, so an item with a dialogue step (`discuss`, …), which no run does, stays. With every item finished, the section keeps only the text that stood before the list, or nothing: an empty Next Steps is taskflow's own completion signal. The rest of the task file, its `updated:` date and its log among them, follows taskflow's own rules. When none of the items left was started, the session then settles the run, and later plans of this task no longer name it under `Same todolist:`. The code refuses the write-back, and the task file stays as it is, when the Next Steps were edited after the run was planned, the task file moved to another folder, a step does not name the task items it comes from (in a `steps.md` you edited), a human gate of the run still waits for an answer, or the run stopped holding an answer that changes its remaining steps and that no re-plan took up (a decision, a rejected gate or your interrupt, recorded before the run stopped): carry that answer into the Next Steps yourself. In each case the session says why in its end report, and later plans of this task still name the run under `Same todolist:`. A run that re-plans writes nothing back; the run that continues it does.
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
| `<key>-reason.md`, `<key>-decision-<n>.md`, `<key>-remaining.md`, `remaining.md` | A rejection reason; a decision with its answer; a decision turn's remaining steps; the work left after a re-plan. |
| `…-last-reply.md`, `…-tree-before.json` | An attempt's last reply; the work tree before an editing turn. |
| `<key>-<n>-stop.json`, `-evidence.json`, `-judge-prompt.md`, `-judge.md` | Claude Code: a stop observation and the restart judge's records. |
| `direct-actions.jsonl`, `worktree.md` | The session's own changes outside a plan; a worktree this run owns. |

`node <skill dir>/scripts/delegation_plan.js audit --run <run dir>` checks a ledger afterwards: `OK audit …`, or `VIOLATION` lines and `FAILED <n> violation(s)`. Leave the input document alone during a run: Task lines are fixed at planning, but turns read the document by path.

**Worktrees.** The skill sets up none.

- One the session creates for a run is owned by it: created after approval and recorded in `worktree.md`. `<ws>`, worktrees you made and the run directory are never owned, so never deleted.
- An owned `delete-after-final` worktree is deleted only after `state=ended`, or when you explicitly discard the run, and only under a separate removal rule in the session's context. Otherwise the deletion stays pending, with its reasons (no such rule, uncommitted tracked changes, unconfirmed ownership). A run that stopped, waits or re-planned gets no cleanup.

## What it does not do

- **No rollback or checkpoint around `execute` turns.** Working-tree safety is your git hygiene.
- **No interruption inside a running step, and no resume.** A follow-up run is a new run.
- **No version pinning.** An edit to the installed skill reaches every running run and every waiting plan.

## Related docs

- `LIMITS.md`: what the code cannot see or enforce, and how each point is observed.
- `KNOWN_ISSUES.md`: issues left open on purpose, with workarounds.
- `WORKFLOW_SPEC_AUTHORING.md`: writing a workflow spec.
- `AUTHORING_CONTRACT.md`: the maintenance contract, for people who change the skill.
- `skills/orchestrator/SKILL.md` and `references/`: the execution spec the session follows.
