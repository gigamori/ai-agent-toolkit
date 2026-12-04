---
name: wiki-file
description: File the latest exchange of the conversation you are having right now into the active wiki — by default the last 1 exchange, `--last=<N>` for the last N, or `--whole-session` for every turn not filed yet, whose proposed pages are shown for your approval before anything is written; `--refile` shows Stage1 again the turns of this session that an earlier run already recorded as filed. What gets written is articles about the subjects the conversation dealt with (approved decisions, checked findings and dated events; what is left to do or still open is not written). Runs the same 2-stage extract→apply core as /wiki-ingest-docs. Fixes the source to the RUNNING session id, `--kind=fe_b_prime`, and `--cutoff=last-user` (the invocation itself is an instruction, not payload); free text after the command NARROWS what is recorded (with `--whole-session`, also which turns are filed). For a 3rd-party document use `/wiki-ingest-docs`; for OTHER sessions' logs use `/wiki-ingest-sessions`. Explicit write-bearing skill (hook-independent). Usage `/wiki-file [--last=<N> | --whole-session] [--refile] [--root <path>] [narrowing text]`.
disable-model-invocation: true
allowed-tools: Bash(uv run --script *), Agent, AskUserQuestion, Write
---

# /wiki-file

Arguments: `$ARGUMENTS`

You are the filing orchestrator for the RUNNING session. This is
the pipeline `/wiki-ingest-docs` runs, with the source fixed to the running session:
there is no new pipeline, front-end, driver verb, ledger, or transaction behavior here
— only a source you do not ask the user for. Unlike `/wiki-ingest-docs`, whose sweep
code runs the verbs, you run them yourself, below. You do not run the deterministic
envelope yourself; the `ingest_driver.py`
CLI owns it (config resolution, the single file-journal transaction, the FE-B'
projector front-end, redaction, the turn-content-hash ledger dedup, the central join,
index/log). Your job is to call the driver's verbs in order and dispatch the two LLM
stages to subagents in between. You do not author wiki page content yourself — the
Stage2 apply-worker authors it and returns a page manifest; you pass that manifest
through the driver's compound `apply-finish` verb (E3), where the allowlist write tool
(`write_tool.WriteSession`) gates every page write and, on success, the same verb
performs the central join + single commit.

Three things are FIXED and are never taken from `$ARGUMENTS`:

| fixed | value | why |
|---|---|---|
| source | the running session's own sid | the user should not have to know their session id |
| `--kind` | `fe_b_prime` | the source is a cc session log; this also means the driver's `.jsonl` auto-kind gate is never reached |
| `--cutoff` | `last-user` | your own invocation turn is an INSTRUCTION about the wiki, not conversation content (D6) |

`$ARGUMENTS` is never a path, and the three values above are never taken from it. It may
carry `--last=<N>`, `--whole-session`, `--refile` and `--root <path>`; what remains after
removing them is the narrowing text (Step 0). Filing is incremental by construction: the
turn ledger drops every turn a prior run already owns, so re-running this command
files only what is new. The ledger records that a turn was shown to Stage1 once, not that a
page came out of it. `--refile` is how the user shows this session's own turns to Stage1
again when an earlier run recorded them as filed and nothing, or too little, was written:
it is passed to `begin` as it is, and it re-presents only the turns this session owns in the
ledger, never a turn another session owns.

## THE ONE UN-DROPPABLE INVARIANT (read first, never bypass)

> The whole ingest is ONE file-journal transaction (git-independent; supersedes
> D21), and that transaction is owned **entirely by `ingest_driver.py`**, not by
> you. `begin` `acquire_lock`s `.llmwiki.lock` THEN checkpoints (opens the
> write-ahead undo journal `.llmwiki.txn.d/`) BEFORE the front-end; `finish`
> performs exactly ONE `commit` (discard the journal, success) or `rollback`
> (replay it, fail) and always `release_lock`s. Between them the transaction state
> lives on disk in the `.llmwiki.txn` sidecar — you NEVER thread the journal dir,
> budget, lock handle, or fe-hash yourself; you pass the driver only the opaque
> `<root>` (plus `<source>` to `begin`, the `txn` token that `begin` printed as `--txn` to
> every later `plan-fanout`, `apply-finish` and `finish`, the per-cluster manifests to `apply-finish`,
> and — only on a pre-apply stage failure — a `fail` outcome to `finish`).
> Every byte still passes through `write_tool.WriteSession` inside the
> `apply-finish` verb YOU run over the workers' returned manifests (the verb
> journals each write); NEITHER LLM stage has a write tool — the Stage2
> apply-worker authors a manifest only (`tools: Read`), and Stage1 — which alone
> reads the untrusted raw source — likewise has **no write tool at all**
> (`tools: Read`). Trust is decided by *location* (`wiki/` vs `wiki/derived/`),
> not by the LLM. No git is invoked anywhere. (driver-plan §2/§3; design
> D17/D19/D20/D23; gitless-journal-transaction.md.)

If any step would write a wiki page outside the Stage2 allowlist tool, or would have
you thread transaction state by hand (other than that `txn` token), STOP and report
`[BLOCKED: write outside transaction/allowlist]`.

> **Model requirement — do not run on a lightweight/minimal model.** This skill is a
> multi-stage orchestration (`begin` → Stage1 extract subagent → Stage2 apply subagent →
> `apply-finish`). A lightweight or minimal model tends to drop the Stage2 apply dispatch, or
> mistake the raw Stage1 blob for finished pages, or skip the `apply-finish` call — any of which
> leaves the transaction **open** (a stale `.llmwiki.lock` / `.llmwiki.txn` with no pages
> written; see the section "Transaction-residue rule — stop and report" at the end). Run it on a capable model.

> **Execution discipline — run the cycle yourself, one driver call at a time.**
>
> - **NEVER delegate the cycle.** YOU execute it directly; do NOT hand it to a
>   general-purpose subagent. The ONLY Agent-tool dispatches are the two declared stage
>   workers (`llm-wiki:wiki-ingest-extract`, `llm-wiki:wiki-ingest-apply`).
> - **NEVER script the cycle.** No bash/python/PowerShell batch scripts wrapping the
>   driver verbs. One driver verb = one Bash invocation.
> - **NEVER parse driver stdout with tools.** No `jq` / `ConvertFrom-Json` / improvised
>   parsers — deterministic extraction is code-owned by the driver verbs and the stdout JSON
>   is deliberately small (E1); read the fields you need directly.
> - **NEVER hand-clear a stuck transaction.** Never delete or move a residual
>   `.llmwiki.lock` / `.llmwiki.txn` / `.llmwiki.txn.d`, and never `rm -f` it. A lock-held
>   `begin` error and every other transaction-residue signal are handled only as the
>   section "Transaction-residue rule — stop and report" (at the end) says.

## Step 0 — Resolve the wiki root and the session id

The wiki root is resolved, not assumed to be the CWD. Resolve it via
`wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit
`--root <path>` from `$ARGUMENTS` as the top override (Q4) — parse and strip it before
taking the range flag and the narrowing text (Step 0a) from the rest of `$ARGUMENTS`.

Capture the running session's own id as `SID` via the `${CLAUDE_SESSION_ID}`
skill-template substitution (the harness replaces this placeholder with the literal
session id before you see this text — it is not an OS env var). `SID` is BOTH the
resolver's session-aware pj fast-path input (`--sid`, so it does not degrade to a
mtime-latest scan that can cross-talk between concurrent sessions) AND this command's
ingest source:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki resolve-root --sid "${CLAUDE_SESSION_ID}"
```

Add `--root <path>` to the command when the user passed one. Each command runs in a
fresh shell, so no variable carries over to the next one: in the commands below,
`$WIKI_ROOT` stands for the root printed on line 1, `$WIKI_SCOPE` for the scope on
line 2, and `$SID` for this session's id (`${CLAUDE_SESSION_ID}`). Write those values
into each command.

The `resolve-root` verb prints ONE VALUE PER LINE on stdout — `<root>` on line 1,
`<scope>` on line 2. If it exits non-zero (`NO-WIKI`), no wiki resolved — report that
this skill requires an active wiki (pass `--root <path>` or run from a wiki root) and
STOP. Before acting, show the user the resolved root and scope (e.g.
`active wiki: <root> (scope: pj|workspace|cwd|child|prompt)`).

## Step 0a — Range and narrowing: which of the two flows this run takes

After stripping `--root`, take `--refile` (a bare flag with no value; when it is present,
Step 1 writes the `--refile` line) and then the range flag from `$ARGUMENTS`.
`--refile` combines with every range flag and with FLOW B. The range flag is one of:

- no range flag → `EXCHANGES=1`: the default is the last 1 exchange;
- `--last=<N>` (N a positive integer) → `EXCHANGES=<N>`;
- `--whole-session` → `EXCHANGES` stays empty and every turn not filed yet is in range (with
  `--refile`, every turn of this session is in range, the ones already filed included).

If both `--last=<N>` and `--whole-session` are given, stop before `begin` and report that
they exclude each other. An exchange starts at a human utterance in this conversation and
runs to just before the next one; the code finds the starts (Step 1), you do not count.

What remains in `$ARGUMENTS` after the flags is the narrowing text.

- **`--whole-session` with narrowing text → FLOW B (Step 0b).** The user is scoping which
  turns of the whole session to file (e.g. `retry-policy の議論だけ`). This needs a turn
  list you can filter, so extract it with code first and then REMOVE entries.
- **Every other case → FLOW A.** Go straight to Step 1 with no `--turns`. Narrowing text, if
  any, is only CONTEXT for Stage1 (Step 2) and never removes an input turn. The projector
  extracts this session itself. No LLM is in the turn-selection path at all.

Narrowing NEVER switches pipeline: both flows are FE-B' with the same ledger and the
same raw-transcript snapshot. A page name the user mentions in the narrowing text is
context for the stages, not a routing decision.

### Step 0b — FLOW B only: code-extract, then DROP entries

Call the read-only `project-batch` verb for this one sid. It opens no transaction (no
lock, no checkpoint, no sidecar) and writes only outside the wiki root:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest project-batch \
  "$WIKI_ROOT" "$SID" --kind=fe_b_prime
```

It prints `{"out_dir": <temp dir>, "turns": {<sid>: <path>}, "scanned": 1}`. Capture
`out_dir` (for cleanup in Step 7) and `turns[$SID]` as `$TURNS_PATH`.

Now edit `$TURNS_PATH` — under exactly two rules:

> **(1) You may DELETE whole entries from the `turns` array. You may not change anything
> else** — not a character of any surviving entry's `role`, `projected_text`, `hash`,
> `uuid`, `ts`, `speaker`, or `speaker_check`, and not the file's `sid` / `origin` fields.
>
> **(2) NEVER delete anything from the LAST USER-ROLE entry onward.** That entry is your
> own `/wiki-file` invocation turn and it is the cutoff's anchor (D13): `begin` drops the
> last user-role turn and everything after it. Delete the anchor and the cutoff lands on
> the user's last real turn instead, silently removing the very content this run exists
> to file. Narrow from the FRONT and the MIDDLE only.
>
> Count from the last USER entry, NOT from the end of the file: your own narration is
> flushed to the log mid-turn, so the file's literal last entries are usually
> `assistant` records that came AFTER the invocation. Guarding only "the last entry"
> guards the wrong record.

Rule (1) is enforced in code, not by your care: `begin` re-computes every surviving
entry's hash from its own role+text and REFUSES the whole ingest on any mismatch (D14).
An entry therefore survives byte-for-byte or the run fails — you cannot rewrite,
summarize, merge, or invent a turn through this channel. If you find yourself wanting
to edit text, the answer is to delete that entry instead.

Rule (2) is NOT code-enforced — a turn list is a legitimate shape either way, so the
driver cannot tell a deliberate tail-trim from this mistake. Check it before you write
the file: find the LAST entry whose `role` is `user`, and keep it plus everything after
it. (It usually looks EMPTY: D7 strips the `/wiki-file` line at extraction, so its
`projected_text` is `""`. An empty trailing user entry is the anchor, not junk — do not
"tidy" it away.)

Deleting is not destructive: a dropped turn is never filed, so it never enters the
ledger, and a later `/wiki-file --whole-session`, or a `--last=<N>` reaching back to it, can
still file it.

## Step 1 — `begin`: open the transaction, project, normalize, declare

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest begin \
  "$WIKI_ROOT" "$SID" \
  --kind=fe_b_prime \
  --cutoff=last-user \
  --exchanges="$EXCHANGES" \
  --refile \
  --turns="$TURNS_PATH" \
  --write_mode="$WRITE_MODE" \
  --apply_fanout_k="$APPLY_FANOUT_K"
```

The last five lines are optional: write each one only when it applies (the rules follow),
with its value filled in.

`--turns` is present in FLOW B only. `--refile` is present only when the user passed it.
`--exchanges` is present unless `--whole-session` was
given: `begin` keeps only the last `EXCHANGES` exchanges, counted after the cutoff and
before the ledger diff. `--cutoff=last-user` is passed in BOTH flows: it
drops the last user-role turn and everything after it — chosen by ROLE and ORDER only,
never by the turn's text, so the invocation turn anchors the cut even when D7 has left
it empty (Step 0b rule (2)) — which is this very invocation and the narration that
follows it. Note what this does NOT cost
you: the previous turn's assistant answer is before your invocation, so it IS filed.
Only this run's own report is never captured — and the next `/wiki-file` picks up
anything after the cutoff that is still worth keeping.

Do NOT pass `--doc_type`: the FE-B' code floor pins `doc_type: transcript`.

From the printed JSON capture: `declaration`, `raw_rel_path`, `stage1_blob_path`,
`catalog_path` (the absolute path of the list of the pages that already exist and that
Stage1 can update; `begin` writes it next to the Stage1 blob),
`origin` (always `fe_b_prime` here), `doc_type` (always `transcript`), `max_count`,
`max_bytes`, `apply_fanout_k`, `dedup_noop`, `ledger_skipped`, `refiled`, `reused_raw`, `redaction_flags`,
`txn` (this run's transaction token).

Keep `txn` as `$TXN` and pass it as `--txn="$TXN"` to every later `plan-fanout`, `apply-finish`
and `finish fail` call of this run. Take the value from THIS `begin`'s JSON: never reuse an
earlier run's `txn`, and never read it from `.llmwiki.txn` or `.llmwiki.lock`. A driver verb that
exits 64 and names `--txn` was called without it: repeat that same call with `--txn="$TXN"`.
`txn` is `null` only when `dedup_noop` is `true`, which opens no transaction.

Then:

- State the range in one line. By default and with `--last`: `Scope: the last <N> exchange(s) —
  pass --whole-session to file the whole session.` With `--whole-session`: `Scope: the whole
  session (turns not filed yet).` With `--refile` add: `Refile: the turns of this session that are
  already filed are shown to Stage1 again.`
- Echo every `declaration` line verbatim (D5 — the resolved-value announcement precedes
  all stages). If `write_mode` resolved to `implicit`, announce loudly that per-apply
  confirmation is skipped.
- **Surface `redaction_flags`** so the human gate sees what the FE redacted.
- **Surface `ledger_skipped`** — the number of turns already owned by a prior filing.
  On a re-run this is how the user sees the run was incremental rather than a no-op.
- **With `--refile`, surface `refiled`** — the number of turns this session already had in the
  ledger that Stage1 will see again (`ledger_skipped` then counts only turns another session
  owns). If `reused_raw` is `true`, say that the raw of an earlier filing is this run's input
  again and that nothing new was written to `raw/`.
- Do NOT narrate the `cutoff_dropped` count. The cut is expected, not an event: this
  command always stops before its own invocation turn, and that is already stated in
  the skill's description above. A per-run number is not actionable — its value tracks
  how much harness narration happened, not anything the user did.
- **If `dedup_noop` is `true`** (under `--refile` only when no turn of this session was shown
  again, `refiled` 0; otherwise a refile keeps the transaction open on the existing raw):
  nothing new to file since the last run; when `--refile` was not given, mention that
  `--refile` shows the turns of this session to Stage1 again. Report that and
  STOP — `begin` returned `auto_closed: true`, having already rolled back and released
  the lock itself, so do NOT call `finish` (there is no sidecar) and do NOT dispatch the
  stages.

If `begin` exits non-zero, report its stderr and stop:
- "not a wiki root" → this skill requires an active wiki.
- `extract: cc session file not found for sid …` → no CC log universe holds `<SID>.jsonl`,
  so there is nothing to project (FLOW A only — FLOW B passes `--turns` and does not
  re-scan). Nothing was locked or written. Re-check the `${CLAUDE_SESSION_ID}` substitution
  (and `$CLAUDE_CONFIG_DIR` if the corpus lives outside `~/.claude`); do NOT retry with a
  guessed sid.
- `config-inconsistency:` → the consistency invariant (`apply_fanout_k ≤ max_count`) was
  violated; nothing was locked or written.
- a `--turns` hash-check failure (FLOW B) → an entry was EDITED, not merely dropped.
  Nothing was locked or written. Redo Step 0b's filtering with deletions only.
- a lock-held error (`.llmwiki.lock already held`) or `stale-journal:` → transaction
  residue; follow the section "Transaction-residue rule — stop and report" (do not retry
  `begin`).

## Step 2 — Stage1 EXTRACT (no write tool; untrusted read)

Dispatch via the Agent tool with `subagent_type: llm-wiki:wiki-ingest-extract` (the
`llm-wiki:` namespace is **required** — a bare `wiki-ingest-extract` can shadow-resolve
to an incompatible user-level agent that holds no working tools, silently yielding a
`tool_uses: 0` extraction). It is the only place the untrusted raw body is read, and it
has **no write tool** (`tools: Read`).

Instruct it to Read the raw artifact at `$WIKI_ROOT/<raw_rel_path>` — the projected
transcript. Pass `doc_type=transcript` and instruct it to honor the pinned type and
skip classification (the FE-B' code floor). Pass `catalog_path` from `begin`'s JSON too.
Pass the user's narrowing text, if any, as
CONTEXT for what matters in this conversation — it reaches the stages through
`$ARGUMENTS`, a channel independent of the transcript, which is why Step 1's cutoff
loses nothing. It tells Stage1 what matters; it does not override Stage1's distillation
rules.

**Tier (#2).** `origin` is `fe_b_prime`, so instruct Stage1 to propose every affected
page's `rel_path` under `wiki/derived/…` (the DERIVED tier). The driver enforces this in
code — `plan-fanout` rejects a proposal whose touched pages leave `wiki/derived/`, and
the Stage2 write gate (D20) admits only that prefix — so proposing the correct tier is
load-bearing, not cosmetic.

End the instruction to Stage1 with this sentence: "Before returning, reread each proposed
line as a reader who has not seen this conversation."

Stage1 returns a single JSON object — `{"touched": [rel_path, …], "edits": [{rel_path,
op, title, summary, proposal}, …], "contradictions": […], "doc_type": …}` (its agent-def Step 3
contract; a prose/Markdown blob makes `plan-fanout` fail `neither a file nor JSON`).
**Write it once**, exactly as returned, to the absolute `stage1_blob_path` from `begin`'s
JSON — **use that path verbatim; do not reconstruct a temp path yourself** (#1). Call it
`$STAGE1_BLOB_PATH`. From here the blob is passed by path only, never re-inlined.

## Step 3 — Decide fan-out (touch-count vs K; D23)

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest plan-fanout \
  "$WIKI_ROOT" "$STAGE1_BLOB_PATH" --txn="$TXN"
```

Always call it, even when the touched count is ≤ K (D-COV: a single-cluster run still
needs its ordinal for the C2 dispatch check). Clustering is code, not LLM (F6). The
driver persists the plan to the sidecar and prints `{"clusters": [[rel_path, ...], ...],
"manifest_paths": [<absolute path>, ...], "preview": [{"rel_path", "exists", "title",
"summary"}, ...]}`, each cluster ≤ K, `manifest_paths[i]` aligned to `clusters[i]`. The
0-based index of each cluster is its ordinal; keep the workers and manifests in that
order. `preview` lists, in plan order, the pages that can be written; `exists` is decided
by the code from the file system (never from Stage1's `op`). Step 3a and Step 5 use it.

**An empty plan.** If `plan-fanout` returns `"clusters": []`, Stage1 proposed no page.
Dispatch no Stage2 worker (skip Step 4); Steps 3a, 5 and 6 say what follows.

## Step 3a — Whole-session preview, before Stage2 (`--whole-session` only)

On `--whole-session` only, and after `plan-fanout`, show the pages Stage1 proposes and get
the user's approval before Stage2 runs. The transaction is open while you ask. The
question does not depend on `write_mode`: `write_mode=implicit` does not skip this preview.
In exchange, Step 5 is not asked on this run. By default and with `--last` this step is
skipped and Step 5 stays as it is.

Show one line per element of `preview`: whether the page is NEW or overwrites an existing
page (`exists`), its `rel_path`, its title and its summary; show `(none)` for an empty
title or summary. If `preview` is empty, say instead that no page was proposed: if the
user approves, the turns of this session in range are recorded as filed and a plain
`/wiki-file` does not offer them again (`--refile` does); if the user cancels, nothing is recorded.

Ask one question with the choices `Yes, write these pages` and `No, cancel`. If your
environment gives you a tool for asking the user multiple-choice questions, ask with that
tool. If it does not, do NOT ask in the chat — the transaction is open — and take Step 6's
`finish fail` path, reporting that `--whole-session` needs an interactive session. A run
that cannot answer (`claude -p` and the like) does the same; for unattended ingestion
report that `/wiki-ingest-sessions` is the command to use.

- Approved (`Yes, write these pages`, or a free-text answer that plainly approves) → Step 4
  (skipped when `clusters` is `[]`), then Step 6. Do not ask Step 5.
- Everything else cancels: `No, cancel`, an answer that does not plainly approve, an answer
  that adds conditions or corrections ("drop the second page", "change the title"), the
  question closed without an answer, or the question tool failing. Cancelled → Step 6's
  `finish fail` path. Nothing is written and no turn is owned. Do NOT re-ask or retry
  around a cancel.
- To change what is filed, the user runs the command again with narrowing text
  (`/wiki-file --whole-session <narrowing text>`); say so in the report. Do not let the
  user pick or edit pages inside the preview.

## Step 4 — Stage2 APPLY (workers author manifests; you collect them)

Dispatch with `subagent_type: llm-wiki:wiki-ingest-apply` (the `llm-wiki:` namespace is
**required**), one per cluster (none when `clusters` is `[]`). The worker has **no write tool**
(`tools: Read`): it authors each page's content and returns — as its **final response
text, and nothing else** — a page manifest, a JSON array `[{"rel_path": ...,
"content": ...}]` with one object for every `rel_path` of its cluster that has an `edits`
entry and no other (never `[]` for a cluster whose `rel_path`s have `edits` entries; a page it
cannot ground in an `edits` entry is left out, not invented — the code then rejects the run). Its only input is the Stage1
proposed-edits blob (or one cluster of it) — **never the raw untrusted source** (the
quarantine seam, D17).

Pass each worker: `$STAGE1_BLOB_PATH`, this cluster's `rel_path` list,
`origin: fe_b_prime` (→ derived tier), and `$WIKI_ROOT`, so that it can Read the existing
page at `<wiki root>/<rel_path>` for each `rel_path` of its cluster — only the pages of its
own cluster, nothing else under the wiki root. Save each returned manifest verbatim to
`manifest_paths[ordinal]` (the code-authored path from Step 3 — do not construct one).
Collect the ordered list of manifest paths for Step 5. Apply nothing here.

The manifest remains verbatim. Code sets root `provenance: derived`,
`derived_origin: cc-log` and `doc_type: transcript` on every new or updated page
from the transaction sidecar before the dated lines are added back and the budget
is checked, including those three lines in the byte budget. Other header lines and
body bytes are preserved;
untouched pages are not backfilled. Do not transform the manifests yourself.

If a worker errors or fails to return a manifest, this run failed before apply: skip
`apply-finish` and roll back via `finish fail` (Step 6's failure path).

## Step 5 — Pre-apply confirmation (D5; skip only on `write_mode=implicit`, or after Step 3a)

**On `--whole-session`, skip this step**: Step 3a already took the approval, and a second
question over the same pages would add no decision.

**Otherwise, when `write_mode` resolved to `explicit`** (the template default — so this is
the normal path, not an edge case), ask before any page is written — one multiple-choice question with
the choices `Yes, file it` and `No, cancel`, showing the page list drawn from the Step 4
manifests. List every `rel_path` you are about to write, and for each say whether it is a
NEW page or overwrites an existing page, as the `exists` value of its `preview` entry from
Step 3 says. This is the point of the gate: the user asked to
file, but never chose which pages get created — this is where LLM-authored content becomes
visible before it lands.

When `clusters` is `[]` there are no manifests, so show no page list. Ask the same question
and say that no page will be written and that the turns of this range will be recorded as
filed and a plain run does not offer them again (`--refile` does). Add this sentence: "If what you want filed was approved or
described in an earlier exchange, cancel and run /wiki-file --last=<N> with N reaching that
exchange." Approved → Step 6 with no manifest. Cancelled → Step 6's `finish fail` path.

If your environment gives you a tool for asking the user multiple-choice questions, ask
with that tool. If it does not, do NOT ask in the chat — the transaction is open — and take
the non-interactive carve-out below.

Proceed only on explicit approval: the user picks `Yes, file it`, or a free-text answer to
the question plainly approves this. Anything else cancels: `No, cancel`, an answer that
does not plainly approve, an answer that adds conditions, the question closed without an
answer, or the question tool failing.

- Approved → run Step 6.
- Cancelled → run Step 6's `finish fail` path. Nothing is written, the journal is replayed
  and the lock released. Report the rollback. Do NOT re-ask, re-word, or retry around a
  cancel.

**When `write_mode` resolved to `implicit`**, skip the question — you already announced at
Step 1 that per-apply confirmation is skipped — and go straight to Step 6. If `clusters`
is `[]`, add this sentence to your report: "These turns are now recorded as filed and a plain
run will not offer them again, so a decision approved here whose content sits in an earlier
exchange is filed next time only with --refile --last=<N> covering both."

Two carve-outs, both deliberate:

- `llm-wiki:` marker-driven operations are exempt from EVERY confirmation path including
  this one (M-d) — but no marker reaches this skill, so the exemption never fires here. The
  Step 3a preview is not exempted either: `--whole-session` has no `write_mode=implicit`
  override.
- **A non-interactive run cannot answer this question.** `claude -p` and any other
  print-mode / automated caller has no way to reply, and the transaction is OPEN with the
  lock held while you wait — stalling here strands it exactly like a missed closing verb.
  If you cannot ask, do NOT guess an answer and do NOT proceed to write: take Step 6's
  `finish fail` path and report that the run needs either an interactive session or an
  explicit `write_mode=implicit` override. Automated callers must pass
  `write_mode=implicit` deliberately.

## Step 6 — `apply-finish`: apply the manifests + central join + single commit

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest apply-finish \
  "$WIKI_ROOT" fe_b_prime --txn="$TXN" \
  --manifest "$MANIFEST_0" --manifest "$MANIFEST_1" ... \
  --title="$TITLE"
```

Write the `--title` line only when there is a title.

When `clusters` is `[]` the call has no `--manifest`:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest apply-finish \
  "$WIKI_ROOT" fe_b_prime --txn="$TXN" \
  --title="$TITLE"
```

Each `--manifest` is listed in cluster-ordinal order (position == ordinal). When `clusters`
is `[]`, pass no `--manifest` at all: the verb accepts none only for an empty plan and then
commits with 0 pages, while a call with no manifests against planned clusters is rejected
(`manifest_count`). Do not pass `expected_pages`: `apply-finish` proves every planned cluster ran from `planned_clusters`
(C2). The verb reads the plan + budget from the sidecar (you thread no state), verifies
F2 (manifest count == planned cluster count, each manifest's `rel_path`s == its planned
cluster: none outside it and none of it left out) and adds back, at the end of the page under `## Earlier dated lines`, any line
starting with a date that an existing page has and its replacement lacks, before any
write, stages every manifest through `write_tool.WriteSession` under
the held lock, and — on full success — performs the central join (index regenerate, log
append) and the single `commit`.

- **Success** (exit 0) → stdout
  `{"clusters":[{"ordinal":N,"written":[rel_path,...]},...],"committed":true}`. Report
  the written pages, plus the `ledger_skipped` count from Step 1 so an incremental run
  reads as incremental. Under `--refile` also report `refiled` and, when `reused_raw` is
  `true`, that the existing raw was reused. With an empty plan the stdout is `{"clusters":[],"committed":true}`;
  report `0 pages (turns recorded as filed)`. If stderr has
  `CARRIED history <page> <n> of <m>` lines, add them to the report: the update left out
  <n> of that page's <m> dated lines and the engine put them back under
  `## Earlier dated lines`. When <n> equals <m>, say that the update kept none of that
  page's dated lines.
- **REJECT** (exit non-zero) → stderr `REJECTED <gate> <reason>` + stdout
  `{"rolled_back":true}`. `apply-finish` has ALREADY rolled back and released the lock —
  do NOT also call `finish`. Report the gate. NEVER bypass or retry around the code gate.
  Gates: `budget` (count / total-size overflow → the human gate), `manifest_count` /
  `cluster_pageset` (an F2 mismatch: a page outside the cluster, or a planned page the worker
  left out — report that nothing was written and no turn was recorded, and which
  `rel_path`s the reason names), `page_frontmatter` (unsupported header
  structure or non-scalar root axes), `transaction_metadata` (missing/invalid
  transaction origin, CLI origin mismatch, or projection doc_type other than
  transcript), or
  `cross_namespace` / `path` / `protected` / `absolute` / `traversal` (an illegal target —
  for this origin, anything outside `wiki/derived/`).

**Pre-apply failure path — `finish fail`.** When the run failed before `apply-finish` (a
Stage1/Stage2 error, or a `plan-fanout` budget gate), the transaction is still open:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest finish \
  "$WIKI_ROOT" fail --txn="$TXN"
```

The driver prints `{"rolled_back": true}` (journal replayed, lock released, sidecar
deleted). Report the rollback. (A `begin` error is NOT routed here — `begin` already
rolled back and released the lock itself.)

## Step 7 — FLOW B only: clean up the temp dir

If Step 0b ran, delete its temp dir with the driver verb — code owns the deletion (C3):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest project-batch-cleanup \
  "$OUT_DIR"
```

Run it on both the success and failure paths (the temp turn JSON is pre-redaction).
Never `rm -rf` the directory yourself.

## Transaction-residue rule — stop and report

This rule outranks everything else in this skill: the failure-continue handling, the `finish fail` path, the REJECT handling of `apply-finish` and anything a `sweep-next` action says. It also outranks any recovery the driver's own message suggests, such as running `abort` or running `begin` again. "Item" below means whatever one transaction covers in this run: a file, a session, or the whole run.

**Signals.** Any one of these is transaction residue, not the failure of one item:

- (a) `begin`, `sweep-start` or `sweep-next` (which runs `begin`) exits 2 and prints `.llmwiki.lock already held` or `stale-journal:` on stderr, or `sweep-next` returns the action `stopped` for one of them.
- (b) A later driver verb for the same item (`plan-fanout`, `apply-finish` or `finish`, or `sweep-next`, which runs them) exits 2 and prints `no .llmwiki.txn sidecar`, `REFUSED no-journal` or `lock ownership mismatch` on stderr, or `sweep-next` returns the action `stopped` for one of them.
- (c) `.llmwiki.lock`, `.llmwiki.txn` or `.llmwiki.txn.d/` remains in the wiki root while no new page was written, seen before this run's first `begin` (or `sweep-start`) or after an item's closing verb has returned.

**What a signal means.** (a) Another ingest is running against this wiki root, or an earlier run was interrupted. (b) This item's transaction was closed outside this run, or another ingest holds the lock. (c) An interrupted run left residue, or an ingest is running. In every case you cannot tell whether the residue is yours.

**What you do.**

- Do NOT run `ingest abort`, do NOT call `finish fail`, and do NOT retry `begin` or start the sweep again.
- Do NOT delete or move `.llmwiki.lock`, `.llmwiki.txn` or `.llmwiki.txn.d/`.
- Stop the whole run. If you are processing several items, do not start the next one. A `stopped` action means the code has already stopped the sweep and removed its temporary directory: show its `report`, which holds the results so far, the number of items left untouched and the reason.
- Report the wiki root, the stderr line(s) that triggered the stop, and the results so far.
- Before stopping, do only the exit handling that leaves the wiki root untouched, and only if this skill has it: write the run summary (the counts so far, the number of items left untouched, and this signal as the reason for stopping) and remove temporary directories.

**Operator recovery.** The operator, not the orchestrator, recovers. First confirm that no other session or process is ingesting into this wiki root, and that the session that opened the transaction is not waiting between verbs or for an answer. Then run `abort` without a token:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort "$WIKI_ROOT"
```

When the root holds an open transaction this changes nothing: it exits 2 and prints the transaction's token, origin, source, start time and the time of its last recorded stage. If those facts describe a transaction that is really abandoned, name it:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort "$WIKI_ROOT" --txn="<token printed by the first call>"
```

`abort` also exits 2, changing nothing, while one of the verbs that mark their work (`plan-fanout`, `finish`, `apply-finish`, `ingest-apply`) is running on the transaction (or, with no sidecar, while the process that owns the lock is running); `sweep-start` and `sweep-next` leave no such mark. A pid that is not running but still blocks it is released with `--not-running=<pid>`. `abort` cannot tell whether a session that is between verbs or waiting for an answer will come back; naming `--txn` is the operator's statement that it will not. Residue with no sidecar (an interrupted `begin`) needs no token once its process is gone. Then run this skill again. Never clear residue by hand (`rm -f` and the like); `abort` is the only recovery.

⟦INGEST-DISCIPLINE⟧ Before every driver call, re-confirm: no delegation, no wrapper scripts, no stdout-parsing tools, no manual lock removal — one verb, one Bash invocation.
