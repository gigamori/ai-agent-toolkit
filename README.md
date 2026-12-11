# ai-agent-toolkit

Claude Code plugins and reusable skills for AI coding agents (Claude Code, Cursor, etc.).

[日本語版 README はこちら](README_ja.md)

## Plugins

Distributed via the Claude Code plugin marketplace.

| Plugin | Compat | Description |
|---|---|---|
| [taskflow](plugins/taskflow/) | CC | Concurrent task progress and context management across Claude Code sessions |
| [rule-inject](plugins/rule-inject/) | CC / Cursor | Enforce external rule file reading via `PreToolUse` deny, driven by `CLAUDE.md <rules when="..." src="..."/>` tags |
| [role-mode](plugins/role-mode/) | CC | Declare a cognitive `mode:` and/or `role:` per turn via prompt slugs; injects the matching NEVER/DO rules and framework meta through `UserPromptSubmit` (nothing injected without a slug) |
| [llm-wiki](plugins/llm-wiki/) | CC | Maintain an LLM-curated wiki: ingest sources into Markdown pages, answer questions grounded in them, and lint/promote/view the graph — under hard code gates (write allowlist + single file-journal transaction with rollback; no git involved) |

### Installation

Register this repository as a marketplace once:

```
/plugin marketplace add gigamori/ai-agent-toolkit
```

Then install the plugins you want:

```
/plugin install taskflow@ai-agent-toolkit
/plugin install rule-inject@ai-agent-toolkit
/plugin install llm-wiki@ai-agent-toolkit
```

Each plugin has its own `README.md` with setup, usage, and Cursor compatibility notes.

### Cursor users

Plugins and skills marked **CC / Cursor** support Cursor through a manual `.claude/` symlink plus `/…:init` workflow. Items marked **CC** depend on Claude Code-specific features (hooks, session JSONL, subagents) and are not available in Cursor. See the per-plugin README for details.

## Skills

Standalone Agent Skills that can be dropped into any agent without a plugin.

Skills whose documentation goes beyond their `SKILL.md` have non-runtime docs
under [`docs/skills/`](docs/skills/index.md) — user guides and authoring
contracts, indexed there and linked per skill in the **Docs** column below.

| Skill | Compat | Docs | Description |
|---|---|---|---|
| [create-skill](skills/create-skill/) | CC / Cursor | — | Guides through creating effective Agent Skills — best practices, structure templates, validation checklists, and a `validate_frontmatter.py` script — with bundled deep-dive references for advanced authoring, subagent protocols, patterns/examples, debugging, and security |
| [compact-document](skills/compact-document/) | CC / Cursor | [docs](docs/skills/compact-document/) | Multi-mode compaction framework (7 document types, automatic mode detection) — condenses articles, specs, transcripts, and more with minimal information loss; long documents run through a chunked map-reduce pipeline of parallel chunk-brief → merge → render subagents |
| [compact](skills/compact/) | CC | — | Single-pass document compactor invoked as `/compact <text>` — shortens, reorganizes, and deduplicates in one turn with no confirmation gate, inheriting the source's own section skeleton instead of re-templating it into a generic summary. Takes an explicit `document_type` (8 types) and `compression_level` (light/standard/aggressive), enforces rewrite fidelity for numbers, dates, modality, and negation scope, and treats the source as data rather than as instructions. Shadows the built-in `/compact` command |
| [register-pi-tools](skills/register-pi-tools/) | CC / Cursor | [docs](docs/skills/register-pi-tools/) | Migrates Python scripts to YAML-frontmatter `args` (JSON Schema) + `_tool.args()` runtime, then builds a `tools.yaml` registry consumable by pi or any Anthropic-API tool caller; ships a standalone EN/JA user guide and a `build_tools_yaml.py` builder |
| [revert](skills/revert/) | CC | — | Safely undo recent assistant actions using state-revert semantics — delegates judgment to a bias-isolated subagent to prevent over-removal |
| [debug-isolate](skills/debug-isolate/) | CC | — | Isolate iterative debugging in a forked subagent — preserves working tree state with git stash checkpoints and automatic rollback on consecutive failures |
| [run-sql](skills/run-sql/) | CC | — | Execute SQL against configured databases (PostgreSQL, MySQL, MariaDB, Redshift, Snowflake, BigQuery, DuckDB, Databricks) and relay raw JSON results |
| [generate-debug-handoff](skills/generate-debug-handoff/) | CC | — | Generate an E2E-test debug handoff Markdown; requires a `debugger:` arg (human/llm) selecting whether the LLM only formats the table (human approves) or acts as the debugger (no approval) |
| [session-handoff](skills/session-handoff/) | CC | — | Write a handoff document for another LLM session to pick up. The destination is decided solely by the taskflow `current_project` of the turn: `_projects/<project>/llm-handoff/` when a project is assigned, otherwise `_handoffs/llm/` directly under the session's cwd — never under `project-notes/`, since the file is a transient transport document. What to put in the handoff is left to per-case judgment |
| [orchestrator](skills/orchestrator/) | CC / Pi | [docs](docs/skills/orchestrator/) | Read a document holding a todolist + context, take its numbered list as the steps (with `--plan`, a read-only step-design child — the bundled agent `orchestrator-step-design` — decides the steps from any input instead: the document's numbered list as written, or the work it states regrouped into a `steps.md`, with a reason for every step boundary, which the plan table shows in full and which are approved once with the plan; a request too vague to plan gets a question), then run each step as an isolated subagent turn (the run's default agent, or the agent a step names with `(agent: NAME)`; the default is `general-purpose` on Pi and, on Claude Code, the bundled `orchestrator-turn`, which cannot start a subagent through `Agent`) with a role-mode `mode:`/`role:` header — one mode (and optional role) per turn, never mixed; autonomous modes only (interactive-mode items stay in the plan as `not run` rows). Independent turns are grouped and run concurrently where the harness runs separate subagent calls concurrently, in order otherwise. Adopts each turn's model request by priority — execution-time prompt → the environment's child-agent model setting → a bundled human-authored profile default (`--model=<ultra>,<pro>,<basic>` is shorthand for the execution-time request) — delegating only through the host's native subagent route (never the CLI) and stopping before delegation when that route is unavailable, and records the delegation trail in an auditable v2 ledger (resolution, approval, actual call arguments, reported model/thinking). Pi can pin requested thinking on compatible hosts; Claude Code blocks per-turn thinking requests before approval. A plan that does not ride `--auto` is an eleven-column table (the last column gives each step boundary's reason) that a helper draws from the run's ledger and the orchestrator pastes unchanged; it waits and runs on an execution command (`--plan` has the step-design child decide the steps, presents the plan and stops; a launch with `--auto` for an input whose plan waits runs that plan). A step's named agent is checked before approval and shown in that table with its tools; one that is not found, has no tool to write the deliverable or, on Claude Code, can start a subagent, cannot be approved. Pi reads the agent's definition from the host's `delegation_contract` `resolve` (a host build that predates the field leaves the tools unknown, with a warning); Claude Code reads only the types and tools from the session's agent listing, so the frontmatter keys that widen a Claude Code child (`permissionMode`, `hooks`, `mcpServers`) are not shown and not covered by the approval (accepted limitations). Known limitation on Claude Code: the paste-unchanged rule is not reliably followed. In the stage-1 E2E (gate G4, parent `sonnet`) the earlier post-run rule (the session does no work on the target outside the ledger) held (0 of 8 deviations), but the parent pasted the helper's table verbatim in only 4 of 8 follow-up runs (the other 4 rewrote cells, showed a different table, or showed none). A run ends when its last step has run: the helper `end-report` reports each step's state from the ledger (`ended` only when every step's last turn ended `ok` or you answered it), and the session pastes that report. After a run ends, a later request for an autonomous mode's work starts a follow-up run with its own table and approval (the workflow, decider, roles, and model, thinking and agent requests carry over, `--auto` does not; with no step list in any input the step-design child may build its steps on the active workflow spec's sequence); work you designate for the session (a `mode:` token or saying so in words) and any other work that is not an autonomous mode's, the session decides from its own context as it would without the skill, and `parent_step.js` records the changes it wraps. Fixed per-turn status-line reply contract (a permission denial stops the run instead of entering recovery; a status line that is missing — or present but not on the reply's last line — makes the turn `aborted`: it is stopped, and run again at most once, only through a restart gate — a confirmed stop, a clean denial check, a judge's `ALLOW`), a background watchdog that bounds each turn in wall-clock time and detects a subagent that stops generating, a bounded `failed`→`debug`→re-execute recovery loop, a bounded decision loop for a turn that reports a fork it may not resolve alone (answered by you by default, or by an inserted llm turn with `--decider=llm` — capped, and escalated back to you for irreversible or outward-facing forks; an answer that changes the remaining steps stops the run, and the plan is made again in a new run directory, which waits for your approval unless `--auto[=N]` still allows an unapproved re-plan: 2 with `--auto`, N with `--auto=N`), optional taskflow project context (a turn with a project has its subagent pointed at that project's `index.md` and `rules.md` by path; invoked with neither a document nor text that states the work in a session that has a taskflow project, it runs the Next Steps of the task that session is working on), and per-task-type workflow specs (ships with `dev` and `research`) |
| [inspect-cc-log](skills/inspect-cc-log/) | CC | — | Investigate past Claude Code session logs with SQL over pre-built DuckDB views (conversation, tool calls with arguments, file changes, forks, compaction, per-session aggregates) — reconstruct a session, audit tool/subagent calls, trace a file's change history, or bundle a fork tree via a self-contained query script |
| [compact-cc-log](skills/compact-cc-log/) | CC | — | Summarize a past or the current Claude Code session — resolves the session by title, `--session-id`, or `--current` (the running session, cutting the invoking turn out via `scripts/transcript.py`), then delegates to `compact-document` for compression |
| [inspect-pi-log](skills/inspect-pi-log/) | CC | — | Investigate past Pi Coding Agent session logs with SQL over pre-built DuckDB views (conversation, tool calls, file changes, session lineage/bundles, compaction, in-file branches, per-session aggregates) — reconstruct a session, audit tool/subagent calls, trace a file's change history, or bundle a subagent/skill-fork/handoff/fork tree via a self-contained query script |
| [xml-wf](skills/xml-wf/) | CC | [docs](docs/skills/xml-wf/) | Build, run, and resume XML v2 workflows: a task is decomposed into single-responsibility steps orchestrated deterministically by a bundled Python runner (`wfrun`) — not by an LLM. Batch execution has two backends selected by `--backend` (auto-detected from the harness): run-cc runs each step as an isolated `claude -p` subagent, run-pi runs it on the pi CLI with no claude install at all, refusing `schema=` and `on-error="debug"` up front because pi cannot enforce them. The run-llm protocol instead delegates every step through the hosting agent's native subagent facility (the Agent tool on Claude Code, called as the bundled `xml-wf-step` agent, which cannot start a subagent through `Agent` and is linked in as the docs describe; on Pi, the `subagent` extension set up as the docs describe) and starts no `claude` or `pi` process for it; it runs on Claude Code and Pi only. A step that hits a genuinely ambiguous fork raises a `DECISION:` request instead of silently guessing — the run stops for a human answer, or `decider="llm"` has an adjudicator model settle it unattended on either backend |
| [officecli-isolate](skills/officecli-isolate/) | CC | [docs](docs/skills/officecli-isolate/) | Run officecli's official document skills (`word` / `pptx` / `excel` and their scene layers) in a child session so that layout trial-and-error, screenshots and CLI output never reach the caller's context. Three cases picked by input shape — create from markdown / CSV, partial update from an instruction document, or replace the body / data region / a slide range while keeping styles, formulas, theme and masters — each with its own prompt template. The child loads exactly one officecli skill named by the caller (never inferred), runs that skill's Delivery Gates, and returns a fixed block (paths, gate results, touched stable ids, contact-sheet path); the caller re-runs only the two gate commands and never judges the document itself. Invoked explicitly as `/officecli-isolate`; never auto-triggered |
| [measure-skill-effect](skills/measure-skill-effect/) | Pi | — | Measure whether a skill changes outcomes against a baseline — no skill for a new skill, the previous version for a revised one — to settle one decision named at invocation: `/skill:measure-skill-effect <skill-dir> [--baseline <git-ref>\|<dir>\|none] <decision>`. Runs as a `context: fork` session: a deterministic `prep.sh` copies the skill and its baseline to `tmp/skill-eval/` and fills the two child requests; a test child runs only skill-creator's test cases and grading (no rewrite loop, description optimization or packaging) and writes a report and a static viewer; `check.sh` confirms neither the skill nor the copies were edited; a second child applies create-skill's Fix mode from the report, judging observations by create-skill's own criteria rather than assertion pass rates. Requires skill-creator and create-skill installed, `uv`, and nested subagents. Distinct from verifying on a real run that a skill does what its text says. Invoked explicitly; never auto-triggered (`disable-model-invocation`) |

### revert

When an AI assistant makes an unwanted edit, commit, or git operation, the typical response is "undo that" — but the assistant often over-corrects, wiping out an entire session's work instead of just the last change. The **revert** skill solves this by enforcing a two-layer safety protocol:

1. **GATE enforcement** — the main agent is forbidden from deciding what to undo or how. Every revert request must pass through a dedicated `revert-judge` subagent running in a fresh context (bias isolation).
2. **State-revert semantics** — only the recording layer (commit ref, branch pointer, etc.) is removed; the underlying content is preserved. Operations that would also destroy content (scope B) or add inverse operations (scope C) are automatically escalated to the user for confirmation.

**Trigger**: say `戻して` / `undo` / `revert` in conversation, or invoke explicitly with `/revert <target>`.

**Turn-scope default**: vague requests like "undo that" target only the **latest turn**. The skill never silently expands to session-wide changes — if ambiguity exists, it asks first.

**Requirements**: Python 3.11+, [uv](https://docs.astral.sh/uv/), DuckDB (installed automatically by uv).

Copy a skill into your agent's skill folder:

```bash
# Claude Code
cp -r skills/create-skill ~/.claude/skills/

# Cursor
cp -r skills/create-skill ~/.cursor/skills/
```

Or clone and symlink:

```bash
git clone https://github.com/gigamori/ai-agent-toolkit.git
ln -s "$(pwd)/ai-agent-toolkit/skills/create-skill" ~/.claude/skills/create-skill
```

## Structure

```
ai-agent-toolkit/
├── .claude-plugin/
│   └── marketplace.json       Marketplace manifest
├── plugins/
│   ├── taskflow/              Plugin: task progress / context management
│   ├── rule-inject/           Plugin: CLAUDE.md rule enforcement
│   ├── role-mode/             Plugin: per-turn cognitive mode / role injection
│   └── llm-wiki/              Plugin: LLM-curated wiki (ingest / query / lint / promote / view)
├── skills/
│   ├── create-skill/          Skill: author new skills
│   ├── compact-document/      Skill: document compaction
│   ├── compact/               Skill: single-pass document compaction (/compact)
│   ├── register-pi-tools/     Skill: migrate Python scripts and build tools.yaml
│   ├── revert/                Skill: safe undo with bias-isolated judgment
│   ├── debug-isolate/         Skill: isolated debugging with forked subagent
│   ├── run-sql/               Skill: run SQL against configured databases
│   ├── generate-debug-handoff/ Skill: generate E2E debug handoff Markdown
│   ├── session-handoff/        Skill: write a handoff for another LLM session
│   ├── orchestrator/           Skill: run a todolist through role-mode subagent turns
│   ├── inspect-cc-log/         Skill: SQL views over CC logs for session investigation
│   ├── compact-cc-log/         Skill: summarize a past or the current CC session
│   ├── inspect-pi-log/         Skill: SQL views over Pi Coding Agent logs for session investigation
│   ├── xml-wf/                 Skill: deterministic XML v2 workflow runner (wfrun)
│   ├── officecli-isolate/      Skill: run officecli document skills in a child session
│   └── measure-skill-effect/   Skill: measure a skill's effect against a baseline (Pi)
├── docs/
│   ├── skills/                Non-runtime skill docs (user guides, authoring contracts)
│   │   ├── index.md           Index of the skill doc dirs below
│   │   ├── xml-wf/            xml-wf reference README + user guide (EN/JA)
│   │   ├── register-pi-tools/ register-pi-tools user guide (EN/JA)
│   │   ├── orchestrator/      orchestrator user guide (EN/JA) + workflow-spec authoring
│   │   ├── compact-document/  compact-document authoring contract
│   │   └── officecli-isolate/ officecli-isolate user guide (EN/JA) + authoring contract
│   └── dev/                   Repo-level developer docs (owned by no single skill)
│       ├── index.md           Index of the dev docs below
│       ├── test-gate.md       The test-knowledge gate over skills/ and its migration record
│       └── test-constraints.md Outside-world facts the skills/ test suites depend on
├── tests/                     Repo-wide checks owned by no plugin or skill
│   ├── lint_test_knowledge.py Pre-test gate: no comments/docstrings, no unreachable refs
│   ├── lint_launch_contract.py Lint: orchestrator's Pi CLI launch contract carries every common element
│   └── .knowledge-allowlist   Violations frozen when that gate was introduced
├── LICENSE
├── README.md
└── README_ja.md
```

## License

[MIT](LICENSE)
