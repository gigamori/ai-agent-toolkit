---
name: wiki-ingest-sessions
description: Ingest EVERY cc-log session of the active wiki's resolved scope (Path B) into the wiki via the same 2-stage extract→apply core as /wiki-ingest-docs. Resolves the session-id SET with the driver's read-only `session-plan` verb (ts-ascending; the set follows `--workspace` / `--pj <name>` / the resolved wiki scope), then ingests each session in its OWN independent transaction (one sid = one begin→finish, `--kind=fe_b_prime`). With `--refile` each session's own turns that the ledger already holds are shown to Stage1 again, after one confirmation. Explicit write-bearing skill (hook-independent). Usage `/wiki-ingest-sessions [--workspace | --pj <name>] [--root <path>] [--focus "<subject or kind>" | --no-focus] [--refile] [doc_type=...] [write_mode=...] [apply_fanout_k=...]`.
disable-model-invocation: true
allowed-tools: Bash(uv run --script *), Agent, AskUserQuestion, Write
---

# /wiki-ingest-sessions

Arguments: `$ARGUMENTS`

You are the Path B ingest orchestrator. This is the session-set-wide sibling of
`/wiki-ingest-docs`: instead of one source token, you ingest every cc-log session of the
resolved set (workspace union, a taskflow project, or the current project — see Step 2).
You do not run the deterministic envelope yourself — the
`ingest_driver.py` CLI owns it (config resolution, the single file-journal transaction
per session, the FE-B' projector front-end, redaction, the turn-content-hash ledger
dedup, the central join, index/log). Your job is to (1) resolve the wiki root, (2) call
the driver's read-only `session-plan` verb to get the ts-ascending session-id set, and
(3) loop the same per-session `begin → Stage1 → Stage2 → apply-finish` cycle that
`/wiki-ingest-docs` runs — once per sid, each in its own independent transaction — with
failure-continue and a final summary. You do not author wiki page content yourself —
the Stage2 apply-worker authors it and returns a page manifest; you pass every cluster's
manifest through the driver's compound `apply-finish` verb (E3), where the allowlist write
tool (`write_tool.WriteSession`) gates every page write and, on success, the same verb
performs the central join + single commit.

Each session is a complete, independent transaction: there is no batch-spanning
transaction across sessions (mirrors `/wiki-ingest-docs`'s glob/dir loop, keyed per-sid here
instead of per-file).

## THE ONE UN-DROPPABLE INVARIANT (read first, never bypass)

> The whole ingest of ONE session is ONE file-journal transaction (git-independent;
> supersedes D21), and that transaction is owned **entirely by `ingest_driver.py`**, not
> by you. `begin` `acquire_lock`s `.llmwiki.lock` THEN checkpoints (opens the
> write-ahead undo journal `.llmwiki.txn.d/`) BEFORE the front-end; `finish` performs
> exactly ONE `commit` (discard the journal, success) or `rollback` (replay it, fail)
> and always `release_lock`s. Between them the transaction state lives on disk in the
> `.llmwiki.txn` sidecar — you NEVER thread the journal dir, budget, lock handle, or
> fe-hash yourself; you pass the driver only the opaque `<root>` (plus `<sid>` to
> `begin`, the per-cluster manifests to `apply-finish`, and — only on a pre-apply stage
> failure — a `fail` outcome to `finish`). Every byte still passes through
> `write_tool.WriteSession` inside the `apply-finish` verb YOU run over the workers'
> returned manifests (the verb journals each write); NEITHER LLM stage has a write
> tool — the Stage2 apply-worker authors a manifest only (`tools: Read`), and Stage1 —
> which alone reads the untrusted projected transcript — likewise has **no write tool
> at all** (`tools: Read`). Trust is decided by *location* (`wiki/` vs
> `wiki/derived/`), not by the LLM. No git is invoked anywhere. (driver-plan §2/§3;
> design D17/D19/D20/D23; gitless-journal-transaction.md.)

If any step would write a wiki page outside the Stage2 allowlist tool, or would have you
thread transaction state by hand, STOP and report
`[BLOCKED: write outside transaction/allowlist]`.

> **Model requirement — do not run on a lightweight/minimal model.** This skill is a
> multi-stage orchestration run once **per session** (`begin` → Stage1 extract subagent →
> Stage2 apply subagent → `apply-finish`). A lightweight or minimal model tends to drop the
> Stage2 apply dispatch, or mistake the raw Stage1 blob for finished pages, or skip the
> `apply-finish` call — any of which leaves that session's transaction **open** (a stale
> `.llmwiki.lock` / `.llmwiki.txn` with no pages written; see the section "Transaction-residue
> rule — stop and report" at the end) and stalls the whole per-session loop. Run it on a capable model.

> **Execution discipline — run the loop yourself, one driver call at a time (a real Path B
> run has failed by violating every rule below; each is a hard rule, not style).**
>
> - **NEVER delegate the loop.** YOU — the session running this skill — execute Steps 3–8
>   directly. Do NOT hand the loop, or any single step of it, to a general-purpose subagent.
>   The ONLY Agent-tool dispatches in this skill are the two declared stage workers
>   (`llm-wiki:wiki-ingest-extract`, `llm-wiki:wiki-ingest-apply`); a delegated orchestrator
>   cannot spawn them and will improvise a broken harness around the design.
> - **NEVER script the loop.** Do NOT write bash/python/PowerShell batch scripts that wrap or
>   loop the driver verbs (e.g. `begin` over all sids up front). One driver verb = one Bash
>   invocation; sids run strictly sequential — one sid's `begin` → stages → `apply-finish`
>   completes its transaction before the next sid's `begin` (the `.llmwiki.lock` and the
>   ledger read-after-write depend on it; a batched `begin` deadlocks on the held lock).
> - **NEVER parse driver stdout with tools.** No `jq`, no `ConvertFrom-Json`, no improvised
>   python parsers. Every deterministic extraction is already code-owned by a driver verb
>   (`session-plan` / `project-batch` / `begin` / `plan-fanout` / `apply-finish`); the stdout
>   JSON is deliberately small (E1) — read the fields you need directly from it.
> - **NEVER hand-clear a stuck transaction.** Never delete or move a residual
>   `.llmwiki.lock` / `.llmwiki.txn` / `.llmwiki.txn.d` (from an interrupted prior run), and
>   never `rm -f` the lock/journal (a partial `rm` leaves the `.llmwiki.txn.d` directory and a
>   half-open transaction). If `begin` reports a lock-held error, or any other
>   transaction-residue signal appears, follow only the section "Transaction-residue rule —
>   stop and report" (at the end).

The turn ledger makes Path B idempotent and incremental: a turn already owned by a
prior ingest (Path A or a previous Path B run) is dropped at projection time by the
projector's ledger diff, so a re-run files only the novel turns. The ledger records that a
turn was shown to Stage1 once, not that a page came out of it. Because that dedup is
silent per-turn, this skill must surface the ledger-skipped turn count in the
summary (see Step 3) so an incremental re-run is never a silent no-op. `--refile` is the
way to show Stage1 again the turns a session already owns in the ledger: each `begin`
ignores only the ledger rows whose first owner is that very session, so a turn another
session owns is still skipped and counted in `ledger_skipped`, and a shared prefix is not
shown once per session. A refile costs Stage1 and Stage2 runs for every turn it shows
again, which is why it is confirmed once before anything is locked (Step 3).

## Step 0 — Parse arguments (deterministic, do not guess)

Parse `$ARGUMENTS` into:

- `--workspace` — optional explicit selector (D3, a bare boolean flag, no value). When
  present, every sid registered across the whole workspace's `_projects/_state/*.json`
  is planned (no project filter) — mutually exclusive with `--pj` (pass at most one of
  the two; if both are given, `--workspace` wins, mirroring the driver).
- `--pj <name>` — optional project selector (space form `--pj <name>` or `--pj=<name>`).
  When present, only the sessions assigned to `<name>` are planned; when both `--pj` and
  `--workspace` are absent, the driver follows the resolved wiki scope (`$WIKI_SCOPE` from
  Step 1) — do not pass a project name from the CWD or guess a scope yourself, the
  driver's `session-plan` verb owns that resolution (Step 2).
- `--root <path>` — optional top-override for the wiki root (Q4). It is not a `key=value`
  axis — strip it out first, before the axis parse.
- `--focus "<subject or kind>"` (or `--focus=<text>`) — optional naming of the save target:
  a subject (e.g. `retry と backoff`) or a kind (e.g. `決定と仕様だけ`). It reaches Stage1 as
  CONTEXT only (Step 5); it does not change which turns are processed or recorded as filed
  (only `--refile` changes which turns are shown to Stage1).
- `--no-focus` — the user's explicit instruction to go ahead without naming a target. When
  both `--focus` and `--no-focus` are given, `--focus` wins. Neither is an axis.
- `--refile` — optional bare flag (no value; not an axis). When present, it is passed to
  every `begin` in the loop (Step 4) and
  triggers the single refile confirmation of Step 3 whatever `write_mode`, `--focus` and
  `--no-focus` say.
- axis overrides (`doc_type=...`, `write_mode=...`, `apply_fanout_k=...`) — they apply
  identically to every session in the loop. **`external=` is NOT an axis of this skill.**
  A citation permalink is a property of a 3rd-party document (FE-B); Path B is pinned to
  the projection origin `--kind=fe_b_prime`, which has no external original, and the
  driver rejects `--external` there with `EX_USAGE=64` (fail-closed, the same shape as
  `--cutoff` with `--kind=fe_b`). Never parse or forward one — if the invocation carries
  an `external=` token, say it does not apply here and drop it.

Do not auto-sniff or invent a project name, and do not decide the session set yourself —
that decision is made in code by the driver (D2: determinism stays in the driver, never
the LLM). If `--pj`/`--workspace` are both absent and the resolved scope's session set is
unresolvable (e.g. scope `pj`/`prompt` with no active taskflow project for this session),
the driver's `session-plan` verb fails closed (Step 2) with guidance to pass `--pj <name>`
— surface that error, do not guess a fallback.

## Step 1 — Resolve `WIKI_ROOT` (multi-scope; do not hardcode the CWD)

The wiki root is resolved, not assumed to be the CWD. Resolve it via
`wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit
`--root <path>` from Step 0 as the top override (Q4). Pass it as `prompt_root`, else pass
nothing (identical mechanism/wording to `/wiki-ingest-docs`). Also capture the running
session's own id as `SID` via the `${CLAUDE_SESSION_ID}` skill-template substitution (the
harness replaces this placeholder with the literal session id before you see this text —
it is not an OS env var) and thread it as `--sid` so the resolver's session-aware pj
fast-path (`_projects/_state/<sid>.json` read first, D6) fires instead of degrading to a
mtime-latest scan that can cross-talk between concurrent sessions on different projects:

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
split on a tab, and do NOT let `$WIKI_SCOPE` come out empty: Step 2 passes it to
the driver as `--scope`, and the driver rejects an empty `--scope=` as a usage
error (exit 64). If it exits non-zero (`NO-WIKI`), no wiki resolved — report
that this skill requires an active wiki (pass `--root <path>` or run from a wiki root)
and STOP. Before acting, show the user the resolved root and scope (e.g.
`active wiki: <root> (scope: pj|workspace|cwd|child|prompt)`). The driver still enforces the
marker and errors with "not a wiki root" if absent. `$WIKI_SCOPE` also feeds Step 2's
no-args session-set resolution (D2) — do not discard it.

## Step 2 — `session-plan`: resolve the session-id set (read-only, ts-ascending)

Call the driver's read-only `session-plan` verb to get the set of sessions to ingest,
already ordered by session-start timestamp ascending (the ts-asc order is required so
that, under the first-ingested-owns ledger, the earliest session normally owns a shared
prefix). This verb opens no transaction (no lock, no checkpoint, no sidecar) — it only
reads.

Pass exactly one selector, chosen from Step 0/Step 1's inputs, plus always `--sid="$SID"`
(from Step 1 — required for the no-args `pj`/`prompt`-scope active-project resolution, D2,
and for the cwd-scope running-session ground truth, D4, unchanged):

- Step 0's `--workspace` flag was given → pass `--workspace`.
- else Step 0's `--pj <name>` was given → pass `--pj="$PJ"`.
- else (both absent — the no-args case, D2) → pass `--scope="$WIKI_SCOPE"` (from Step 1)
  so the driver follows the resolved wiki scope.

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest session-plan "$WIKI_ROOT" --workspace --sid="$SID"
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest session-plan "$WIKI_ROOT" --pj="$PJ" --sid="$SID"
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest session-plan "$WIKI_ROOT" --scope="$WIKI_SCOPE" --sid="$SID"
```

Here `$PJ` is the `--pj <name>` value from Step 0. The driver prints JSON
`{"sids": [<sid>...], "scope": "pj"|"workspace"|"cwd", "pattern": <str>, "filtered_out": <n>, "write_mode": <str>}`:

- `sids` — the session ids to ingest, ts-ascending (novel-turn ownership is not
  decided here — each `begin`'s ledger diff decides it). These are the per-session
  sources for the loop. Capture `len(sids)` as the resolved sid count for the summary.
- `scope` — `"workspace"` (explicit `--workspace`, or no-args following a
  workspace-scoped wiki), `"pj"` (explicit `--pj <name>`, or no-args resolving this
  session's active taskflow project), or `"cwd"` (no-args, the current project's CC
  session directory — D4, unchanged); echo it so the user sees which resolution fired.
- `pattern` — the provenance of the resolve (the `_projects/_state` glob for `pj` /
  `workspace`, or the CC project dir for `cwd`); echo it to the user so the expansion is
  visible.
- `filtered_out` — sids excluded because no corresponding session file was found on the
  pi-log project path; 0 on this skill's cc-log path.
- `write_mode` — the wiki setting (from the schema named by the marker), or the default
  `explicit` when config is missing or empty, resolved without a prompt override.
  Step 0's `write_mode=` override takes priority for confirmation;
  otherwise use `session-plan.write_mode`. Do not look up or parse the wiki config yourself.
  This is a read-time value, not a reservation: a later `begin` resolves config again.
  Unknown non-empty values are returned unchanged, just as in `begin`.

If `session-plan` exits non-zero it means the set or config could not be resolved — zero matches
(no `--pj`/`--workspace` project set, or an unresolvable current CC dir), a no-args
`pj`/`prompt`-scope session with no active taskflow project (report the driver's guidance
to pass `--pj <name>` — do not silently retry with a guessed project), a non-wiki-root,
or an unreadable/non-UTF-8 schema (operational error, exit 3).
Report its stderr and stop; do not guess `explicit` or make a confirmation decision from
missing output. Nothing was locked or written (`session-plan` is read-only), even when
Step 0 supplied a write-mode override.

**Scope note (`--pj` coverage limit):** the `--pj <name>` scope (and the no-args
`pj`/`prompt`-scope resolution it also backs) resolves the session set from taskflow's
`_projects/_state/*.json` entries whose `project == <name>` — i.e. only sessions that
taskflow registered for that project. It is not the whole CC session directory: a session
with no `_state` file (or one created by another tool) is not in the `--pj` set. `--workspace`
(and no-args on a workspace-scoped wiki) widens this to the union of every `_state`
entry regardless of project (D3) — still bounded by what taskflow registered, but no
longer filtered to one project. To ingest every CC session of the current project
regardless of taskflow registration, omit both flags on a cwd-scoped wiki and let the
driver resolve the current project's CC directory as ground truth (`scope: "cwd"`, D4).

## Step 2b — `project-batch`: extract all sessions' turns in one scan (read-only, F-H1)

Before the loop, call the read-only `project-batch` verb once for the whole `sids` set.
This runs the expensive projection (a single scan of the CC session logs —
`~/.claude/projects/**/*.jsonl`, plus `$CLAUDE_CONFIG_DIR/projects` when that variable is
set — for all sids at once) and writes each session's extracted turns to a per-sid JSON file under a
fresh temp dir. Without this, each `begin` would re-scan the entire corpus (N sessions → N
full scans); with it, the corpus is scanned exactly once. This verb opens no transaction
(no lock, no checkpoint, no sidecar) and writes only outside the wiki root (the temp dir is
never journaled, never enumerated).

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest project-batch \
  "$WIKI_ROOT" $SIDS
```

Here `$SIDS` is the ts-ascending session-id list from Step 2 (all of them, space-separated,
in order). The driver prints JSON `{"out_dir": <temp dir>, "turns": {<sid>: <path>, ...},
"scanned": <count>}`:

- `turns` — a map from each `sid` to the path of its pre-extracted turn-JSON. Capture this
  map; in Step 4 you pass `begin` the `--turns=<path>` for the current sid so it does NOT
  re-scan. The turns are boilerplate-stripped and carry their content hash (the dedup /
  ledger key), so `begin`'s per-sid projection (dedup + ledger diff) stays byte-consistent.
- `out_dir` — the temp dir holding all the per-sid files. Remember it; you must delete it
  after the loop (Step 3's cleanup).
- `scanned` — the sid count (sanity: equals `len(sids)`).

If `project-batch` exits non-zero (not a wiki root, or an empty sid set), report its stderr
and stop; nothing was locked or written.

## Step 3 — Loop per sid (one independent transaction each) + summary

Use the confirmation value from Step 2 wherever this step says `write_mode`.
Only `implicit` skips the write confirmation; every other value, including an unknown value,
follows the `explicit` branch below, matching the resolver's confirmation rule.

**Settle the save target first — before the batch-head confirmation and before any lock.**
What is recorded is articles about the subjects the conversations dealt with (approved
decisions, checked findings and dated events; what is left to do or still open is not
written), and which subject or kind to keep is the user's conscious choice; this is a choice of what to ingest, not a write confirmation, so it
does not depend on `write_mode`. Use this warning (`<N>` is `len(sids)`):

```
No save target named. All <N> sessions will be distilled without a focus: any approved decision or verified finding in them may be filed. Every turn of a processed session is recorded as filed whatever the focus, so running again later with another focus finds nothing new in that session unless you add --refile, which shows those turns to Stage1 again. To limit what is filed, run again with --focus "<subject or kind>"; to go ahead without a target, choose "Proceed without a target".
```

- **`--focus` given:** show no warning. Print `focus: <text>` and the third sentence of the
  warning: "Every turn of a processed session is recorded as filed whatever the focus, so
  running again later with another focus finds nothing new in that session unless you add
  --refile, which shows those turns to Stage1 again." When `write_mode`
  resolved to `explicit`, the batch-head question below carries `focus` and that sentence.
- **`--no-focus` given:** print the first three sentences of the warning and go on without
  asking (the batch-head question below still follows `write_mode`).
- **Neither given:** print the warning and ask one question whatever `write_mode` is, with the
  choices `Proceed without a target` and `Cancel`. When `write_mode` resolved to `explicit`,
  this one question is also the batch-head confirmation, so show the resolved `scope`, the
  `pattern` and `len(sids)` with it and do not ask the batch-head question again. If your
  environment gives you no tool for asking multiple-choice questions, ask in the chat: print
  the question and the choices, then end your turn. Proceed only on `Proceed without a
  target`, or a free-text answer that plainly says to go on without a target. Anything else
  cancels: `Cancel`, an answer that does not plainly approve, an answer that adds conditions,
  the question closed without an answer, or the question tool failing. On a cancel stop
  after the Step 2b temp dir is removed with `project-batch-cleanup`.

A non-interactive run that cannot answer the question locks nothing and writes nothing: stop
and report that it needs `--focus "<subject or kind>"` or `--no-focus`. When `--refile` was
given, the warning's clause "unless you add --refile" is already met; print the warning
unchanged.

**With `--refile`, take the refile confirmation next — once, before any lock, whatever
`write_mode` is and whether `--focus`, `--no-focus` or neither was given.** A refile shows
Stage1 again the turns each session already owns in the ledger, so it costs Stage1 and
Stage2 runs for the whole scope, not only for what is new. Ask one multiple-choice question
with the choices `Yes, show them again` and `No, cancel`, and say in it: the turns of the
sessions in the scope that are already filed are shown to Stage1 again; the number of
sessions (`len(sids)`); the number of projected turns (`turns_total` from Step 2b's
`project-batch` output — the turns before the ledger diff, of which a turn another session
owns is still skipped); and that the run costs one Stage1 and one Stage2 run per session
that has anything to show. If your environment gives you no tool for asking multiple-choice
questions, ask in the chat: print the question and the choices, then end your turn. Proceed
only on `Yes, show them again`, or a free-text answer that plainly approves. Anything else
cancels (`No, cancel`, an answer that does not plainly approve, an answer that adds
conditions, the question closed without an answer, or the question tool failing); on a cancel
stop after the Step 2b temp dir is removed with `project-batch-cleanup`. A non-interactive
run that cannot answer locks nothing and writes nothing: stop and report that `--refile`
needs an interactive session. When `write_mode` resolved to `explicit` and no earlier
question has served as the batch-head confirmation, this question is also the batch-head
confirmation: show the resolved `scope`, the `pattern` and, when `--focus` was given, the
`focus` text with it, and do not ask the batch-head question again.

**Before the first `begin`, take the batch-head confirmation (D5)** — unless the "Neither
given" question or the refile confirmation above already served as it. When `write_mode`
resolved to `explicit`, this sweep must not ask once per sid — a workspace-scope run can
resolve dozens, and N prompts would make the gate unusable. Ask ONCE here — one
multiple-choice question with the choices `Yes, run the sweep` and `No, cancel` — showing
the resolved `scope`, the `pattern`, and `len(sids)` (the set Step 2 resolved), and, when
`--focus` was given, the `focus` text with the ledger sentence above.

If your environment gives you a tool for asking the user multiple-choice questions, ask
with that tool. If it does not, ask in the chat: print the question and the choices, then
end your turn.

Proceed only on explicit approval: the user picks `Yes, run the sweep`, or a free-text
answer to the question (or, when you asked in the chat, the user's next message) plainly
approves this. Anything else cancels: `No, cancel`, an answer that does not plainly
approve, an answer that adds conditions, the question closed without an answer, or the
question tool failing. The answer applies to every sid in the loop:

- **Approved** → run the loop; do NOT ask again per sid.
- **Cancelled** → `session-plan` and `project-batch` are read-only, so nothing was locked or
  written; stop and report. Delete the Step 2b temp dir with `project-batch-cleanup`
  before stopping (Step 3's cleanup line applies to every exit path, including this one).

Per-sid confirmation is deliberately NOT offered: a sid's pages are unknown until its own
Stage2 runs, so per-sid prompts would interrupt the sweep N times without previewing more
than the batch-head question already does. The gate here is over the INPUT SET (which
sessions get filed — the disclosure decision); the write allowlist and the per-sid
transaction remain the gates over the output. Skip the question entirely when `write_mode`
resolved to `implicit` (Step 4 already announces that per-apply confirmation is skipped).

**A non-interactive run cannot answer this.** Ask before anything is locked — as specified
here — so an automated caller that cannot reply stops with nothing written. Do NOT guess an
answer and do NOT proceed; report that the run needs an interactive session or a deliberate
`write_mode=implicit` override.

For each `sid` in `sids` (in the returned ts-ascending order), run the full per-sid
cycle Steps 4–8 with that `sid` as `$SOURCE` and its pre-extracted turn file
`turns[$sid]` (from Step 2b's map) as `$TURNS_PATH`. Each iteration is a complete,
independent transaction: `begin` acquires `.llmwiki.lock` and checkpoints (opens the
journal), the stages run, and `apply-finish` commits (discards the journal) on success —
or, when a stage fails before apply, `finish fail` rolls back (replays the journal) —
releasing the lock for that one session. The transaction is owned entirely by the
driver via the `.llmwiki.txn` sidecar (the one invariant above) — you thread no
transaction state across sessions, and you do not wrap the loop in a single spanning
transaction. The loop is N independent driver transactions, one per sid.

Because the loop is sequential, each `begin` reads the ledger after the previous
session's `finish` appended its novel turns (read-after-write). This is what makes a
shared prefix file exactly once (ledger idempotent, first-ingested-owns) and what absorbs
partial failure: a session that fails never appended to the ledger, so the next session's
`begin` still sees that shared prefix as novel and files it (F3 — no prefix loss).

Maintain six counters across the loop: `total` (= len(sids)), `succeeded`, `failed`,
`dedup_skipped`, `ledger_skipped_turns` (sum of the `ledger_skipped` value from each
`begin`'s JSON — Step 4) and `refiled_turns` (sum of the `refiled` value from each
`begin`'s JSON; always 0 without `--refile`).

- A sid whose `begin` reports `dedup_noop: true` (it also returns `auto_closed: true`)
  → the driver already closed that sid's transaction (rolled back + released the lock);
  report the no-op only, do not call `finish` (there is no sidecar to finish). Count it as
  `dedup_skipped` and continue to the next sid (Step 4's dedup branch).
  (Still add that `begin`'s `ledger_skipped` to `ledger_skipped_turns` — an all-owned
  session is exactly the incremental case F6 must not hide.) Under `--refile` a `begin`
  reports `dedup_noop: true` only when it shows no turn again (`refiled` 0, every held
  turn belongs to another session): when the projected raw already exists and a turn is
  shown again it keeps the transaction open on that raw (`reused_raw: true`) and the sid
  runs the whole cycle.

- A sid that completes Steps 4–8 with a committed `apply-finish` → count `succeeded`. A
  commit of 0 pages (Stage1 proposed none) counts as `succeeded` too; no new counter. Its
  status line says `0 pages (turns recorded as filed)`; a plain run does not offer those
  turns again, a `--refile` run does.
- **Failure-continue:** if any step for a sid fails, roll back just that sid —
  never abort the other sessions — count it as `failed`, and continue the loop. A
  transaction-residue signal (see the section "Transaction-residue rule — stop and
  report") is not a failure of one sid: it is not counted as `failed`, it gets no
  `finish fail`, the loop does not continue, and that section governs.
  Route by where it failed (Step 8): a `begin` error → `begin` already rolled back and
  released the lock itself, so do not call `finish` — report its stderr only; a
  Stage1/Stage2 error, or a `plan-fanout` budget gate (a failure before apply) → call
  its own `finish fail` (Step 8); an `apply-finish` REJECT (a write gate or an F2
  ordinal/page-set mismatch) → `apply-finish` has already rolled that sid back, so do not
  also call `finish`. One session's failure must not stop the batch (partial success is
  allowed; F3 makes the shared prefix survive on the next sid).

After the loop, always report the summary. First the verbatim per-transaction line:

> `N total / M succeeded / K failed / S dedup-skipped`

with `N=total`, `M=succeeded`, `K=failed`, `S=dedup_skipped`. Then, on their own lines,
the Path B additions (mandatory — do not omit them; an incremental re-run must not
look silent, RS-d):

> `resolved sessions: <len(sids)> (scope: <scope>)`
> `ledger-skipped turns: <ledger_skipped_turns>`
> `refiled turns: <refiled_turns>` (only when `--refile` was given)
> `focus: <text>` or `focus: none`

This full summary is mandatory even if every session failed, and even if
`ledger_skipped_turns` is 0 (0 is a real, informative answer — it means nothing was
already owned). Report the whole `sids` set as planned; never truncate the loop early or
silently cut it off (RS-d); the one exception is the Transaction-residue rule, which stops the loop and says so in the summary.

**After the summary, clean up the Step 2b temp dir.** Delete `out_dir` (the temp directory
`project-batch` returned) — it holds the pre-extracted per-sid turn files, which are no
longer needed once the loop is done. Do this on every exit path (all-success, partial, or
all-failed), and report the deletion in one line (do not delete silently, and do not leave
it behind). It lives outside the wiki root, so removing it touches no wiki state.

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest project-batch-cleanup \
  "$OUT_DIR"   # the project-batch temp dir; report: "cleaned up <OUT_DIR>"
```

The driver-owned `project-batch-cleanup` verb (not a bare `rm -rf`) deletes the dir:
it refuses unless `$OUT_DIR`'s basename is a `llmwiki-turns-*` temp dir directly under
the system temp dir (the two properties `project-batch`'s mkdtemp guarantees), so a
mistyped or drifted `$OUT_DIR` can never delete an unrelated path. A crashed loop that
never reaches this line is caught by the driver's backstop prune (stale `llmwiki-turns-*`
dirs are removed at the next `project-batch`).

The Steps 4–8 below define one per-sid cycle — identical to `/wiki-ingest-docs`'s per-file
cycle, keyed on a sid rather than a file path.

## Step 4 — `begin`: open the transaction, project + normalize, declare (one driver call)

Call the driver's `begin` verb once for this sid, with `--kind=fe_b_prime` (Path B is
always FE-B' — a cc-log session) and `--turns="$TURNS_PATH"` (this sid's pre-extracted
turns from Step 2b). It detects the marker, resolves+declares every config axis (D5),
validates the consistency invariant, acquires the lock then checkpoints (opens the journal)
before the front-end, runs the FE-B' front-end. With `--turns`, the front-end does not
re-scan the corpus (F-H1) — it consumes the pre-extracted turns (the session plus its agent
children, thinking excluded, boilerplate stripped, each carrying its content hash) and runs
only the cheap per-sid half: length-independent exact-dedup within the session, ledger diff
to drop already-owned turns, and `doc_type:transcript` pinned. Then redaction +
content-hash dedup, writes the raw artifact (unless a dedup no-op), writes the
`.llmwiki.txn` sidecar, and prints the contract JSON on stdout. `$SOURCE` is this cycle's
sid (the driver derives the session id via `Path(source).stem`, so a bare sid is accepted
exactly as a `<sid>.jsonl` path is; it must match the `--turns` file's sid or `begin` fails
closed).

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest begin \
  "$WIKI_ROOT" "$SOURCE" \
  --kind=fe_b_prime \
  --turns="$TURNS_PATH" \
  --out_dir="$OUT_DIR" \
  --refile \
  --doc_type="$DOC_TYPE" \
  --write_mode="$WRITE_MODE" \
  --apply_fanout_k="$APPLY_FANOUT_K"
```

The last four lines are optional: write each one only when it applies, with its value
filled in (`--refile` only when the user passed it).

(`--kind=fe_b_prime` is fixed for Path B — every session is a cc-log transcript; the axis
overrides parsed in Step 0 apply identically to every sid. Pass only Step 0's original override to `begin`
as `--write_mode`, unchanged, leaving that line out when no override was given;
do not copy `session-plan.write_mode` into `$WRITE_MODE`.
`begin` re-resolves and declares its own config at each call, so changes since Step 2
can affect it. The driver also echoes the resolved-value declaration to stderr.)
`$TURNS_PATH` is `turns[$SOURCE]` from Step 2b's
map — the pre-extracted turn-JSON for this sid, so `begin` does not re-scan the corpus
(F-H1); it runs only the cheap per-sid projection (dedup + ledger diff + markdown). The
driver fails closed if the `--turns` file's sid does not match `$SOURCE`.

From the printed JSON capture: `declaration`, `declaration_hash` (E1/E4 — the code-side
short hash used for the per-sid declaration-echo mitigation below), `raw_rel_path` (E1/E2 —
the wiki-relative path of the raw artifact `begin` wrote; `begin` no longer inlines the
body, so Stage1 Reads the raw from this path in Step 5), `stage1_blob_path` (#1 — the
absolute path to Write the Stage1 blob to in Step 5; code-authored under `$OUT_DIR`, so use
it verbatim and never reconstruct a temp path yourself), `catalog_path` (the absolute path
of the list of the pages that already exist and that Stage1 can update; `begin` writes it
next to the Stage1 blob, and Step 5 passes it to Stage1), `origin` (always `fe_b_prime`
here), `doc_type` (`transcript`), `max_count`,
`max_bytes`, `apply_fanout_k`, `dedup_noop`, `redaction_flags`, `ledger_skipped` (the count of
turns this session dropped because a prior ingest already owns them — add it to the loop's
`ledger_skipped_turns` counter, Step 3 / F6), `refiled` (under `--refile`, the count of
turns this session already had in the ledger that are shown to Stage1 again — add it to the
loop's `refiled_turns` counter) and `reused_raw` (`true` when the transaction was opened on
a raw that already existed).

Then:

- **Declaration echo — per-sid mitigation (E4 / D-2 / F4).** For the first sid in the
  loop, echo every `declaration` line verbatim (D5) and remember that sid's
  `declaration_hash`. For every later sid, compare its `declaration_hash` to the first
  sid's — an equality check on the code-side hash only (never re-derive or diff the
  declaration text yourself, F4): if it is equal, emit the single line
  `declaration unchanged (= sid 1)`; if it differs, echo that sid's full `declaration`
  plus a warning that the resolved config changed for this sid. If `write_mode` resolved to
  `implicit`, announce loudly that per-apply confirmation is skipped.
- **Surface `redaction_flags`** so the human gate sees what the FE redacted.
- **Accumulate `ledger_skipped`** into `ledger_skipped_turns` (the summary must reflect
  every session's ledger skips, including dedup-no-op sessions).
- **Per-sid narration is one status line (E4).** Apart from the declaration handling above,
  the redaction-flag surfacing and the `CARRIED history` lines of Step 8, keep each sid's
  progress to a single concise status line (e.g. `sid <k>/<N> <sid>: <outcome>`) — do not
  emit a verbose multi-line report per sid; the full accounting is the end-of-loop summary.
- **If `reused_raw` is `true`** (only under `--refile`): the transaction is open on the raw
  of an earlier ingest; run Steps 5–8 as for any sid and make the sid's status line say
  `refiled <refiled> turns on the existing raw`.
- **If `dedup_noop` is `true`** (under `--refile` only when the session shows no turn again): report "already ingested (content-hash dedup no-op)".
  `begin` also returned `auto_closed: true` — it already rolled back and released the
  lock itself, so do not call `finish` (no sidecar was written; a `finish` would error).
  Count the sid as `dedup_skipped`, and continue to the next sid. Do not dispatch the
  stages.

If `begin` exits non-zero and prints `.llmwiki.lock already held` or `stale-journal:`, that is
transaction residue, not a failure of this sid: it is NOT failure-continue. Follow the section
"Transaction-residue rule — stop and report": stop the whole run and do not retry `begin` (do
not race the loop against a foreign lock).

For any other `begin` error, roll back this sid (Step 8 `finish fail` is not needed —
`begin` already released its own checkpoint on failure), count it as `failed`, report its
stderr, and continue the loop (failure-continue):
- "not a wiki root" → the resolved root lost its marker; report and stop the whole run.
- `config-inconsistency:` → the consistency invariant (`apply_fanout_k ≤ max_count`) was
  violated; nothing was locked or written for this sid.

## Step 5 — Stage1 EXTRACT (no write tool; untrusted read)

Dispatch the `wiki-ingest-extract` subagent (declared in `agents/`) via the Agent tool
with `subagent_type: llm-wiki:wiki-ingest-extract` (the `llm-wiki:` namespace is **required** —
a bare `wiki-ingest-extract` can shadow-resolve to an incompatible user-level agent that
holds no working tools, silently yielding a `tool_uses: 0` extraction). It is the only
place the projected transcript is read, and it has **no write tool** (`tools: Read`) — it
emits proposed edits as a single JSON object (its agent-def Step 3 contract), never a write.

Instruct it to Read the raw artifact at `$WIKI_ROOT/<raw_rel_path>` — the
`raw_rel_path` from `begin`'s JSON (Step 4). `begin` no longer inlines the body
(E1); the raw was already journaled+written under the transaction,
and Stage1 holds `tools: Read`, so it reads the untrusted projected transcript from that
path itself (E2 — no write tool added). Pass the `doc_type` from `begin`'s JSON, and
`catalog_path` from the same JSON. When
`--focus` was given, pass its text as CONTEXT for what matters; Stage1's distillation rules
still apply and a focus never overrides them. Path B
input is always `origin: fe_b_prime`, so `begin` already pinned `doc_type: transcript` (the
FE-B' code floor). Pass `doc_type=transcript` and instruct the subagent to honor the pinned
type and skip classification.

**Tier (#2 — symmetric with the Stage2 worker in Step 7).** Path B is always
`origin: fe_b_prime` → the derived tier. Instruct Stage1 to propose every affected
page's `rel_path` under `wiki/derived/…`. The driver enforces this in code: `plan-fanout`
(Step 6) rejects a proposal whose touched pages are not under `wiki/derived/`, and the
Stage2 write gate (D20) only admits `wiki/derived/` for this origin — a base-tier `wiki/…`
path fails. So proposing the correct tier here is load-bearing, not cosmetic.

End the instruction to Stage1 with this sentence: "Before returning, reread each proposed
line as a reader who has not seen this conversation."

Stage1 returns a single JSON object — `{"touched": [rel_path, …], "edits": [{rel_path,
op, title, summary, proposal}, …], "contradictions": […], "doc_type": …}` (its agent-def Step 3 contract; a
prose/Markdown blob makes `plan-fanout` fail `neither a file nor JSON`). Capture that JSON
blob and **Write it once** to the absolute path
`stage1_blob_path` from `begin`'s JSON (Step 4) — **use it verbatim; do not reconstruct a
temp path yourself** (#1: a hand-built `$OUT_DIR/stage1-…` was mis-resolved against the CWD
on Windows, failing the Read once per sid). Write the JSON exactly as returned; do not
reformat or wrap it. Call this path `$STAGE1_BLOB_PATH`. It lives
under `$OUT_DIR` (code placed it there because `begin` was passed `--out_dir="$OUT_DIR"`),
so it rides the existing `project-batch-cleanup` sweep — no new temp mechanism (E2/F3).
From here on the blob is passed by path only (never re-inlined into your context): to
`plan-fanout` (Step 6) and to each Stage2 worker (Step 7). It is the only artifact that
crosses into Stage2.

## Step 6 — Decide fan-out (touch-count vs K; D23)

Count the affected pages in the Stage1 proposal and compare to `apply_fanout_k` from
`begin`'s JSON. Always get the clusters from the driver rather than splitting by hand
(clustering is code, not LLM) — call this even when the touched count is ≤ K (D-COV: a
single-cluster run still needs its ordinal for the C2 dispatch check):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest plan-fanout \
  "$WIKI_ROOT" "$STAGE1_BLOB_PATH"
```

`$STAGE1_BLOB_PATH` is the Stage1 JSON blob file from Step 5 (a path — the driver reads the
touched-page set from the blob's `touched` field; it also still accepts a bare
`[rel_path, ...]` list or inline JSON). The driver reads K from the sidecar, persists
the resulting cluster plan to the sidecar as `planned_clusters` (C2 basis), and prints
`{"clusters": [[rel_path, ...], ...], "manifest_paths": [<absolute path>, ...], "preview":
[...]}` (`preview` serves `/wiki-file` and `/wiki-ingest-docs`; ignore it here), each
cluster ≤ K (a ≤ K touched set yields a single cluster). `manifest_paths[i]` is the
code-authored absolute path to save cluster `i`'s manifest to (Step 7) — one per ordinal,
aligned to `clusters`. Always call it: the 0-based index of each cluster in the returned
list is that cluster's ordinal. `apply-finish` (Step 8) proves every cluster was dispatched
from that same `planned_clusters` (C2 cluster-drop guard), and the order you pass the
manifests to `apply-finish` is the ordinal — so keep the workers and manifests in this
cluster order.

**An empty plan.** If `plan-fanout` returns `"clusters": []`, Stage1 proposed no page for
this sid. Dispatch no Stage2 worker (skip Step 7) and go to Step 8 with no manifest.

## Step 7 — Stage2 APPLY (workers author manifests; you collect them per cluster)

Dispatch the `wiki-ingest-apply` subagent via the Agent tool with
`subagent_type: llm-wiki:wiki-ingest-apply` (the `llm-wiki:` namespace is **required** — a bare
name can shadow-resolve to an incompatible user-level agent), one per cluster (none when
`clusters` is `[]`). The worker has **no write tool** (`tools: Read`): it authors each page's content and
returns — as its **final response text, and nothing else** — a page manifest, a JSON
array `[{"rel_path": ..., "content": ...}]` (`[]` if there is nothing to write). Its only
input is the Stage1 proposed-edits blob (or one cluster of it) — **never the raw projected
source** (the quarantine seam, D17). You do not author page content yourself; the workers'
manifests are applied by the `apply-finish` verb you run in Step 8.

Pass each apply-worker: the path `$STAGE1_BLOB_PATH` (Step 5) plus this cluster's
`rel_path` list from `plan-fanout` (Step 6), the `origin` from `begin`'s JSON
(`fe_b_prime` → derived tier), and `$WIKI_ROOT`, instructing it to Read the JSON blob from
that path (it holds `tools: Read` — no write tool added, E2), to Read the existing page at
`<wiki root>/<rel_path>` for each `rel_path` of its cluster — only the pages of its own
cluster, nothing else under the wiki root — to author each page from the blob's `edits`
entries whose `rel_path` is in its cluster, and to reply with the manifest JSON array only,
restricted to its cluster's `rel_path`s.

For each worker's returned manifest, in plan-fanout cluster order (ordinal 0 first),
save each worker's manifest to `manifest_paths[ordinal]` verbatim (the code-authored path
from `plan-fanout`'s stdout — do not construct a temp path yourself; it lands under
`$OUT_DIR`, so it rides the `project-batch-cleanup` sweep — no new temp mechanism, E2/F3).
Collect the ordered list of manifest file paths — one per cluster — and carry it to Step 8;
their order is the ordinal `apply-finish` verifies against `planned_clusters` (C2/F2). Do
not apply any manifest here — the single `apply-finish` call in Step 8 applies them all.

Keep those manifest files verbatim. For each new or updated projection page,
`apply-finish` sets root `provenance: derived`, `derived_origin: cc-log` and
`doc_type: transcript` from the transaction sidecar before the dated lines are added
back and the budget is checked (the three lines count toward the byte budget). Other
header lines and the body keep their exact bytes; do not normalize them yourself.
Untouched pages are not backfilled. The same rule applies to granular `ingest-apply`
(pi-log uses `derived_origin: pi-log`); its REJECT leaves the transaction open for
`finish fail`.

If a worker errors or fails to return a manifest, this sid failed before apply: skip
the `apply-finish` call and roll the sid back via `finish fail` (Step 8's failure path).

## Step 8 — `apply-finish`: apply every manifest + central join + single commit (or `finish fail` on a pre-apply error)

**The pre-apply confirmation for this run was already taken at Step 3 (batch head).** Do
NOT ask again here — that is the point of hoisting it: one question governs the sweep. If
it was cancelled, the loop never started.

When every cluster's worker returned a manifest (Step 7), run the driver's compound
`apply-finish` verb once for this sid, passing one `--manifest` per cluster in ordinal
order. When `clusters` is `[]`, pass no `--manifest` at all: the verb accepts none only for
an empty plan and then commits with 0 pages, while a call with no manifests against planned
clusters is rejected (`manifest_count`). The verb reads `planned_clusters` + the budget (`max_count`/`max_bytes`) from the
`.llmwiki.txn` sidecar (you thread no state), maps the origin (`fe_b_prime` → `"derived"`),
verifies F2 (manifest count == planned cluster count, and each manifest's `rel_path`s ⊆ its
planned cluster) and adds back, at the end of the page under `## Earlier dated lines`, any
line starting with a date that an existing page has and its replacement lacks, before any
write, then stages every manifest through
`write_tool.WriteSession` under the held lock (each write journaled) and — on full success —
performs the central join (index regenerate, log append with the FE-B' prefix, ledger append
of the novel turn-content-hash entries last) and the single `commit`, releasing the lock and
deleting the sidecar:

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

`$ORIGIN` is the `fe_b_prime` value from `begin`'s JSON; each `--manifest` is a Step 7
manifest file, listed in cluster-ordinal order (`--manifest` position == ordinal). Do not
pass `expected_pages`: `apply-finish` proves every planned cluster ran from
`planned_clusters` (C2). `--title` threads into the log title exactly as the granular
`finish --title` did.

- **Success** (exit 0) → stdout `{"clusters":[{"ordinal":N,"written":[rel_path,...]},...],"committed":true}`
  (the journal was discarded, and the session's novel turns are now owned in the ledger).
  Count `succeeded`; report the one status line (pages written). With an empty plan the
  stdout is `{"clusters":[],"committed":true}`; report `0 pages (turns recorded as filed)` (a
  plain run does not offer those turns again, a `--refile` run does).
  If stderr has `CARRIED history <page> <n> of <m>` lines, add them to the report: the
  update left out <n> of that page's <m> dated lines and the engine put them back under
  `## Earlier dated lines`. When <n> equals <m>, say that the update kept none of that
  page's dated lines.
- **REJECT** (exit non-zero) → stderr `REJECTED <gate> <reason>` + stdout
  `{"rolled_back":true}`. `apply-finish` has ALREADY rolled this sid back (journal replayed:
  created files incl. orphan raw removed, modified files restored, ledger append reverted)
  and released the lock — so do NOT also call `finish`. Count `failed`, report the gate, and
  continue the loop. NEVER bypass or retry around the code gate. Gates: `budget` (count /
  total-size overflow → the human gate), `manifest_count` / `cluster_pageset` (an F2
  ordinal/page-set mismatch), `page_frontmatter` (unsupported header structure or
  non-scalar root axes), `transaction_metadata` (missing/invalid transaction origin,
  CLI origin mismatch, or projection doc_type other than transcript), or
  `cross_namespace` / `path` / `protected` / `absolute` / `traversal` (an illegal target — a derived-origin edit outside `wiki/derived/` (D20), a
  target outside `wiki/`, `SCHEMA.md`/`.llmwiki`/`raw/`, or an absolute/`..` path).

**Pre-apply failure path — `finish fail`.** When a sid failed before you could run
`apply-finish` (a Stage1/Stage2 error, or a `plan-fanout` budget gate), the transaction is
still open, so roll it back explicitly. (A `begin` error is NOT routed here — see Step 4:
`begin` already rolled back and released the lock itself on failure, so report its stderr
only and do NOT call `finish` for a `begin` error.)

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest finish \
  "$WIKI_ROOT" fail
```

The driver prints `{"rolled_back": true}` (journal replayed, lock released, sidecar
deleted). Count `failed`, report the rollback, and continue the loop. (The granular
`finish` verb — and its `--expected_pages` flag — remain for this failure path and for
direct/legacy callers; the success/commit path is owned by `apply-finish`.)

This is the single file-journal transaction the invariant promises for this one
session: `begin` opened it before the front-end, the lock was held across both LLM
stages and the page writes, and the closing verb performs exactly one of `commit`
(`apply-finish` success) / `rollback` (`apply-finish` REJECT, or `finish fail` on a
pre-apply error) before `release_lock` — all inside the driver, with no transaction state
ever threaded by you. The loop (Step 3) repeats this whole `begin → … → apply-finish` cycle
once per sid, yielding N independent per-session transactions — not one transaction spanning
the batch — after which you return to Step 3 for the next sid or emit the final summary.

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
