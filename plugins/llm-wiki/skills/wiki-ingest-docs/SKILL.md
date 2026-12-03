---
name: wiki-ingest-docs
description: Ingest a 3rd-party DOCUMENT into the active wiki via the 2-stage extract→apply core. Accepts a single file OR a glob / directory (expanded by the driver, ingested one file per transaction). To file the conversation you are having, use `/wiki-file`; to ingest OTHER sessions' logs, use `/wiki-ingest-sessions`. Explicit write-bearing skill (hook-independent). Usage `/wiki-ingest-docs <path-or-glob> [doc_type=...] [external=...]`.
disable-model-invocation: true
allowed-tools: Bash(uv run --script *), Agent, AskUserQuestion, Write
---

# /wiki-ingest-docs

Arguments: `$ARGUMENTS`

You are the ingest orchestrator. You do not run the deterministic envelope
step-by-step yourself — the `ingest_driver.py` CLI owns it (config resolution, the
single file-journal transaction, the normalization front-end, redaction, dedup, the
central join, index/log). Your job is to call the driver's verbs in order and to
dispatch the two LLM stages to subagents in between. You do not author wiki page
content yourself — the Stage2 apply-worker authors it and returns a page manifest;
you pass every cluster's manifest through the driver's compound `apply-finish` verb
(E3), where the allowlist write tool (`write_tool.WriteSession`) gates every page write
and, on success, the same verb performs the central join + single commit.

The source argument may be one file or a glob / directory. A glob / directory
is expanded by the driver into a list of files, and each file is ingested in its own
independent transaction — there is no batch-spanning transaction (see Step 0).

**This command's object is a DOCUMENT** — a 3rd-party source you are dropping into the
raw collection. Conversations are a different object with their own commands: use
`/wiki-file` to file the session you are having, and `/wiki-ingest-sessions` to ingest
OTHER sessions' logs. All three converge on this same 2-stage core, so the procedure
below is shared; they differ only in what they point it at.

## THE ONE UN-DROPPABLE INVARIANT (read first, never bypass)

> The whole ingest is ONE file-journal transaction (git-independent; supersedes
> D21), and that transaction is owned **entirely by `ingest_driver.py`**, not by
> you. `begin` `acquire_lock`s `.llmwiki.lock` THEN checkpoints (opens the
> write-ahead undo journal `.llmwiki.txn.d/`) BEFORE the front-end; `finish`
> performs exactly ONE `commit` (discard the journal, success) or `rollback`
> (replay it, fail) and always `release_lock`s. Between them the transaction state
> lives on disk in the `.llmwiki.txn` sidecar — you NEVER thread the journal dir,
> budget, lock handle, or fe-hash yourself; you pass the driver only the opaque
> `<root>` (plus `<source>` to `begin`, the per-cluster manifests to `apply-finish`,
> and — only on a pre-apply stage failure, or when the user does not approve the pages at
> Step 3a — a `fail` outcome to `finish`).
> Every byte still passes through `write_tool.WriteSession` inside the
> `apply-finish` verb YOU run over the workers' returned manifests (the verb
> journals each write); NEITHER LLM stage has a write tool — the Stage2
> apply-worker authors a manifest only (`tools: Read`), and Stage1 — which alone
> reads the untrusted raw source — likewise has **no write tool at all**
> (`tools: Read`). Trust is decided by *location* (`wiki/` vs `wiki/derived/`),
> not by the LLM. No git is invoked anywhere. (driver-plan §2/§3; design
> D17/D19/D20/D23; gitless-journal-transaction.md.)

If any step would write a wiki page outside the Stage2 allowlist tool, or would have
you thread transaction state by hand, STOP and report
`[BLOCKED: write outside transaction/allowlist]`.

> **Model requirement — do not run on a lightweight/minimal model.** This skill is a
> multi-stage orchestration (`begin` → Stage1 extract subagent → Stage2 apply subagent →
> `apply-finish`). A lightweight or minimal model tends to drop the Stage2 apply dispatch, or
> mistake the raw Stage1 blob for finished pages, or skip the `apply-finish` call — any of which
> leaves the transaction **open** (a stale `.llmwiki.lock` / `.llmwiki.txn` with no pages
> written; see the section "Transaction-residue rule — stop and report" at the end). Run it on a capable model.

> **Execution discipline — run the cycle yourself, one driver call at a time.**
>
> - **NEVER delegate the cycle.** YOU execute the per-file cycle directly; do NOT hand it to
>   a general-purpose subagent. The ONLY Agent-tool dispatches are the two declared stage
>   workers (`llm-wiki:wiki-ingest-extract`, `llm-wiki:wiki-ingest-apply`).
> - **NEVER script the cycle.** No bash/python/PowerShell batch scripts wrapping or looping
>   the driver verbs (in a glob/dir loop, one file's `begin` → stages → `apply-finish`
>   completes before the next file's `begin` — the `.llmwiki.lock` depends on it). One driver
>   verb = one Bash invocation.
> - **NEVER parse driver stdout with tools.** No `jq` / `ConvertFrom-Json` / improvised
>   parsers — deterministic extraction is code-owned by the driver verbs and the stdout JSON
>   is deliberately small (E1); read the fields you need directly.
> - **NEVER hand-clear a stuck transaction.** Never delete or move a residual
>   `.llmwiki.lock` / `.llmwiki.txn` / `.llmwiki.txn.d`, and never `rm -f` it. A lock-held
>   `begin` error and every other transaction-residue signal are handled only as the
>   section "Transaction-residue rule — stop and report" (at the end) says.

## Step 0 — Dispatch: single file vs glob / directory (deterministic, do not guess)

Parse `$ARGUMENTS` into the source token (the path-or-source-or-glob) plus any axis
overrides (`write_mode=...`, `apply_fanout_k=...`, `doc_type=...`, `external=...`).
Apply this exact, deterministic rule to the source token — do not infer intent:

> The source token is a glob / directory if any of the following holds:
> (a) it contains a glob metacharacter — one of `*`, `?`, or `[`; OR
> (b) it ends with a path separator (`/` or `\`); OR
> (c) it has no glob metacharacter and is an existing directory.
> Otherwise it is a single file.

(Rule (c) requires checking whether the token is a directory; if you cannot determine
that, treat a metacharacter-free, separator-free token as a single file — the default.
The driver applies the same trailing-separator / directory-only sugar internally, so a
bare `docs` directory token is also handled there, and it resolves a relative token
against the same base — the process CWD — so rule (c) and the driver agree.)

- **Single file** → run the per-file ingest cycle in Steps 1–5 once on that token,
  then report. (Its one question comes at Step 3a, not before `begin`.)
- **Glob / directory** → go to Step 0a: call `enumerate`, then loop Steps 1–5 once per
  returned file (G-c: one transaction per file), with failure-continue and a final
  summary (Step 0b).

Order of a run: resolve `WIKI_ROOT`, then `write_mode` (the two sections after Step 0b),
then — for a glob / directory — `enumerate` and Step 0b's head question, then Steps 1–5 once
per file.

### Step 0a — `enumerate`: expand the glob in the driver, not the shell

Call the driver's read-only `enumerate` verb. The driver expands the glob in Python
(`pathlib.Path.glob`) — it is never the shell that expands it (G-a / R-1). You must
pass the glob/dir token double-quoted (as in the code block below) so the shell does
not glob-expand or word-split it; the literal pattern reaches the driver intact.

On Windows under Git Bash, write an absolute token in drive form (`C:/docs/**/*.md`):
an MSYS-form glob (`/c/docs/**/*.md`) reaches the driver unconverted and matches nothing.

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest enumerate \
  "$WIKI_ROOT" "$GLOB"
```

Here `$GLOB` is the source token from Step 0, passed quoted (the double-quotes above
keep the shell from expanding `*`/`?`/`[` and the driver does the expansion). The driver
prints JSON `{"files": [<path>...], "excluded": <count>, "pattern": <effective glob>,
"base": <directory>}`:

- `files` — sorted/deterministic POSIX paths that `begin` accepts as they are when run from
  the same working directory: relative to `base` for a relative token, absolute for an
  absolute token. These are the per-file sources for the loop. Force-excluded paths are
  already dropped (G-b): llm-wiki state names (`.git`, `.qmd`, `.llmwiki[.lock/.txn]`, the
  ledger files) anywhere, and the wiki-internal `raw/`, `wiki/`, `SCHEMA.md`, `log.md`,
  `index.md` only directly under a wiki root (`$WIKI_ROOT`, or any directory holding a
  `.llmwiki` marker). A folder or file with one of those generic names elsewhere is
  listed. A directory-only token is already restricted to the text-type extension
  allowlist.
- `excluded` — count of dropped candidates (internal + non-text); carry it for the summary.
- `pattern` — the effective glob actually expanded (directory-only sugar surfaces
  `<dir>/**/*`); echo it to the user so the expansion is visible.
- `base` — the directory a relative token was resolved against: the process CWD. Show it
  to the user with `pattern`. Run `enumerate` and every `begin` of the loop from this same
  working directory; do not `cd` in between.

If `enumerate` exits non-zero it means zero files matched (incl. "all matches
excluded") or the pattern could not be expanded — the driver raises this as an explicit
error (G-d). Report its stderr and stop; nothing was locked or written (`enumerate` is
read-only: no lock, no checkpoint, no sidecar).

### Step 0b — loop per file (one independent transaction each) + summary

**Before the first `begin`, take the batch-head question (D5).** It belongs to a glob /
directory run only. When `write_mode` is not `implicit` (the section "Get `write_mode`
before the first `begin`" read it), a glob/dir run must not ask N times what goes in — one
question covers the input set. Ask ONCE here — one multiple-choice question with the
choices `Yes, show each file's pages before writing`, `Yes, write without showing pages`
and `No, cancel` — listing the `base` directory and the enumerated `files` (and the
`excluded` count). Both `Yes` choices approve the input set; they differ in what Step 3a does
for each file: after the first, Step 3a asks per file; after the second, Step 3a is not
asked. When `write_mode` is `implicit`, skip this question (Step 1 announces that per-apply
confirmation is skipped): every file is written without Step 3a.

If your environment gives you a tool for asking the user multiple-choice questions, ask
with that tool. (A run that would ask and has no such tool stopped before `enumerate`, at
the section "Get `write_mode` before the first `begin`".)

Proceed only on explicit approval: the user picks one of the two `Yes` choices, or a
free-text answer plainly approves one of them. Anything else cancels: `No, cancel`, an
answer that does not plainly approve, an answer that adds conditions, the question closed
without an answer, or the question tool failing. The answer applies to every file in the
loop; keep it for the whole loop as `show_pages` (`yes` after the first `Yes`, `no` after
the second):

- **Approved** → run the loop; do NOT ask the input-set question again per file. Step 3a is
  a different question, about one file's output, asked per file while `show_pages` is `yes`.
- **Cancelled** → nothing was locked or written yet (`enumerate` is read-only), so simply
  stop and report. There is no transaction to roll back at this point.

The head question is about the INPUT SET — which files go in — and, through its two `Yes`
choices, about whether the sweep shows each file's output. The question about one file's
OUTPUT is Step 3a. The write allowlist and the per-file transaction remain the gates over
what is written.

**A non-interactive run cannot answer a question.** `claude -p` and other automated
callers have no way to reply. A run that would ask and has no tool for asking stops before
`enumerate`, with nothing locked or written. A run that has a tool but gets no answer is
cancelled at the head question (nothing locked) or rolled back at Step 3a (`finish fail`);
nothing is written either way. Do NOT guess an answer and do NOT proceed to write; report
that the run needs an interactive session or a deliberate `write_mode=implicit` override.

**A single-file run (Step 0's single-file branch) takes no head question**: its one question
is Step 3a, asked after `plan-fanout` while its transaction is open.

For each entry of `files`, run the full per-file cycle Steps 1–5 with that entry,
unchanged, as `$SOURCE` — do not prefix `$WIKI_ROOT/`. `enumerate` resolved the pattern
against the process CWD (`base`) and `begin` reads its source against the same CWD, so
the entry is already the path `begin` needs, provided both run from the same working
directory (do not `cd` between them).

Each iteration is a complete, independent transaction:
`begin` acquires `.llmwiki.lock` and checkpoints (opens the journal), the stages run,
and `apply-finish` commits (discards the journal) on success — or, when a stage fails
before apply, `finish fail` rolls back (replays it) — releasing the lock for that one
file. The transaction is owned
entirely by the driver via the `.llmwiki.txn` sidecar (the one invariant above) — you
thread no transaction state across files, and you do not wrap the loop in a single
spanning transaction. The loop is N independent driver transactions, one per file (G-c).

Maintain four counters across the loop: `total` (= len(files)), `succeeded`, `failed`,
`dedup_skipped`, and keep `show_pages` (the head answer) beside them. A commit of 0 pages
(Stage1 proposed none) counts as `succeeded`; there is no new counter, and the file's
status says `0 pages (raw kept; re-ingesting identical content is a dedup no-op)`.

- A file whose `begin` reports `dedup_noop: true` (it also returns `auto_closed: true`)
  → the driver already closed that file's transaction (rolled back + released the lock);
  report the no-op only, do not call `finish` (there is no sidecar to finish). Count it as
  `dedup_skipped` and continue to the next file (Step 1's dedup branch).
- A file that completes Steps 1–5 with a committed `apply-finish` → count `succeeded`
  (a 0-page commit included).
- **Failure-continue (G-f):** if any step for a file fails, roll back just that file —
  never abort the other files — count it as `failed`, and continue the loop. Route by
  where it failed (Step 5), except that a transaction-residue signal (see the section
  "Transaction-residue rule — stop and report") is not a failure of one file: it is not
  counted as `failed`, it gets no `finish fail`, the loop does not continue, and that
  section governs. A file the user skips or stops at Step 3a is not a failure either: it is
  not counted as `failed`, but it does get `finish fail` (Step 5), which rolls it back, and
  it is noted for the summary (each skipped file, and the file at which the sweep was
  stopped). `Skip this file` goes on to the next file; `Stop the sweep`, and any answer that
  is not a plain approval, ends the loop, and the files after it are not started.
  Otherwise: a `begin` error → `begin` already rolled back (replayed the
  checkpoint) and released the lock itself, so do not call `finish` — report its stderr
  only; a Stage1/Stage2 error, or a `plan-fanout` budget gate (a failure before apply)
  → call its own `finish fail` (Step 5); an `apply-finish` REJECT (a write gate or an
  F2 ordinal/page-set mismatch) → `apply-finish` has already rolled that file back, so do
  not also call `finish`. One file's failure must not stop the batch (partial success is
  allowed).

After the loop, always report the summary line verbatim:

> `N total / M succeeded / K failed / S dedup-skipped`

with `N=total`, `M=succeeded`, `K=failed`, `S=dedup_skipped` (and optionally the
`excluded` count from `enumerate`). This summary is mandatory even if every file failed.

When the user skipped a file or stopped the sweep at Step 3a, add one line after it, with
only the parts that apply: `skipped by you: <n> / stopped at: <file> / not started: <u>` —
`n` is the number of files skipped, `file` the file at which the sweep was stopped, `u` the
files after it that were never started. Those files are in none of M, K or S:
N = M + K + S + n + (1 if the sweep was stopped) + u.

The Steps 1–5 below define one per-file cycle. In the single-file case you run them once;
in the glob/dir case you run them once per enumerated file. They are identical either way
— the per-file transaction invariant is the same.

### Resolve `WIKI_ROOT` (multi-scope; do not hardcode the CWD)

The wiki root is resolved, not assumed to be the CWD. Resolve it via
`wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit
`--root <path>` from `$ARGUMENTS` as the top override (Q4). Parse `--root <path>`
out of `$ARGUMENTS` first (it is not a `key=value` axis — strip it before the
Step 0 source/axis parse); pass it as `prompt_root`, else pass nothing:

Also capture the running session's own id as `SID` via the `${CLAUDE_SESSION_ID}`
skill-template substitution (the harness replaces this placeholder with the literal
session id before you see this text — it is not an OS env var) and thread it as `--sid`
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

The `resolve-root` verb prints ONE VALUE PER LINE on stdout — `<root>` on line 1,
`<scope>` on line 2. The old tab-separated form was removed 2026-08-07; do NOT
split on a tab. If it exits non-zero (`NO-WIKI`), no wiki resolved —
report that this skill requires an active wiki (pass `--root <path>` or run
from a wiki root) and STOP. Before acting, show the user the resolved root and
scope (e.g. `active wiki: <root> (scope: pj|workspace|cwd|child|prompt)`). The driver
still enforces the marker and errors with "not a wiki root" if absent.

### Get `write_mode` before the first `begin`

Whether this run asks the user is decided by `write_mode`, and the run needs the value
before `enumerate` (a glob / directory) or before its one `begin` (a single file). If
`$ARGUMENTS` carries `write_mode=...`, use that value. Otherwise run the driver's read-only
`declare` verb and read the value from its one line, `[wiki] write_mode = <value> (<source>)`:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki declare "$WIKI_ROOT"
```

If it prints `NOT-A-WIKI` (exit 2), stop; nothing was locked. Only `implicit` skips every
question of this run (the head question and Step 3a); `explicit`, or a value you do not
recognise, asks. When the run asks and your environment gives you no tool for asking the
user multiple-choice questions, stop now, before `enumerate` and before `begin`: report that
this run needs an interactive session or a deliberate `write_mode=implicit`; nothing is
locked and nothing is written. Do not ask in the chat instead: Step 3a asks while the
transaction is open, so no question of this run is asked there. Pass `begin` only the
`write_mode=` that `$ARGUMENTS` carried; a value read here is not an override.

## Step 1 — `begin`: open the transaction, normalize, declare (one driver call)

Call the driver's `begin` verb once for this file. It detects the marker,
resolves+declares every config axis (D5), validates the consistency invariant,
acquires the lock then checkpoints (opens the journal) before the front-end, runs the
FE-B front-end over the document, runs redaction + content-hash dedup, writes
the raw artifact (unless a dedup no-op), writes the `.llmwiki.txn` sidecar, and prints
the contract JSON on stdout. `$SOURCE` is this cycle's source — the single-file token in
the single-file case, or one entry of the `enumerate` `files` list, taken as it is, in
the glob/dir loop (Step 0b). The axis overrides (`write_mode=...`, `apply_fanout_k=...`,
`doc_type=...`, `external=...`) were parsed from `$ARGUMENTS` in Step 0 and apply
identically to every file in the loop.

> **`external=` — where the value goes, and where it does NOT.** It is a citation
> permalink for the DOCUMENT this skill ingests. You never write it into page
> frontmatter and never hand it to a stage worker: the driver appends it to the
> wiki-root source-ref ledger `.llmwiki.source-ref.jsonl` (append-only JSON Lines, one
> record per raw generation event, carrying the raw's wiki-relative path, content hash,
> provenance, derived_origin/doc_type when present, the locator, and the record date;
> absolute paths are never recorded). The ledger is a driver-written state file of the
> same class as `.cc-turn-ledger.jsonl` — journaled inside this transaction, so a
> rollback removes the record, and structurally out of reach of the allowlist write
> tool. It is valid ONLY on the FE-B origin this skill uses; the driver rejects
> `--external` on a projection origin (`--kind=fe_b_prime`, `--kind=fe_pi_log`) with
> `EX_USAGE=64`. A dedup no-op appends no record.

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest begin \
  "$WIKI_ROOT" "$SOURCE" \
  --doc_type="$DOC_TYPE" \
  --external="$EXTERNAL" \
  --write_mode="$WRITE_MODE" \
  --apply_fanout_k="$APPLY_FANOUT_K"
```

The last four lines are optional: write each one only when it has a value, with that
value filled in.

> **NEVER pass `--kind` from this skill (D11).** Omitting it leaves `--kind=auto`, which
> is what keeps the driver's fail-closed `.jsonl` gate REACHABLE. That gate is not a guard
> against a skill forgetting a flag — it protects THIS command's own sweep: the driver's
> text-extension allowlist includes `.jsonl`, so `/wiki-ingest-docs ./docs/` can enumerate
> a session log sitting in the tree, and the gate refuses it per-file (the sweep continues
> under G-f). An explicit `--kind=fe_b` resolves to the SAME origin as auto, so it buys
> nothing functionally — its only effect is to disarm the gate, silently landing a session
> log in the SOURCE tier. A genuine `.jsonl` DATA file is the documented escape hatch: the
> operator passes `--kind=fe_b` by hand on a direct CLI call, never this skill.
>
> Session logs are not this command's object at all: use `/wiki-file` for the conversation
> you are having, `/wiki-ingest-sessions` for other sessions' logs. Both pass their own
> fixed `--kind`.
>
> (The driver also echoes the resolved-value declaration to stderr.)

From the printed JSON capture: `declaration` (list of `[wiki] <axis> = <value>
(<source>)` lines), `declaration_hash` (E1/E4 — the code-side short hash used for the
per-file declaration-echo mitigation below), `raw_rel_path` (E1/E2 — the wiki-relative path
of the raw artifact `begin` wrote; `begin` no longer inlines the body, so Stage1 Reads the
raw from this path in Step 2), `stage1_blob_path` (#1 — the absolute path to Write the
Stage1 blob to in Step 2; code-authored under the system temp dir, so use it verbatim and
never reconstruct a temp path yourself), `catalog_path` (the absolute path of the list of
the pages that already exist and that Stage1 can update; `begin` writes it next to the
Stage1 blob), `origin` (always `fe_b` here — this command
never passes `--kind`, D11), `doc_type`,
`max_count`, `max_bytes`, `apply_fanout_k`, `dedup_noop`, `redaction_flags`.

Then:

- **Declaration echo — per-run mitigation (E4 / D-2 / F4).** For the first ingest in
  this run (the single file, or the first file of a glob/dir loop), echo every `declaration`
  line verbatim (D5 — the resolved-value announcement precedes all stages) and remember its
  `declaration_hash`. For every later file in a loop, compare its `declaration_hash` to
  the first's — an equality check on the code-side hash only (never re-derive or diff the
  declaration text yourself, F4): if it is equal, emit the single line
  `declaration unchanged (= file 1)`; if it differs, echo that file's full `declaration`
  plus a warning that the resolved config changed. If `write_mode` resolved to `implicit`,
  announce loudly that per-apply confirmation is skipped.
- **Surface `redaction_flags`** to the user so the human gate sees what the FE
  redacted.
- **If `dedup_noop` is `true`:** report "already ingested (content-hash dedup
  no-op)" and STOP. `begin` also returned `auto_closed: true` — it already rolled
  back and released the lock itself, so do not call `finish` (no sidecar was
  written; a `finish` would error). Do not dispatch the stages.

If `begin` exits non-zero, report its stderr and stop:
- "not a wiki root" → this skill requires an active wiki.
- `config-inconsistency:` → the consistency invariant (`apply_fanout_k ≤ max_count`)
  was violated; nothing was locked or written. Report and stop.
- a lock-held error (`.llmwiki.lock already held`) or `stale-journal:` → transaction
  residue; follow the section "Transaction-residue rule — stop and report" (do not retry
  `begin`).

## Step 2 — Stage1 EXTRACT (no write tool; untrusted read)

Dispatch the `wiki-ingest-extract` subagent (declared in `agents/`) via the Agent
tool with `subagent_type: llm-wiki:wiki-ingest-extract` (the `llm-wiki:` namespace is
**required** — a bare `wiki-ingest-extract` can shadow-resolve to an incompatible user-level
agent that holds no working tools, silently yielding a `tool_uses: 0` extraction). It is
the only place the untrusted raw body is read, and it has **no write tool** (`tools:
Read`) — it emits proposed edits as a single JSON object (its agent-def Step 3 contract), never a write.

Instruct it to Read the raw artifact at `$WIKI_ROOT/<raw_rel_path>` — the
`raw_rel_path` from `begin`'s JSON (Step 1). `begin` no longer inlines the body (E1); the
raw was already journaled+written under the transaction, and Stage1 holds `tools: Read`, so
it reads the untrusted raw body from that path itself (E2 — no write tool added). Pass the
`doc_type` from `begin`'s JSON:

The raw at `raw_rel_path` is the redacted source body; pass the `doc_type` hint and let the
subagent classify `doc_type` (unmatched → `default`). This command always resolves
`origin: fe_b` (it never passes `--kind`, D11), so there is no transcript branch to take
here — `/wiki-file` and `/wiki-ingest-sessions` own that one. Pass `catalog_path` from
`begin`'s JSON too.

**Tier (#2 — symmetric with the Stage2 worker in Step 4).** The output tier is a
deterministic function of `origin`, which is `fe_b` here: instruct Stage1 to propose every
affected page's `rel_path` under `wiki/…` (the non-derived SOURCE tier). Read `origin` from
`begin`'s JSON rather than assuming it — the driver enforces the tier in code
(`plan-fanout` rejects a derived-origin proposal that leaves `wiki/derived/`, and the
Stage2 write gate (D20) admits only `wiki/derived/` for that origin), so a mismatch between
what you propose and what the driver resolved is a REJECT, not a silent correction.

Stage1 returns a single JSON object — `{"touched": [rel_path, …], "edits": [{rel_path,
op, title, summary, proposal}, …], "contradictions": […], "doc_type": …}` (its agent-def Step 3 contract; a
prose/Markdown blob makes `plan-fanout` fail `neither a file nor JSON`). Capture that JSON
blob and **Write it once** to the absolute path
`stage1_blob_path` from `begin`'s JSON (Step 1) — **use it verbatim; do not reconstruct a
temp path yourself** (#1: a hand-built `$TMPDIR/stage1-…` can be mis-resolved against the
CWD). Write the JSON exactly as returned; do not reformat or wrap it. Call this path
`$STAGE1_BLOB_PATH`; it is outside the wiki root (the system temp dir).
From here on the blob is passed by path only (never re-inlined into your context): to
`plan-fanout` (Step 3) and to each Stage2 worker (Step 4). It is the only artifact that
crosses into Stage2.

## Step 3 — Decide fan-out (touch-count vs K; D23)

Count the affected pages in the Stage1 proposal and compare to `apply_fanout_k` from
`begin`'s JSON. Always get the clusters from the driver rather than splitting by hand
(F6 — clustering is code, not LLM) — call this even when the touched count is ≤ K (D-COV:
a single-cluster run still needs its ordinal for the C2 dispatch check):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest plan-fanout \
  "$WIKI_ROOT" "$STAGE1_BLOB_PATH"
```

`$STAGE1_BLOB_PATH` is the Stage1 JSON blob file from Step 2 (a path — the driver reads the
touched-page set from the blob's `touched` field; it also still accepts a bare
`[rel_path, ...]` list or inline JSON). The driver reads K from the sidecar, persists
the resulting cluster plan to the sidecar as `planned_clusters` (C2 basis), and prints
`{"clusters": [[rel_path, ...], ...], "manifest_paths": [<absolute path>, ...], "preview":
[...]}` (Step 3a uses `preview`), each
cluster ≤ K (a ≤ K touched set yields a single cluster). `manifest_paths[i]` is the
code-authored absolute path to save cluster `i`'s manifest to (Step 4) — one per ordinal,
aligned to `clusters`. Always call it: the 0-based index of each cluster in the returned
list is that cluster's ordinal. `apply-finish` (Step 5) proves every cluster was dispatched
from that same `planned_clusters` (C2 cluster-drop guard), and the order you pass the
manifests to `apply-finish` is the ordinal — so keep the workers and manifests in this
cluster order.

**An empty plan.** If `plan-fanout` returns `"clusters": []`, Stage1 proposed no page for
this file. Dispatch no Stage2 worker (skip Step 4); once Step 3a is through, go to Step 5
with no manifest.

## Step 3a — Show the proposed pages, before Stage2

After `plan-fanout` and before the first Stage2 dispatch, show the pages Stage1 proposes and
get the user's approval before Stage2 runs. The transaction is open while you ask: this
file's lock is held until the answer is in and the closing verb has run.

**Whether to ask — decide it here, from what you hold now.** Do NOT ask, and go on to Step 4
(or to Step 5 when `clusters` is `[]`), when this file's `begin` declaration says
`write_mode = implicit`, or when this is a glob / directory run and the head answer was
`Yes, write without showing pages`. In every other case, ask.

Show one line per element of `preview`: whether the page is NEW or overwrites an existing
page (`exists`, which the code decides from the file system, never from Stage1's `op`), its
`rel_path`, its title and its summary; show `(none)` for an empty title or summary. Do not
write "UPDATE". In a glob / directory run, begin with `file i of N` and the file's path. If
`preview` is empty, say instead that no page was proposed: if the user approves, the file is
committed with 0 pages, its raw is kept, and re-ingesting the same content is a dedup no-op;
if the user cancels (in a glob run: skips), the raw is rolled back too and the file can be
ingested again later.

Proceed only on explicit approval: the user picks `Yes, write these pages`, or a free-text
answer plainly approves this. Anything else cancels: an answer that does not plainly approve,
an answer that adds conditions or corrections ("drop the second page", "change the title"),
the question closed without an answer, or the question tool failing. A free-text answer that
plainly picks one of the other choices counts as that choice.

Ask one question with your environment's tool for asking the user multiple-choice
questions. A single-file run offers
`Yes, write these pages` and `No, cancel`. A glob / directory run offers
`Yes, write these pages`, `Skip this file` and `Stop the sweep`. If your environment has no
such tool, do NOT ask in the chat — the transaction is open — and treat it as a cancel,
reporting that the run needs an interactive session or a deliberate `write_mode=implicit`.

- Approved (`Yes, write these pages`) → Step 4 (skipped when `clusters` is `[]`), then Step 5.
- Single-file run, cancelled → Step 5's `finish fail` path. Nothing is written, the raw is
  rolled back, and you report the cancel.
- Glob / directory run, `Skip this file` → `finish fail` for this file, note it as skipped,
  and go on to the next file.
- Glob / directory run, `Stop the sweep`, or any cancelling answer → `finish fail` for this
  file, note it as the file at which the sweep stopped, end the loop and report the summary.

A skip or a stop is not a failure of the file (Step 0b). Do NOT re-ask, re-word or retry around
a cancel, and do not let the user pick or edit pages inside the list.

## Step 4 — Stage2 APPLY (workers author manifests; you collect them per cluster)

Dispatch the `wiki-ingest-apply` subagent via the Agent tool with
`subagent_type: llm-wiki:wiki-ingest-apply` (the `llm-wiki:` namespace is **required** — a bare
name can shadow-resolve to an incompatible user-level agent), one per cluster (none when
`clusters` is `[]`). The worker has **no write tool** (`tools: Read`): it authors each page's content and
returns — as its **final response text, and nothing else** — a page manifest, a JSON
array `[{"rel_path": ..., "content": ...}]` (`[]` if there is nothing to write). Its
only input is the Stage1 proposed-edits blob (or one cluster of it) — **never the
raw untrusted source** (the quarantine seam, D17). You do not author page content
yourself; the workers' manifests are applied by the `apply-finish` verb you run in Step 5.

Pass each apply-worker: the path `$STAGE1_BLOB_PATH` (Step 2) plus this cluster's
`rel_path` list from `plan-fanout` (Step 3), the `origin` from `begin`'s JSON
(`fe_b` → source tier, `fe_b_prime` → derived tier), and `$WIKI_ROOT`, instructing it to Read
the JSON blob from that path (it holds `tools: Read` — no write tool added, E2), to Read the
existing page at `<wiki root>/<rel_path>` for each `rel_path` of its cluster — only the pages
of its own cluster, nothing else under the wiki root — to author each page from the blob's
`edits` entries whose `rel_path` is in its cluster, and to reply with the manifest JSON array
only, restricted to its cluster's `rel_path`s.

For each worker's returned manifest, in plan-fanout cluster order (ordinal 0 first),
save each worker's manifest to `manifest_paths[ordinal]` verbatim (the code-authored path
from `plan-fanout`'s stdout — do not construct a temp path yourself). Collect the ordered
list of manifest file paths — one per cluster — and carry it to Step 5; their order is the
ordinal `apply-finish` verifies against `planned_clusters` (C2/F2). Do not apply any
manifest here — the single `apply-finish` call in Step 5 applies them all.

For this skill's `fe_b` transaction, page frontmatter is not normalized. The shared
apply entrypoints verify that the CLI origin matches the transaction sidecar even
for `fe_b`; missing/invalid origin or a mismatch is `transaction_metadata`, handled
as the other apply REJECTs below. Only projection transactions (the conversation
and session-log skills) set the three root page axes in code. Manifest files
remain verbatim in every case.

If a worker errors or fails to return a manifest, this file failed before apply: skip
the `apply-finish` call and roll it back via `finish fail` (Step 5's failure path).

## Step 5 — `apply-finish`: apply every manifest + central join + single commit (or `finish fail` on a pre-apply error)

**The pre-apply confirmation for this file was taken at Step 3a, or Step 3a was not asked**
(`write_mode = implicit`, or the head answer `Yes, write without showing pages`). Do NOT
ask again here: the user either answered about this file's pages at Step 3a or chose not to
be asked. A file whose pages the user did not approve there never reaches `apply-finish`;
it is rolled back by `finish fail` below.

When every cluster's worker returned a manifest (Step 4), run the driver's compound
`apply-finish` verb once for this file, passing one `--manifest` per cluster in ordinal
order. When `clusters` is `[]`, pass no `--manifest` at all: the verb accepts none only for
an empty plan and then commits with 0 pages, while a call with no manifests against planned
clusters is rejected (`manifest_count`). The verb reads `planned_clusters` + the budget (`max_count`/`max_bytes`) from the
`.llmwiki.txn` sidecar (you thread no state), maps the origin (`fe_b` → `"source"`,
`fe_b_prime` → `"derived"`), verifies F2 (manifest count == planned cluster count, and each
manifest's `rel_path`s ⊆ its planned cluster) and adds back, at the end of the page under
`## Earlier dated lines`, any line starting with a date that an existing page has and its
replacement lacks, before any write, then stages every manifest
through `write_tool.WriteSession` under the held lock (each write journaled) and — on full
success — performs the central join (index regenerate, log append with the FE-dispatched
prefix) and the single `commit`, releasing the lock and deleting the sidecar:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest apply-finish \
  "$WIKI_ROOT" "$ORIGIN" \
  --manifest "$MANIFEST_0" --manifest "$MANIFEST_1" ... \
  --title="$TITLE"
```

Write the `--title` line only when there is a title.

When `clusters` is `[]` the call has no `--manifest`:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest apply-finish \
  "$WIKI_ROOT" "$ORIGIN" \
  --title="$TITLE"
```

`$ORIGIN` is the `fe_b`/`fe_b_prime` value from `begin`'s JSON; each `--manifest` is a
Step 4 manifest file, listed in cluster-ordinal order (`--manifest` position == ordinal). Do
not pass `expected_pages`: `apply-finish` proves every planned cluster ran from
`planned_clusters` (C2). `--title` threads into the log title exactly as the granular
`finish --title` did.

- **Success** (exit 0) → stdout `{"clusters":[{"ordinal":N,"written":[rel_path,...]},...],"committed":true}`
  (the journal was discarded). Report success to the user. With an empty plan the stdout is
  `{"clusters":[],"committed":true}`; report `0 pages (raw kept; re-ingesting identical
  content is a dedup no-op)`. If stderr has `CARRIED history <page> <n> of <m>` lines, add
  them to the report: the update left out <n> of that page's <m> dated lines and the
  engine put them back under `## Earlier dated lines`. When <n> equals <m>, say that the
  update kept none of that page's dated lines. When Step 3a was not asked for this file,
  also list the pages written: for each `rel_path` in `written`, NEW page or overwrites an
  existing page, as the `exists` value of its `preview` entry (Step 3) says.
- **REJECT** (exit non-zero) → stderr `REJECTED <gate> <reason>` + stdout
  `{"rolled_back":true}`. `apply-finish` has ALREADY rolled this file back (journal replayed:
  created files incl. orphan raw removed, modified files restored) and released the lock — so
  do NOT also call `finish`. Report the gate. NEVER bypass or retry around the code gate.
  Gates: `budget` (count / total-size overflow → the human gate), `manifest_count` /
  `cluster_pageset` (an F2 ordinal/page-set mismatch), `transaction_metadata`
  (transaction origin missing/invalid or not matching the CLI; projection
  transactions also require doc_type transcript), `page_frontmatter` (projection
  pages only: unsupported header structure or non-scalar root axes), or
  `cross_namespace` / `path` /
  `protected` / `absolute` / `traversal` (an illegal target — a derived-origin edit outside
  `wiki/derived/` (D20), a target outside `wiki/`, `SCHEMA.md`/`.llmwiki`/`raw/`, or an
  absolute/`..` path).

**Pre-apply failure path — `finish fail`.** When a file failed before you could run
`apply-finish` (a Stage1/Stage2 error, a `plan-fanout` budget gate, or a Step 3a answer that
did not approve the pages), the transaction is still open, so roll it back explicitly. (A
`begin` error is NOT routed here — see Step 1:
`begin` already rolled back and released the lock itself on failure, so do NOT call `finish`
for a `begin` error.)

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest finish \
  "$WIKI_ROOT" fail
```

The driver prints `{"rolled_back": true}` (journal replayed, lock released, sidecar
deleted). Report the rollback. (The granular `finish` verb — and its `--expected_pages`
flag — remain for this failure path and for direct/legacy callers; the success/commit path
is owned by `apply-finish`.)

This is the single file-journal transaction the invariant promises for this one file:
`begin` opened it before the front-end, the lock was held across both LLM stages and the
page writes, and the closing verb performs exactly one of `commit` (`apply-finish` success)
/ `rollback` (`apply-finish` REJECT, or `finish fail` on a pre-apply error) before
`release_lock` — all inside the driver, with no transaction state ever threaded by you.
In the glob/dir case the loop (Step 0b) repeats this whole `begin → … → apply-finish` cycle
once per enumerated file, yielding N independent per-file transactions — not one
transaction spanning the batch — after which you return to Step 0b for the next file or
emit the final summary.

## Transaction-residue rule — stop and report

This rule outranks everything else in this skill: the failure-continue handling, the `finish fail` path and the REJECT handling of `apply-finish`. It also outranks any recovery the driver's own message suggests, such as running `abort` or running `begin` again. "Item" below means whatever one transaction covers in this run: a file, a session, or the whole run.

**Signals.** Any one of these is transaction residue, not the failure of one item:

- (a) `begin` exits 2 and prints `.llmwiki.lock already held` or `stale-journal:` on stderr.
- (b) A later driver verb for the same item (`plan-fanout`, `apply-finish` or `finish`) exits 2 and prints `no .llmwiki.txn sidecar`, `REFUSED no-journal` or `lock ownership mismatch` on stderr.
- (c) `.llmwiki.lock`, `.llmwiki.txn` or `.llmwiki.txn.d/` remains in the wiki root while no new page was written, seen before this run's first `begin` or after an item's closing verb has returned.

**What a signal means.** (a) Another ingest is running against this wiki root, or an earlier run was interrupted. (b) This item's transaction was closed outside this run, or another ingest holds the lock. (c) An interrupted run left residue, or an ingest is running. In every case you cannot tell whether the residue is yours.

**What you do.**

- Do NOT run `ingest abort`, do NOT call `finish fail`, and do NOT retry `begin`.
- Do NOT delete or move `.llmwiki.lock`, `.llmwiki.txn` or `.llmwiki.txn.d/`.
- Stop the whole run. If you are processing several items, do not start the next one.
- Report the wiki root, the stderr line(s) that triggered the stop, and the results so far.
- Before stopping, do only the exit handling that leaves the wiki root untouched, and only if this skill has it: write the run summary (the counts so far, the number of items left untouched, and this signal as the reason for stopping) and remove temporary directories.

**Operator recovery.** The operator, not the orchestrator, recovers. First confirm that no other session or process is ingesting into this wiki root. Then run:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort "$WIKI_ROOT"
```

Then run this skill again. Never clear residue by hand (`rm -f` and the like); `abort` is the only recovery. It rolls back the open transaction whoever owns it: it checks only that the sidecar token and the lock token match, not whether the owner is still running.

⟦INGEST-DISCIPLINE⟧ Before every driver call, re-confirm: no delegation, no wrapper scripts, no stdout-parsing tools, no manual lock removal — one verb, one Bash call.
