---
name: wiki-lint
description: Lint the active LLM wiki — deterministic graph/index checks plus a transcript-only type-specific lint (v1), reported as a prioritized "next questions" list. Read-only; never writes. Usage `/wiki-lint [--root <path>]`.
disable-model-invocation: true
allowed-tools: Bash(uv run *), Agent, Read, Write
---

# /wiki-lint

Arguments: `$ARGUMENTS` (an optional `--root <path>` override).

Explicit, read-only lint of the active wiki.

## Resolve the wiki root (multi-scope; do NOT hardcode the CWD)

The wiki root is **resolved**, not assumed to be the CWD. Resolve it via
`wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit
`--root <path>` from `$ARGUMENTS` as the top override (Q4). Parse `--root <path>`
out of `$ARGUMENTS` first; pass it as `prompt_root`, else pass nothing:

Also capture the running session's own id as `SID` via the `${CLAUDE_SESSION_ID}`
skill-template substitution (the harness replaces this placeholder with the literal
session id before you see this text — it is NOT an OS env var) and thread it as `--sid`
so the resolver's session-aware pj fast-path (`_projects/_state/<sid>.json` read first,
D6) fires instead of degrading to a mtime-latest scan that can cross-talk between
concurrent sessions on different projects:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki resolve-root --sid "${CLAUDE_SESSION_ID}"
```

Add `--root <path>` to the command when the user passed one. Each command runs in a
fresh shell, so no variable carries over to the next one: in the commands below,
`$WIKI_ROOT` stands for the root printed on line 1, `$WIKI_SCOPE` for the scope on
line 2, and `$SID` for this session's id (`${CLAUDE_SESSION_ID}`). Write those values
into each command.

The `resolve-root` verb prints ONE VALUE PER LINE — `<root>` on line 1, `<scope>` on
line 2. The old tab-separated form was removed 2026-08-07; do NOT
split on a tab. If it exits non-zero
(`NO-WIKI`), no wiki resolved — report that this skill requires an active wiki
(pass `--root <path>` or run from a wiki root) and STOP. **Before acting, show
the user the resolved root and scope** (`active wiki: <root> (scope: ...)`).

You own the deterministic verbs; the read-only `wiki-lint` subagent (declared in
`agents/`, no Write/Edit/Bash tool) owns the interpretation. Lint NEVER writes
(05-plan §3.5), so there is **no resolved-value declaration** — there is no write
to precede (05-plan §3.5; D5 applies only to writes). Both verbs below are
read-only against the wiki.

## Step 1 — Run the deterministic checks (the `lint` verb) and capture the output

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki lint "$WIKI_ROOT"
```

Capture the verb's stdout **verbatim** as `$LINT_OUTPUT` (`missing-crossrefs:`,
`orphans:`, `integrity-ok:`, `index-missing:` / `index-stale:`, `tier-mismatch:`).

## Step 2 — Dispatch the read-only lint subagent

Invoke the Agent tool with `subagent_type: llm-wiki:wiki-lint` (the `llm-wiki:`
namespace is REQUIRED — a bare `wiki-lint` can shadow-resolve to an incompatible
user-level agent), passing the resolved
`WIKI_ROOT` and the full `$LINT_OUTPUT` verbatim as its input. Run it in the foreground
(`run_in_background` false) and wait for its reply: a subagent left to finish in the
background ends this turn, and Step 3 would then start in a later turn, where this
skill's `allowed-tools` no longer apply. The subagent
interprets the findings, isolates the transcript decision-floor candidates, and
returns its "next questions" report containing a `---CANDIDATES---` block (a JSON
array of `{"span": ..., "speaker": ...}` pairs between two `---CANDIDATES---`
marker lines).

## Step 3 — Run the deterministic decision floor (the `floor-check` verb)

Extract the JSON array between the `---CANDIDATES---` marker lines of the
subagent's response. If the block is absent or the array is `[]`, skip this step.
Otherwise get a file path for it from the verb:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki floor-check --new-candidates-file
```

It prints one absolute path, outside the wiki root; below, `$CANDIDATES_FILE` stands
for that path. Write the array to it with the Write tool, using the path exactly as
printed — never a path you build yourself — then run:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki floor-check --candidates-file "$CANDIDATES_FILE"
```

The verb runs the deterministic `transcript_floor.check_decision_claim` per
candidate and prints `FLOOR-VIOLATION <gate> :: <span>` for every non-admissible
span (exit 0 with empty output = no violations). It deletes the file once it has read
it, so a retry starts again from `--new-candidates-file`. A non-zero exit means the
check did not run; it is not "no violations".

## Step 4 — Relay the report

Relay the subagent's "next questions" report to the user verbatim, appending any
`FLOOR-VIOLATION` lines from Step 3 under a `Floor-check violations:` heading. If
floor-check exited non-zero, put `floor-check failed: <its stderr line>` under that
heading instead. If
the report or the floor-check flags missing cross-refs, orphans, integrity drift,
or transcript decision-floor violations, surface those at
the top.
