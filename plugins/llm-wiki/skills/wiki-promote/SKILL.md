---
name: wiki-promote
description: Promote a derived synthesis page to source tier (wiki/derived/X.md → wiki/X.md) — a code-driven move + inbound link-rewrite, gated on explicit human approval and a contamination check. Usage `/wiki-promote <wiki/derived/X.md> [--root <path>]`.
disable-model-invocation: true
allowed-tools: Bash(uv run *), Read, AskUserQuestion
---

# /wiki-promote

Arguments: `$ARGUMENTS` (a single `wiki/derived/X.md` path, plus an optional
`--root <path>` override).

## Resolve the wiki root (multi-scope; do NOT hardcode the CWD)

The wiki root is **resolved**, not assumed to be the CWD. Resolve it via
`wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit
`--root <path>` from `$ARGUMENTS` as the top override (Q4). Parse `--root <path>`
out of `$ARGUMENTS` first (separate from the `wiki/derived/X.md` path argument);
pass it as `prompt_root`, else pass nothing:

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
split on a tab. If it exits non-zero (`NO-WIKI`), no wiki resolved — report that this
skill requires an active wiki (pass `--root <path>` or run from a wiki root)
and STOP. **Before acting, show the user the resolved root and scope** (`active
wiki: <root> (scope: ...)`). The remaining steps use this resolved `$WIKI_ROOT`
(a `.llmwiki` marker is enforced by `marker.detect` in Step 1).

## THE ONE UN-DROPPABLE INVARIANT (read first; highest salience)

> **derived→source promotion happens ONLY via `promote.promote` (move, not copy;
> code-driven link-rewrite) AFTER explicit human approval, and a contaminated
> derived page is never promoted.** (05-plan §4.5; design D15/D20; gitless-journal-transaction.md.) You do NOT
> hand-edit pages to simulate the move — the code does the move, the
> provenance-flip, and the inbound link-rewrite.

This is the only sanctioned cross-namespace (derived→source) transition. No
`promote.promote` call may run before the human approves.

## Step 1 — Resolve config and DECLARE (D5; 05-plan §4.5)

Promote is write-bearing, so emit the one-line resolved-value declaration BEFORE
the move:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki declare "$WIKI_ROOT"
```

The `declare` verb detects the marker, resolves every config axis, and prints the
one-line resolved-value declaration `[wiki] write_mode = <value> (<source>)` (the
D5 announcement REQUIRED before the move). It is read-only — no move, no write.
Echo that line. If it prints `NOT-A-WIKI` (exit 2), stop.

## Step 2 — Present candidate + contamination, then get human approval

Show the candidate page and run the contamination check. `detect_contamination`
flags inline transclusion of derived content / an explicit `<!-- derived-inline -->`
marker — a contaminated page CANNOT be promoted (a source page may reference
derived by link only, D20):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki promote-check "$WIKI_ROOT" "$DERIVED_REL"
```

The `promote-check` verb is **read-only — it does NOT move** (it imports only
`derived_to_source_path` / `detect_contamination`, never `promote.promote`). It is
the pre-approval preview: it prints `dest: <wiki/X.md>` and
`contamination: <reasons-list>` (a non-empty list means the page CANNOT be
promoted). No file is touched here.

Present to the user: the candidate path, the destination (`wiki/X.md`), and the
contamination result. If contamination is non-empty, STOP — report that the page
cannot be promoted until the inline-derived content is removed.

If clean, ask the user to approve the move — one multiple-choice question: "Promote
`wiki/derived/X.md` → `wiki/X.md`? This moves the file and rewrites inbound
references." with the choices `Yes, promote` and `No, cancel`.

If your environment gives you a tool for asking the user multiple-choice questions, ask
with that tool. If it does not, ask in the chat: print the question and the choices, then
end your turn.

Proceed only on explicit approval: the user picks `Yes, promote`, or a free-text answer to
the question (or, when you asked in the chat, the user's next message) plainly approves
this. Anything else cancels: `No, cancel`, an answer that does not plainly approve, an
answer that adds conditions, the question closed without an answer, or the question tool
failing. On a cancel, report that nothing was moved and stop.

Do NOT proceed without an explicit yes. (05-plan §4.2: human-approval-precedes-move.)

## Step 3 — Run the deterministic promote INSIDE the transaction

Only after approval, run the move inside the single file-journal transaction so a
failed promote rolls back cleanly (the move + inbound rewrites are journaled):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki promote "$WIKI_ROOT" "$DERIVED_REL" "<Title>"
```

The `promote` verb runs the deterministic move INSIDE the single file-journal transaction:
`promote.promote` (move + flip provenance + rewrite inbound refs), then index
regenerate and a `promote`/`source` log append — exactly the Step3 work, and ONLY
reachable here, after the human approval above. Pass the optional `<Title>` as the
third argument (it is the log title; omitted, it defaults to the relative path). On
success it prints `promoted -> <dest_rel>` and `rewritten: <paths>`.

`promote.promote` raises `PromoteRejected` on a non-derived source, missing file,
derived contamination, or an existing destination — surface the reason. Report the
new `dest_rel` and the rewritten inbound paths to the user.
