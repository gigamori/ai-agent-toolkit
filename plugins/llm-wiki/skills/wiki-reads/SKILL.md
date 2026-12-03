---
name: wiki-reads
description: Show which wiki searches and which wiki pages a Claude Code session actually read, exchange by exchange, taken from that session's own log. Read-only; the report is produced by code and shown as is. Usage `/wiki-reads [--last=<N>] [--sid <session_id>] [--root <path>]`.
disable-model-invocation: true
allowed-tools: Bash(uv run *)
---

# /wiki-reads

Arguments: `$ARGUMENTS` (optional: `--last=<N>` lists only the last N exchanges, `--sid <id>` reads another session than this one, `--root <path>` names the wiki).

Claude Code records every tool call in the session log. The `reads` verb reads that log and prints, for each exchange the user started, the wiki `search` calls and the wiki page Reads the log holds. The verb decides what is listed and what is counted; your part is to run it and show what it printed.

## Step 0 — Resolve the wiki root and the session id

Parse `--root <path>`, `--sid <id>` and `--last=<N>` out of `$ARGUMENTS`. The wiki root is **resolved**, not assumed to be the CWD: an explicit `--root <path>` is the top override, otherwise pass nothing. The running session's own id comes from the `${CLAUDE_SESSION_ID}` skill-template substitution (the harness replaces this placeholder with the literal id before you see this text — it is NOT an OS env var). The resolver takes it as `--sid`, and the report reads that session unless `--sid <id>` was given:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki resolve-root --sid "${CLAUDE_SESSION_ID}"
```

Add `--root <path>` to the command when the user passed one. Each command runs in a fresh shell, so no variable carries over to the next one: in the command below, `$WIKI_ROOT` stands for the root printed on line 1, and `$TARGET_SID` for the `--sid <id>` the user gave, or this session's id (`${CLAUDE_SESSION_ID}`) when none was given. Write those values into the command.

`resolve-root` prints ONE VALUE PER LINE — `<root>` on line 1, `<scope>` on line 2. If it exits non-zero (`NO-WIKI`), no wiki resolved: report that this skill requires an active wiki (pass `--root <path>` or run from a wiki root) and STOP.

## Step 1 — Run the verb

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki reads "$WIKI_ROOT" --sid "$TARGET_SID"
```

Add `--last <N>` when the user passed `--last=<N>`.

## Step 2 — Show the output

If the verb exited non-zero, print its one stderr line exactly as it is (`NOT-A-WIKI` or `NO-SESSION-LOG <id>`) and STOP.

Otherwise copy the verb's stdout, character for character, into one fenced code block. Add no summary, no reading of the numbers and no advice: the block is the report.
