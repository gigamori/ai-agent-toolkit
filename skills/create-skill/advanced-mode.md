# Advanced Mode: Claude Code Extensions

Reference guide for creating skills that leverage Claude Code-specific features
beyond the [Agent Skills](https://agentskills.io/specification) open standard.

Official documentation:
- [Skills](https://code.claude.com/docs/ja/skills)
- [Sub-agents](https://code.claude.com/docs/ja/sub-agents)

## Extended Frontmatter Fields

Standard mode covers `name`, `description`, `license`, `compatibility`, `metadata`,
`allowed-tools`. In advanced mode, `name` becomes optional (defaults to directory name)
and `description` becomes recommended rather than required (falls back to the first
non-empty line of the markdown body). Advanced mode adds:

| Field | Purpose |
|-------|---------|
| `when_to_use` | Additional trigger context appended to description; shares its listing cap (see § Skill Listing and Invocation Control) |
| `argument-hint` | Autocomplete hint shown during `/` completion (e.g., `[issue-number]`) |
| `arguments` | Named positional arguments for `$name` substitution |
| `disable-model-invocation` | `true` = user-only invocation via `/name` (see § Skill Listing and Invocation Control) |
| `user-invocable` | `false` = hide from `/` menu, Claude-only background knowledge |
| `context` | `fork` = run in isolated subagent context |
| `agent` | Subagent type when `context: fork` (`Explore`, `Plan`, custom name) |
| `background` | With `context: fork`: `false` = wait for the fork's result (see § Isolated Execution) |
| `model` | Model (`sonnet`, `opus`, `haiku`, full model ID, `inherit`) for the turn when the user runs the skill with `/name`; when Claude invokes it, the session keeps its model. With `context: fork`: the forked subagent's model |
| `effort` | Effort level (`low`, `medium`, `high`, `xhigh`, `max`) for the rest of the current turn; does not override the `CLAUDE_CODE_EFFORT_LEVEL` env var. With `context: fork`: the forked subagent's effort |
| `paths` | Glob patterns limiting when skill auto-activates, relative to the primary working directory (Claude's current directory in some cases, e.g. work inside a subagent) |
| `disallowed-tools` | Tools removed from the skill's available pool (see § Tool Grants for how long) |
| `hooks` | Hooks registered when the skill is invoked (see § Hooks in Skills) |
| `shell` | Shell for inline commands: `bash` (default) or `powershell`; defaults to `powershell` on Windows without Git Bash |

### Frontmatter Failure Modes

- An unrecognized field is ignored without an error, so a misspelled field silently
  does nothing.
- If the YAML doesn't parse, the skill loads with no fields set: `/name` still works,
  but Claude can't match the description. `claude plugin validate .claude/skills`
  reports such files; `/status` lists broken skill files.

## Skill Listing and Invocation Control

Claude decides whether to invoke a skill from a listing of skill names and
descriptions kept in context:

- Each entry's `description` plus `when_to_use` is truncated at 1,536 characters, so
  put the key use case first.
- The whole listing is capped at 1% of the model's context window. When it overflows,
  descriptions of the least-invoked skills are dropped first; names always stay.
  `/skill-doctor` reports each skill's context cost and which skills go unused.

Who can invoke a skill:

- `disable-model-invocation: true` also removes the description from Claude's context.
  If Claude tries to invoke the skill while the user's message doesn't contain `/name`
  as a separate word, Claude Code blocks the call.
- `user-invocable: false` hides the skill from the `/` menu but does not stop Claude
  from invoking it through the Skill tool.
- To control invocation without editing the skill file, use permission rules —
  `Skill(name)` for an exact match, `Skill(name *)` for a prefix with any arguments —
  or the `skillOverrides` setting, which sets a skill to `on`, `name-only`,
  `user-invocable-only`, or `off`.

### Discovery and Naming

- Project skills load from `.claude/skills/` in the starting directory and every parent
  up to the repository root. A `.claude/skills/` below the starting directory loads the
  first time Claude reads or edits a file there.
- A directory added with `--add-dir` or `/add-dir` contributes its `.claude/skills/`.
- On a name collision, enterprise beats personal and personal beats project, and a
  skill beats a `.claude/commands/` file. A skill replaces a built-in command of the
  same name, but not that command's aliases.
- A `.claude/commands/*.md` file is the older form of a skill and accepts the same
  frontmatter except `name` and `paths`. Prefer a skill directory for new work, since
  it can bundle supporting files.

## Tool Grants

In Claude Code, `allowed-tools` pre-approves tools; it does not restrict them.

- Listed tools run without a permission prompt once the skill is invoked; unlisted
  tools stay available under the normal permission settings.
- In the main conversation, the grant lasts until the user sends a message after the
  invoking turn ends. Session-wide approval belongs in permission settings.
- `${CLAUDE_SKILL_DIR}` and `${CLAUDE_PROJECT_DIR}` are substituted in `allowed-tools`
  Bash rules as well as in the body, so the same path in both lets a bundled script run
  without a prompt:

  ```yaml
  ---
  allowed-tools: "Bash(\"${CLAUDE_SKILL_DIR}/scripts/render.sh\" *)"
  ---

  Run `"${CLAUDE_SKILL_DIR}/scripts/render.sh" <csv-file>` to render the chart.
  ```

`disallowed-tools` removes tools from the available pool for the same duration.

## String Substitutions

| Variable | Description |
|----------|-------------|
| `$ARGUMENTS` | All arguments passed when invoking the skill |
| `$ARGUMENTS[N]` / `$N` | Positional argument by 0-based index |
| `$name` | Named argument declared in `arguments` frontmatter list |
| `${CLAUDE_SESSION_ID}` | Current session ID |
| `${CLAUDE_EFFORT}` | Current effort level |
| `${CLAUDE_SKILL_DIR}` | Directory containing the skill's SKILL.md |
| `${CLAUDE_PROJECT_DIR}` | Project root directory |
| `${CLAUDE_PLUGIN_ROOT}` | Plugin's installation directory (plugin skills only) |
| `${CLAUDE_PLUGIN_DATA}` | Plugin's persistent data directory, kept across plugin updates (plugin skills only) |

- If no placeholder in the content receives the arguments, Claude Code appends them as
  `ARGUMENTS: <value>`.
- An indexed placeholder with no corresponding argument stays as literal text; a named
  placeholder with no argument expands to an empty string.
- Escape a literal `$` before a digit, `ARGUMENTS`, or a declared argument name with a
  backslash: `\$1`.
- Argument values are inserted as literal text: a `$1` inside a value is not expanded
  again.

## Dynamic Context Injection

Shell commands executed before content reaches Claude. Output replaces the placeholder.

**Inline form:** `` !`git diff HEAD` ``

**Block form:**
````markdown
```!
node --version
npm --version
git status --short
```
````

Use for: injecting live data (diffs, env info, query results) into the skill prompt
without Claude needing a tool call.

Works in `context: fork` as well as inline: the shell runs at render time and the
output is placed into the fork's prompt.

Constraints:
- `!` must appear at line start or after whitespace to be recognized
- Substitution runs once; output is not re-scanned for further placeholders
- Disable with `"disableSkillShellExecution": true` in settings

How the commands run:
- Through the Bash or PowerShell tool, chosen by `shell`; `shell: bash` on Windows
  without Git Bash fails the invocation before any command runs.
- In the session's current working directory, which moves when Claude runs `cd` —
  reference bundled files via `${CLAUDE_SKILL_DIR}` or `${CLAUDE_PROJECT_DIR}`.

Failures and permissions:
- One failed command aborts the whole invocation, and Claude never sees the skill
  content. Exit code 1 from search and comparison commands counts as a normal result;
  append `|| true` to any other command that may exit non-zero.
- Injected commands never prompt. Outside auto mode, a command the permission rules
  don't allow aborts the invocation; pre-approve it in `allowed-tools`
  (see § Tool Grants).
- `PreToolUse` hooks don't fire for injected commands.

## Context Management

### Inline Execution (default)

Skill content is added to the current conversation. Content persists for the
session and counts against context budget. On auto-compaction, Claude Code
retains the first 5,000 tokens of each invoked skill (up to 25,000 tokens
total across all skills; oldest skills may be dropped). Use for reference
knowledge, guidelines, and lightweight tasks.

Claude Code does not re-read the skill file on later turns, so write guidance meant to
hold throughout a task as a standing instruction ("run the tests after every edit",
not "run the tests"). Because compaction keeps only the first 5,000 tokens of each
skill, keep inline skills under that size and put the most important instructions
near the top.

### Isolated Execution (`context: fork`)

The skill body runs as the prompt of an isolated subagent with its own context
window. It does not inherit the parent conversation history — the skill body
(plus substituted arguments and injected dynamic context) is the only task
context the subagent receives. The fork's own work (drafts, tool output) does
not return to the parent; only the final summary does.

The fork runs in the background by default: the parent conversation keeps
going and the result arrives in a later turn. Set `background: false` to wait for it
in the invoking turn; Claude Code always waits with `-p`, the Agent SDK, and the
VS Code chat panel. A backgrounded fork gets the narrower tool set of background
subagents — set `background: false` if the skill's steps need a tool outside it —
and its file edits fall outside checkpoints, so `/rewind` doesn't restore them.

```yaml
---
context: fork
agent: Explore
---
```

The `agent` field selects the execution environment:

| Agent | Tools | Model | CLAUDE.md, git status |
|-------|-------|-------|-----------------------|
| `Explore` | No Edit / Write / NotebookEdit (Bash available) | Inherited | Not loaded |
| `Plan` | No Edit / Write / NotebookEdit (Bash available) | Inherited | Not loaded |
| `general-purpose` (default) | All | Inherited | Loaded |
| Custom name | Per definition | Per definition | Loaded (`omitClaudeMd: true` skips CLAUDE.md) |

A fork with `agent: Explore` or `Plan` therefore starts without the project's
CLAUDE.md / AGENTS.md rules; put everything the task needs in SKILL.md.

Custom agents match `.claude/agents/<name>.md` definitions.

### Passing Context to a Fork

`context: fork` never inherits conversation history. To supply context, use:

- `$ARGUMENTS` / `$N` / `$name` substitution (declared in `arguments`)
- Dynamic injection `` !`command` ``
- A serialized handoff document for cross-session transfer

Only typed arguments and a handoff document can convey the actual discussion;
dynamic injection conveys command/environment output, not the conversation.

If a forked execution must see the conversation, do NOT use `context: fork`
(it never inherits history). Instead keep the skill inline and have its body
delegate generation to the Agent tool with `subagent_type:"fork"`: that fork
inherits the full conversation and the inline skill body. Delegation to
`subagent_type:"fork"` can silently return a contextless general-purpose result
with no error — validate the returned result; do not assume inheritance succeeded.

Preconditions and limits of `subagent_type:"fork"`:
- Fork mode must be on. It is on by default; `CLAUDE_CODE_FORK_SUBAGENT=0` or a deny
  rule `Agent(fork)` turns it off.
- A fork can't spawn further forks.
- The Agent call's `model` and `effort` are ignored for a fork; it runs on the
  parent's model and effort.

### Choosing Inline vs Fork

| Scenario | Recommended |
|----------|-------------|
| Guidelines, conventions, style rules | Inline |
| Self-contained research or analysis | `context: fork` + `Explore` |
| Code generation with full tool access | `context: fork` + `general-purpose` |
| Tasks generating large output (keeps main context clean) | `context: fork` |
| Tasks needing restricted tools | `context: fork` + custom agent / `disallowed-tools` |
| Side-effect actions (deploy, send) | Inline + `disable-model-invocation: true` |

### Model Selection

The `model` field (and a custom `agent`'s model) sets the capability tier a forked
skill runs at; the skill's `model` takes precedence over the agent definition's.
Match it to how much instruction-adherence the body demands.

- **Avoid primitive / small models for procedural bodies.** A body that says "always
  run this command and branch only on its output, never judge the input" needs a
  model that follows imperatives literally. A primitive model (e.g. `haiku`) may
  short-circuit — refusing to execute for inputs it pattern-matches as implausible
  or placeholder, and returning an empty/error result *without running anything*,
  even ignoring an explicit "run this first" step. **Default to `sonnet` or stronger
  for such skills**; reserve the smallest tier for trivial, judgment-free text shaping.
- **Symptom vs. cause.** If a forked skill returns "no input" / empty-sentinel for a
  valid request, confirm argument delivery before blaming the model: add a temporary
  `echo "[$ARGUMENTS]"` line. If the value is present yet the command never ran, the
  cause is the model skipping execution — raise the tier.
- **Porting a `model: fast` subagent?** `fast` denotes a *capable* fast tier, not the
  smallest model, and is not a valid skill `model` value. Substitute `sonnet` or
  `inherit` — not `haiku`.
- **Iteration note.** Claude Code watches skill directories (except in bare mode), so
  added, edited, and removed skills — body and frontmatter, including `model` — take
  effect within the session from the next invocation. If a new skill doesn't appear,
  run `/reload-skills`.

## Hooks in Skills

Skills can define hooks in frontmatter. They register when the skill is invoked — not
before — and stay registered until the session ends or the conversation is left with
`/clear` or `/resume`. `once: true` on a hook removes it after its first successful
run (`once` is honored only in skill frontmatter):

```yaml
---
hooks:
  PreToolUse:
    - matcher: "Bash"
      hooks:
        - type: command
          command: "./scripts/validate.sh"
  PostToolUse:
    - matcher: "Edit|Write"
      hooks:
        - type: command
          command: "./scripts/lint.sh"
---
```

Use for: input validation, output post-processing, conditional guards on tool use.

Hooks (and schema/tool-call validation generally) are the actual enforcement
point for anything that must be certain rather than merely likely — a wording
requirement like "quote X or stop" only raises observability, it doesn't block
a plausible-looking wrong answer. See `instruction-writing-tips.md` §
Checkable-ization for the distinction. Because a skill's hooks register only once
the skill has been invoked, a rule that must hold whether or not the skill runs
belongs in a settings-file or plugin hook.

Hooks defined in skill frontmatter do not fire for tool calls made inside a
`context: fork` subagent (observed behavior, not explicitly documented — verify on
your Claude Code version).

## SubAgent Integration

A skill can involve subagents in four ways:

| Route | Skill-side declaration | What the subagent sees |
|-------|------------------------|------------------------|
| Skill runs *as* a subagent | `context: fork` (+ `agent`) | Skill body + arguments + dynamic injection, plus the agent's system prompt and — except for Explore/Plan — CLAUDE.md and a git status snapshot (no conversation history) |
| Skill body *delegates* to a non-fork agent | A delegation prompt in the body (`subagent-protocol.md` pattern) | That delegation prompt only (no conversation history) |
| Inline skill *delegates* to a fork | Agent tool call with `subagent_type:"fork"` in the body | Full conversation history + the inline-injected skill body |
| Custom subagent *preloads* the skill | Agent-side `skills:` field | Full skill body injected into the agent's context |

### Relationship to SubAgent Delegation Protocol

create-skill's `subagent-protocol.md` defines a custom delegation pattern
(role/rules/context/task/constraints sections with runtime variables) that authors apply
when filling in each prompt.md — it is not copied into the generated skill.
This works on any agent platform.

Claude Code's native `context: fork` provides platform-level isolation without
the custom protocol. Choose based on:

| Criterion | Custom protocol (`subagent-protocol.md`) | Native fork (`context: fork`) |
|-----------|-------------------------------------------|-------------------------------|
| Portability | Any agent platform | Claude Code only |
| Setup | Structured prompt templates per task type | Single `context: fork` field |
| Multi-task workflows | Yes (parallel task types + integration) | Manual orchestration |
| Platform features | Limited | Hooks, MCP, effort |

Both can coexist in a single skill.

### Preloading Skills into SubAgents

Custom subagent definitions (`.claude/agents/`) can preload skill content
at startup via the `skills` field:

```yaml
---
name: api-developer
description: Implement API endpoints following team conventions
skills:
  - api-conventions
  - error-handling-patterns
---
```

Full skill content is injected into the subagent's context, for up to the first 32
distinct names in the list. The list controls preloading, not access: the subagent
can still invoke other skills through the Skill tool unless `Skill` is left out of
its `tools` or listed in `disallowedTools`. Skills with
`disable-model-invocation: true` cannot be preloaded.

Use `context: fork` when the task is defined by the skill. Use a subagent with
`skills` when the subagent has its own workflow and skills provide supplementary
knowledge.

## Testing a Skill in Claude Code

- Run a few realistic prompts in a fresh session with the skill available, and again
  with it set to `"off"` in `skillOverrides`, then compare. Leftover authoring context
  masks gaps in the written instructions.
- `skillOverrides` doesn't cover plugin skills. For a skill shipped in a plugin,
  `claude plugin eval` runs each case with and without the plugin, and a
  `tool_used: Skill` grader measures how often the skill is invoked.
