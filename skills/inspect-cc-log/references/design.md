# inspect-cc-log — design & verified log facts

Design rationale for the layered views, plus the empirical facts they rest on.

Log location: `~/.claude/projects` by default. `$CLAUDE_CONFIG_DIR` moves Claude
Code's config dir, and the session logs follow it, so
`scripts/query.py` rewrites the views' single anchor glob into a list covering
both universes when that variable is set — see the header comment in `views.sql`
and `scripts/tests/test_config_dir.py`.

## Goals & decisions

- Investigate past CC sessions by SQL: conversation, tool calls + arguments, file
  changes, forks, compaction, per-session aggregates.
- Both single-session reconstruction and cross-session analysis.
- Access path: **views only** (always fresh; each query re-reads the logs; no
  materialization).
- Self-contained: `scripts/query.py` opens an in-memory DuckDB, defines the views,
  and runs the query. No persistent database, no connection config, no run-sql
  dependency. Defining 8 views is microseconds; the cost is the log read at query time.

## Why layered views

CC records span four grains, so there is one base view plus grain-aligned views.

| view | grain | source |
|---|---|---|
| `cc_record` | one JSONL line (raw JSON) | `read_json_objects` over the glob |
| `cc_event` | one DAG record | cc_record (assistant/user/attachment/system) |
| `cc_block` | one content block | UNNEST of `message.content` |
| `cc_tool` | one tool call + result | tool_use ↔ tool_result by `tool_use_id` |
| `cc_turn` | one user prompt + latency | cc_event |
| `cc_session` | one session_id | aggregate of cc_event/cc_tool/cc_compaction |
| `cc_fork` | one fork edge | `fork-context-ref` records |
| `cc_compaction` | one compaction boundary | `system/compact_boundary` records |

## Base extraction

`read_json_objects(glob, format='newline_delimited', filename=true, ignore_errors=true)`
returns a raw `json` column + `filename`, immune to per-record schema heterogeneity
(notably `message.content` being string OR array). `~` is expanded and stored
literally in the catalog, so no absolute path is baked into a view definition.

## Verified log facts the views encode

- **Record types (16)**: assistant, user, attachment, file-history-snapshot,
  queue-operation, ai-title, last-prompt, system, mode, permission-mode,
  custom-title, bridge-session, fork-context-ref, started, result, pr-link.
  `started`/`result` live only in `journal.jsonl`; `fork-context-ref` only in
  `agent-*.jsonl`.
- **`system` subtypes (8)**: stop_hook_summary, api_error, turn_duration,
  local_command, away_summary, model_refusal_fallback, compact_boundary,
  informational.
- **Content blocks**: text, tool_use{id,name,input}, tool_result{tool_use_id,content,is_error},
  thinking, image, fallback. `message.content` is an ARRAY or a plain string; the
  string form is normalized to one text block so multi-block records are not
  truncated.
- **Tool pairing**: `tool_use.id == tool_result.tool_use_id`.
  `sourceToolAssistantUUID` is NOT a reliable pairing key and is not used.
- **Fork/resume record duplication**: fork/resume duplicates a parent session's
  records wholesale into the new session's JSONL file, so the same `tool_use_id`
  can appear under multiple `session_id` values. Joining calls to results on
  `tool_use_id` alone (without `session_id`) produces a cross-product fan-out.
  Duplicate rows for a given `tool_use_id` are identical on
  `is_error`/`tool_input`/`result_text`. `cc_tool` dedups both the call and
  result sides by `tool_use_id` (`GROUP BY` + `any_value()`) before joining;
  canonical `session_id` is the `min()` of the duplicates.
- **`toolUseResult` variants** (top-level on the user record): Edit/Write carry
  `filePath`, `structuredPatch` (hunks `{oldStart,oldLines,newStart,newLines,lines}`),
  `userModified`; Bash carries `stdout`/`stderr`/`interrupted` (no numeric exit code).
- **Fork lineage (cross-session)**: `fork-context-ref{agentId, parentSessionId,
  parentLastUuid, contextLength}` in `agent-*.jsonl`; `parentSessionId`/`parentLastUuid`
  resolve into the parent file. The only structural child→parent backlink.
- **Compaction lineage (intra-session)**: `compact_boundary.logicalParentUuid`
  → `compactMetadata.preservedSegment.tailUuid`. Separate record type from fork
  edges; the two never co-occur and are kept in separate views.
- **bridge-session** (`{sessionId, bridgeSessionId: cse_…, lastSequenceNum}`):
  a local↔server bridge pointer, 1:1 per session, NOT a lineage edge; surfaced only
  as `cc_session.bridge_session_id`. Not in fork bundling.

## View build notes

- **Agent record session_id**: fork-child records carry the **parent's**
  `sessionId`. So `bundle_id = session_id` is sufficient —
  filtering a root session id already co-locates its fork children; `cc_fork`
  retains the explicit edge metadata (`agent_id`, `parent_last_uuid`, `context_length`).
- **DuckDB WHERE gotcha**: `<col> = x AND j->>'k' = y` can mis-plan and try to cast
  the whole row to a number. Parenthesize the extraction: `(j->>'k') = y`. The views
  apply this; ad-hoc queries reaching into `cc_record.j`/`tool_input` must too.

## Costs & limits

- Each query re-reads all logs (a few seconds, more
  for wide scans). `query.py` does not prune by filename — it always scans the whole
  glob — so single-session queries pay the same scan, accepted in exchange for
  always-fresh data and zero materialization. (Note: session files ARE named
  `<sid>.jsonl` — filename == sid — so file-level pruning by sid
  would be possible for session files; the agent-child files (`agent-*.jsonl`) are the
  exception, carrying no sid in the filename and the parent's `sessionId` inside the
  JSON instead. The view stack filters by `session_id` regardless, which co-locates a
  session's agent children.)
- `query.py` caps output at 200 rows / 50KB; use `count`/`group by`/`limit` for breadth.
- Live appends during a query make counts a momentary snapshot (read-only; no risk).

## Files

- `scripts/query.py` — self-contained runner (in-memory views + the query, JSON out).
- `scripts/views.sql` — the 8 view definitions (dependency-ordered).
- `references/sql-examples.md` — investigation queries.
