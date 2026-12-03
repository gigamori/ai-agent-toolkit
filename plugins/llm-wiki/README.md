# llm-wiki

A Claude Code plugin that maintains an **LLM-curated wiki**: it ingests sources into Markdown pages, answers questions grounded in those pages, and lints the wiki graph. The plugin is the **immutable engine** (D1) — it ships the ingest / query / lint procedures plus the wiki-contract **schema templates** a per-wiki repo is initialized from. It never rewrites a wiki's contract. Each wiki is a separate, per-wiki repo holding its own schema / index / log / raw / pages, which co-evolve.

[日本語版 README はこちら](README_ja.md)

> **New to llm-wiki?** Start with the **[User Guide](USER_GUIDE.md)** — a task-oriented walkthrough with diagrams. This README is the full reference (commands, settings, safety model, design rationale).

## What it solves

Notes and decisions scatter across chats, command outputs, and session logs. llm-wiki normalizes any of those into immutable `raw/` artifacts, then has the LLM author and update wiki pages from them under hard code-enforced safety boundaries: untrusted source reading is separated from page writing, every write passes an allowlist gate, and the whole ingest runs as a single file-journal transaction so a failure rolls the wiki back to its pre-ingest state.

## Installation (Claude Code)

### Via the plugin marketplace (recommended)

```
/plugin marketplace add gigamori/ai-agent-toolkit
/plugin install llm-wiki@ai-agent-toolkit
```

### Local (development / testing)

```bash
claude --plugin-dir ./plugins/llm-wiki
```

The plugin's deterministic engine is a path-imported Python package (`llmwiki/`, no install) driven through three CLI entrypoints under `bin/`, launched with `uv run` (each declares its own deps via PEP 723):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki <verb> ...        # dep-free: resolve-root scan-pages search file declare promote-check promote lint init marker-detect ingest-apply floor-check reindex reads
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest ... # duckdb:   ingest {begin|plan-fanout|finish|apply-finish|abort|enumerate|session-plan|project-batch|project-batch-cleanup|sweep-start|sweep-next}
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-view view --serve # markdown: local HTML viewer
```

The commands / skills / agents are thin shims that invoke these entrypoints; the three hooks (`UserPromptSubmit`, `PreToolUse`, `PostToolUse` for `Write|Edit`) import `llmwiki.core` directly instead of launching an entrypoint, and a fourth, the sweep capture hook (`PostToolUse` for `Agent|Task`, see *How a sweep runs*), uses only the standard library; the dep-free read path (`bin/llmwiki`) never pulls in `duckdb` or `markdown`. No separate `init` step is required to load the plugin; all four hooks activate as soon as the plugin is enabled.

## Initializing a wiki

> **The wiki is your project's memory, not the project itself.** It is where the project's findings and decisions are kept; the project's own files stay where they are. Create the wiki in a directory of its own — the pj (`_projects/<project>/wiki/`) or workspace (`<workspace-root>/_llm-wiki/`) scope below, or another folder — and keep working from your project directory as usual: a wiki in the pj or workspace scope is found automatically (for one elsewhere, pass `--root <path>`). Do not make the root of the project you work in a wiki root (do not run `/wiki-init` there): the wiki's own files (`SCHEMA.md`, `index.md`, `log.md`, `raw/`, `wiki/`) would mix with the project's files, and project files with those names would be treated as part of the wiki — for example, the wiki overwrites `index.md` and appends to `log.md`.

Initialize a wiki with **`/wiki-init`**. It creates the wiki as a **plain directory** (git-independent; the engine invokes no git) at a scope you select interactively:

- **taskflow active and a project is assigned** — choose the **active pj** (`_projects/<project>/wiki/`), the **workspace** (`<workspace-root>/_llm-wiki/`), or **enter a path**.
- **taskflow inactive or no project assigned** — **pick a project** (scanned from `$TASKFLOW_PROJECT_ROOTS`, else `_projects/`), the **workspace**, or **enter a path**.
- To target a project other than the active one, pass `--root <path>` (such projects are not added to the menu).

```
/wiki-init                       # interactive scope selection
/wiki-init --root ./path/to/wiki # explicit target root, skip selection
```

The wiki is a plain directory; the engine never invokes git. The shipped `<wiki-root>/.gitignore` keeps a surrounding parent repo from tracking the wiki's churn if you choose to version it yourself.

The wiki is initialized from the plugin's `templates/`:

- `.llmwiki` — the wiki **marker** (D8): `{ version, schema: SCHEMA.md }`. Its presence marks the directory as a wiki root; detection-only, holds no config.
- `SCHEMA.md` — the wiki **contract**: regulatory prose and YAML frontmatter carrying `config` and `doc_type_profiles` (7 seeded doc types and `transcript`, plus a mandatory `default`). The `transcript` entry mirrors the rules the plugin itself owns for writing transcript articles, so editing it in a wiki changes nothing.
- `index.md` — the catalog of the wiki's pages. The engine regenerates it each time it writes the wiki (an ingest, including `/wiki-file`; the two-step answer save; `promote`); edits made by hand are replaced. It holds one row per page of both tiers: path, tier, title (the page's first `#` heading, or the file name when there is none) and summary (the start of its first paragraph). The seed is the table with no rows.
- `log.md` — append-only log seed with the grep-parseable `## [YYYY-MM-DD] <op>|<provenance-or-origin> | <Title>` prefix convention.
- `raw/` — immutable, redacted source artifacts (content-hash id; the LLM only reads them). Redaction masks local-path patterns (Windows drive-letter paths, UNC paths, POSIX system/home roots, `~/...`) and secret-shaped tokens; URLs (`https://...`) and a bare `~` with no path attached are left unmasked.
- `wiki/` — LLM-authored pages. `wiki/` is source tier; `wiki/derived/` is un-promoted synthesis.

## Resolving the active wiki

Operations resolve the active wiki by **existence**, top-down: **prompt `--root` > pj (`_projects/<project>/wiki/`) > workspace (`_llm-wiki/`) > CWD `.llmwiki` > child (exactly one immediate child directory with `.llmwiki`)**. The child scope is the last resort and is depth-1, never recursive: it rescues the common accident of opening the **parent** of a wiki folder. Two or more marked children is ambiguous and resolves to nothing (fail-closed) rather than silently picking one. The pj scope is read one-way from taskflow, resolved against `$TASKFLOW_PROJECT_ROOTS`: the marker hook (and the `resolve-root --sid` CLI flag) passes the turn's `session_id`, so the pj scope reads **only this session's own** `_projects/_state/<session_id>.json` `project` field — two sessions on different projects never resolve each other's wiki, even running concurrently. When that file is absent / unreadable / has no usable `project`, the pj scope is **skipped** (fail-closed, 2026-08-19) rather than falling back to another session's state. Only with **no** `session_id` at all (legacy callers) does the pj scope fall back to the most recent `_projects/_state/*.json` (mtime); with no state file at all the pj scope is skipped cleanly. Because resolution no longer depends on the CWD alone, the operations work in the **VSCode extension without `cd`**. The marker hook shows `active wiki: <root> (scope: pj|workspace|cwd|child)` each turn so the resolved wiki is always visible.

## Usage

A typical session:

1. **Enter the wiki.** Resolution is automatic (see *Resolving the active wiki* above) — `cd` into a wiki root, or rely on the pj/workspace scope, or pass `--root <path>`. The scope hook injects `wiki-active`, the `active wiki:` line and a `[wiki:on]` leading-line directive (mirroring taskflow's `[pj:…]`) for that turn (`[wiki:on]` means the wiki is on in this session — the toggle state, the counterpart of `[wiki:off]` — and does not show that a page was read; `/wiki-reads` does, see *Check what a session read*); in every scope it also states that filing is the user's choice (`/wiki-file` is user-run only, so a turn that settles something worth keeping can end with a one-line mention of it); when the wiki resolved through the **pj** scope it adds a `[wiki<->taskflow]` split guide (the wiki's articles are written for someone who has not followed the work; what stops being true as the work moves on stays in the project's tasks; an article is filed only when the user chooses to), which defines no role for the project's notes. In the pj scope a separate `PostToolUse` hook also follows a save of a note under the project's `project-notes/specs/` or `project-notes/investigations/` with a one-line `/wiki-file` offer (see *Offer after a project note is saved*). When nothing resolves, nothing is injected (the *Read-path guard* below does not depend on resolution).

   **Toggle it per session — `wiki:on` / `wiki:off`.** The wiki is on by default whenever one resolves. Include `wiki:off` anywhere in a prompt to silence it for the current session: the hook suppresses the `wiki-active` / filing injection and emits only a minimal `[wiki:off]` notice (Claude leads its reply with `[wiki:off]` and leaves the wiki untouched). `wiki:on` restores it. The state is a per-session marker under the resolved wiki root (`.llmwiki.toggle.d/<session_id>.off`, existence = off), so it is **sticky within a session** and a **new session starts on**. The plugin has no permanent-off setting: the `activation_scope` key in `SCHEMA.md` is INERT and does not switch the hook off. When no wiki resolves, `wiki:on|off` is ignored (nothing is emitted — same shape as an unassigned pj).

2. **Put something in.** The command is named after its OBJECT — a document, the conversation you are having, or other sessions' logs:

   ```
   /wiki-ingest-docs ./docs/rfc-routing.md       # a 3rd-party document (FE-B → source tier)
   /wiki-ingest-docs ./docs/rfc.md external=https://example.com/rfc   # attach a citation permalink (recorded in the source-ref ledger)
   /wiki-file                                    # the latest exchange of THIS conversation (--whole-session for all of it; FE-B' → derived tier, pinned doc_type=transcript)
   /wiki-ingest-sessions --workspace             # other sessions' logs, by scope
   ```

   `/wiki-ingest-docs`'s argument can also be a **quoted glob** or a **directory** — the driver expands it in Python (not the shell) and ingests **one file per transaction**:

   ```
   /wiki-ingest-docs "./docs/**/*.md"            # a quoted glob: expanded in Python, wiki-internal paths excluded, one file per transaction
   /wiki-ingest-docs ./docs/                     # a directory: expanded as ./docs/**/* restricted to the text-type allowlist
   ```

   For a directory, only the text-type allowlist is picked up (`.md` / `.markdown` / `.txt` / `.text` / `.json` / `.jsonl`); non-text files (e.g. images) are skipped. On a batch a per-file failure rolls back **just that file** and the run continues, then a summary `N total / M succeeded / K failed / S dedup-skipped` is reported (when you skipped a file or stopped the sweep at the page preview, one more line follows with only the parts that apply, `skipped by you: <n> / stopped at: <file> / not started: <u>`; a file you skipped or stopped is not counted as failed); zero matches is an error. A held lock (`.llmwiki.lock already held`), a `stale-journal:` report, or a later step reporting `no .llmwiki.txn sidecar` / `REFUSED no-journal` / `lock ownership mismatch` is not a per-file failure: the sweep stops there with the action `stopped` and the skill reports it (see **Recovery** below).

   A relative glob or directory is expanded against the current working directory (the same base a single-file argument uses), and an absolute path is accepted. Only wiki-internal paths and `.git/` are excluded: the llm-wiki state files and folders (including `.qmd/`) and `.git/` at any depth, and `raw/`, `wiki/`, `SCHEMA.md`, `log.md`, `index.md` only directly under a wiki root. A same-named folder or file elsewhere is listed. A `**` glob from a repository root also lists vendored trees such as `.venv/` and `node_modules/`; with the default `write_mode=explicit`, the batch-head question shows the base directory and the file list before anything is locked or written.

   Before anything is written you see the one-line resolved-value declaration (`[wiki] write_mode = explicit (default)` …). With the default `write_mode=explicit` you see the pages an ingest proposes before they are written: after Stage 1 and before Stage 2, each proposed page is listed (path, new or overwrite of an existing page, title, summary), and nothing is written unless you approve with `Yes, write these pages`. A single file asks only this question. A glob or directory first asks once about the input set (`Yes, show each file's pages before writing` / `Yes, write without showing pages` / `No, cancel`); after the first choice it asks per file with `Yes, write these pages` / `Skip this file` / `Stop the sweep`, and any other answer stops the sweep. That per-file question is asked while the file's transaction is open, so its lock is held until you answer, and a run left unanswered leaves the lock for an operator to clear (see **Recovery** below). `write_mode=implicit` asks nothing, and the report lists the pages written. A run that has no way to ask (`claude -p`) stops before anything is locked unless `write_mode=implicit` is given, and a run that can ask but gets no answer is rolled back. In `claude -p` the Stage subagents also have to be allowed to `Read` the sweep's temporary files (for example `--allowedTools Read`); on Claude Code 2.1.326 a `Read` outside the project directory was denied without it, and the items failed (observed, see `docs/test-constraints.md`). The whole ingest is one file-journal transaction (per file), so a failure, or a decline, skip or stop at the page preview, rolls that file back to its pre-ingest state (declining the input-set question comes before any lock, so there is nothing to roll back).

3. **Ask questions.** Just ask in natural language — e.g. *"what did we decide about retry backoff?"* Claude looks the wiki up with the `search` command the hook injects (a content search that returns the matching lines), reads the pages it returns from both `wiki/` and `wiki/derived/`, and cites each claim by page path (the path tells you whether it's source or derived tier). A Grep on the wiki is denied (see *Read-path guard*). This is read-only.

4. **File the conversation (optional, explicit).** Querying never writes on its own. Two ways to keep what a conversation produced:

   ```
   /wiki-file                                       # the last exchange of this conversation
   /wiki-file --last=3                              # the last 3 exchanges
   /wiki-file --whole-session                       # the whole session, after you approve the proposed pages
   /wiki-file --whole-session retry-policy の議論だけ  # the whole session, narrowed to one topic
   /wiki-file --last=3 --refile                     # show Stage 1 those 3 exchanges again, even if an earlier run recorded them as filed
   ```

   `/wiki-file` needs no session id and no path: it fixes the source to the running session, pins the FE-B' transcript pipeline, and stops the projection before your own invocation (the command is an instruction, not conversation content). The flags set the range, not free text: by default the last exchange, `--last=<N>` for the last N, `--whole-session` for every turn not filed yet, and `--refile` to show Stage 1 again the turns an earlier run already recorded as filed. An exchange starts at your own utterance in this conversation, never at a subagent's result notice or an interrupt marker. Free text after the command narrows *what is recorded* — and, only with `--whole-session`, which turns are filed; it never switches pipeline. What is written is articles about the subjects the conversation dealt with, not the conversation: approved decisions, checked findings and dated events in the subject are kept; what is left to do or still open is not, and how the conversation got there stays in `raw/` and the session log (see *Articles, dated lines and updates*). A subject the wiki already has an article on is updated, not duplicated. A decision is kept only when its approval and what was approved are both in range: if the approval sits in a later exchange than the content, use `--last=<N>` reaching back to it. `--whole-session` shows the proposed pages (path, new or overwrite, title, summary) before anything is written, whatever `write_mode` says. When nothing in range qualifies the filing commits 0 pages and records the turns as filed. Re-running it files only what is new: the turn ledger drops every turn a previous run already owns. The ledger records that a turn was shown to Stage 1 once, not that a page came out of it; `--refile` is how you show this session's own turns again (see *Refile* below).

   Or keep an answer verbatim in two steps: ask for the summary — e.g. *"summarize this investigation as decisions and verified findings, with the date and target of each"* — read the reply, then ask *"save that as a page"*, and the answer you read lands under `wiki/derived/` exactly as shown, under a three-key header (`provenance: derived`, `derived_origin: conversation`, `doc_type: default`). If a page with that name already exists, nothing is written and Claude asks you: save it under another page name (the text stays as you read it), or use `/wiki-file --last=<N>` (it writes the exchange up again and may update the existing article; with `write_mode=explicit` it shows the pages, new or overwriting an existing page, before writing). Asking for both in one request (*"summarize it and save it"*) shows you the content first and writes only after you approve it.

   (Filing is suppressed while the session is `wiki:off`; re-enable with `wiki:on` first. `wiki:on|off` fires only at a string start or after whitespace and is case-insensitive, so it never matches mid-token.)

5. **Lint.** `/wiki-lint` runs the graph/index checks plus the transcript decision-floor and returns a prioritized "next questions" list. Read-only.

6. **Browse the wiki.** `/wiki-view` starts a local HTML viewer at `http://127.0.0.1:17330/` that renders the wiki's `wiki/` + `wiki/derived/` pages (sanitized, CSP-protected, loopback-Host-only) and lets you click through `[[wikilinks]]`. Read-only; refuses to start while another viewer holds the port. Stop it with **`/wiki-view-stop`** — a dedicated skill that frees port 17330 cross-platform (see the `/wiki-view` section).

7. **Promote.** When a `wiki/derived/` page has earned source tier: `/wiki-promote wiki/derived/retry-policy.md`. After an explicit approval and a contamination check it moves to `wiki/retry-policy.md` and rewrites inbound links. This is the only derived→source path.

**Recovery.** If an ingest is interrupted (the process is killed mid-run), a stale `.llmwiki.lock` and the `.llmwiki.txn.d/` journal dir can remain. Three cases differ:

- **Automatic reclaim (liveness-checked).** A **bare** stale lock — one left by a dead process with NO open transaction (no journal dir, no sidecar) — is reclaimed automatically on the next ingest. The recorded owner pid is liveness-checked and fail-closed on any doubt, so a still-running ingest is never reclaimed.
- **Not reclaimed automatically.** A lock left alongside a journal or sidecar (an interrupted transaction), or a `stale-journal:` report from `begin`, is not reclaimed by the ingest skills either: they stop and report it instead of clearing it.
- **Manual `abort` (two steps).** An operator runs the `abort` verb, which rolls the wiki back to its pre-ingest state (replaying the journal, removing any orphan `raw/` artifact) and releases the lock. It recovers even when the crash happened before the transaction sidecar was written (it keys on the journal / lock, not only the sidecar); that case needs no token once its process is gone. When the transaction has a sidecar, a bare `abort` changes nothing: it exits 2 and prints the transaction's token, origin, source, start time and the time of its last recorded stage, and you roll it back by running `abort` again with `--txn=<token>`. `abort` also exits 2 while one of the verbs that mark their work (`plan-fanout`, `finish`, `apply-finish`, `ingest-apply`) is running on the transaction (or, with no sidecar, while the process that owns the lock is running); `sweep-start` and `sweep-next` leave no such mark; if a pid it names is not running (for example a reused pid), pass `--not-running=<pid>`. It cannot tell whether a session that is between verbs, or waiting for your answer, will come back: naming `--txn` is your statement that it will not, and against such a session it discards that ingest's changes, so that ingest's next step fails with `no .llmwiki.txn sidecar`. Confirm that no other session is ingesting into this wiki root, and that the session that opened the transaction is not waiting between verbs or for an answer, before you name it.

Run it as (the first call prints the token, the second names it):

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort <wiki-root>
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort <wiki-root> --txn=<token>
```

**An unfinished sweep.** A sweep (`/wiki-ingest-docs`, `/wiki-ingest-sessions`) that stops without finishing — the session ended, a question went unanswered, the context was compacted — leaves its `llmwiki-sweep-*` directory and, if an item was open, that item's lock and journal. This is a different thing from the stale-lock cases above. `sweep-next --sid=<session id> --pending` shows the action that is waiting, so a session can carry on; `sweep-next --sid=<session id> --cancel` ends the sweep and rolls back only the transaction this sweep itself opened (recognized by the lock token it recorded when it opened it); a transaction it cannot show to be its own is left alone and reported as residue, and `abort` above remains the operator's recovery for it. A new `sweep-start` for the same wiki root and session id refuses (exit 2) while the old sweep is unfinished.

## Operations

Operations resolve the active wiki multi-scope (prompt>pj>workspace>cwd>child), so they work without `cd` into the wiki; pass `--root <path>` to target a specific wiki explicitly.

All CLI entrypoints pin their stdio to UTF-8 at startup (stdin strict — corrupted input fails fast; stdout/stderr with `errors="replace"` — reporting never crashes), overriding the host locale and `PYTHONIOENCODING`. This matters on Windows, where piped Python stdio defaults to the ANSI codepage (e.g. cp932 on Japanese systems) and would otherwise reject or mangle UTF-8 page content flowing through the write verbs (`file`, `ingest-apply` read page content from STDIN). Contract-tested with a forced-cp932 subprocess round-trip of non-BMP characters.

### Scope detection

Activation is implemented as a `UserPromptSubmit` hook (`hooks/wiki_marker_inject.py`) that does not read the `activation_scope` or `read_grounding` keys of `SCHEMA.md` (both are INERT): each turn it resolves the active wiki multi-scope (prompt>pj>workspace>cwd>child, via `wiki_root_resolver`), passing the turn's `session_id` so the pj scope reads this session's own state file only — with no fall back to a mtime-latest scan of another session's state (see *Resolving the active wiki*). When one resolves, it injects a `wiki-active` context (including the resolved root + scope, so the wiki is visible even when the CWD is not it — e.g. in the VSCode extension), the `[wiki:on]` leading-line directive (the toggle state: the wiki is on in this session; it is not a record that a page was read — see *Check what a session read — `/wiki-reads`*), a sentence stating that filing is the user's choice and — pj scope only — the wiki↔taskflow split guide. When no wiki resolves in any scope it exits silently and injects nothing — outside a wiki, this hook adds nothing to the prompt. The injected context carries the exact `search` command for the resolved wiki, which is how query is reached; the write-bearing operations are explicit commands and do not depend on the hook. A second hook, a `PreToolUse` guard, denies Grep and Bash / PowerShell text searches over wiki content (see *Read-path guard*). It does not depend on a wiki resolving: it runs before every Grep, Bash and PowerShell call in every session of an enabled plugin, and stays silent unless the call searches the content of a wiki marked with `.llmwiki`.

The hook also honors the `wiki:on|off` toggle: a `wiki:on`/`wiki:off` marker in the prompt sets a per-session flag (kept as `.llmwiki.toggle.d/<session_id>.off`, existence = off, under the resolved wiki root, alongside `.llmwiki.lock` / `.cc-turn-ledger.jsonl`; managed by `llmwiki/core/wiki_toggle.py`, best-effort with mtime pruning of abandoned sessions). While off, the whole `wiki-active` / filing block is suppressed and only a minimal `[wiki:off]` notice is injected. The toggle is honored only when a wiki resolves (nothing is emitted otherwise); it is session-sticky and defaults on (a new session starts on). The toggle dir is force-excluded from ingest (`.llmwiki.toggle.d` in the self-ingestion guard), like `.llmwiki.txn.d`; the offer state dir `.llmwiki.offer.d` (below) is excluded the same way.

**Offer after a project note is saved.** A third hook, `PostToolUse` (`hooks/wiki_note_offer.py`, matcher `Write|Edit`, judged by `llmwiki/core/note_offer.py`), runs after every Write or Edit and stays silent unless all of these hold: the call comes from the main thread (a subagent's payload carries `agent_id` and is skipped); the payload has a `session_id`; the file is `project-notes/specs/<name>.md` or `project-notes/investigations/<name>.md` (`index.md` excluded; `\` and `/` alike); the wiki resolves through the **pj** scope for this session and is on (`wiki:off` silences it); the note lies inside the `project-notes/` directory beside that wiki; and the note has not been offered yet in this session. It then adds a `[wiki-offer]` cue asking Claude to end its reply with a one-line offer of `/wiki-file` (with `--last=<N>` when the work the note records spans more than the last exchange). Nothing is written; only you can run `/wiki-file`. The offered notes are recorded per session in `<wiki root>/.llmwiki.offer.d/<session_id>` (one note path per line, relative to `project-notes`, pruned after 7 days like the toggle state); a state error means no offer, never an error in the tool call. The hook registration ends in `|| true`, like the read guard's.

### Ingest a document — `/wiki-ingest-docs <path-or-glob> [doc_type=...] [external=...]`

The three write-bearing commands are named after their **object**, not after how heavy their pipeline is: `/wiki-ingest-docs` takes a document, `/wiki-file` takes the conversation you are having, `/wiki-ingest-sessions` takes other sessions' logs. All three run the same 2-stage `extract → apply` core in one file-journal transaction.

`/wiki-ingest-docs` ingests a 3rd-party source (FE-B). The argument may be a single file, a **quoted glob** (`"./docs/**/*.md"`), or a **directory** (`./docs/`): the driver expands it in Python (never the shell) against the current working directory (an absolute path is also accepted), force-excludes wiki-internal paths (llm-wiki state names and `.git/` at any depth; `raw/`, `wiki/`, `SCHEMA.md`, `log.md`, `index.md` only directly under a wiki root, so a same-named folder or file elsewhere is listed), and — for a directory — restricts to the text-type allowlist (`.md` / `.markdown` / `.txt` / `.text` / `.json` / `.jsonl`). On Windows under Git Bash, write an absolute glob in drive form (`"C:/docs/**/*.md"`): an MSYS-form glob such as `"/c/docs/**/*.md"` reaches the driver unconverted and matches nothing. A glob/directory is ingested **one file per transaction**; a per-file failure rolls back only that file and the run continues, then a `N total / M succeeded / K failed / S dedup-skipped` summary is reported (zero matches is an error); a held lock or other transaction residue is not a per-file failure and stops the whole run instead (see *Recovery* above).

`external=<url>` attaches a citation permalink to the document being ingested. It is **not** written into page frontmatter: the driver appends it to the wiki-root **source-ref ledger** `.llmwiki.source-ref.jsonl` — append-only JSON Lines, one record per raw generation event, holding the raw's wiki-relative path, its content hash, `provenance`, `derived_origin` (when present), `doc_type` (when present), the `external_locator` (only when one was supplied), and the record date. **Absolute paths are never recorded.** The ledger is a driver-written state file of the same class as `.cc-turn-ledger.jsonl`: the engine writes it, it is journaled inside the ingest transaction (a rollback removes the record), and the Stage 2 allowlist write tool cannot reach it by construction.

`external=` is **FE-B only** — a permalink is a property of a 3rd-party document. A projection origin has no external original, so passing `--external` alongside `--kind=fe_b_prime` (cc-log) or `--kind=fe_pi_log` (pi-log) is a **usage error** (`EX_USAGE=64`, fail-closed) rather than a silently discarded value — the same shape as passing `--cutoff` with `--kind=fe_b`. Accordingly `/wiki-file` and `/wiki-ingest-sessions` accept no `external=` axis at all.

As of today two limits apply. A **dedup no-op** (re-ingesting content the wiki already holds) appends no ledger record. And **existing wikis need no migration**: raw artifacts, the content-hash rule, and raw filenames are unchanged, so a raw with no ledger record simply has no recorded locator — exactly the situation before the ledger existed. That state cannot be **backfilled**, because the original URL is not recoverable from the redacted copy in `raw/`.

Every one of the three is a multi-stage orchestration (`begin` → Stage 1 subagent → Stage 2 subagent → `apply-finish`), so run them on a **capable model**: a lightweight/minimal model tends to drop the Stage 2 apply dispatch or skip the closing `apply-finish`, which leaves the transaction **open**. In `/wiki-ingest-sessions` and `/wiki-ingest-docs` the sweep code (see *How a sweep runs*) now runs `begin`, `plan-fanout`, `apply-finish` and `finish` itself, so the model no longer chooses or skips those steps; it still has to start each subagent with the given prompt unchanged and call `sweep-next` again, and how lighter models behave there has not been measured. `/wiki-file` still has its model run the steps. A transaction left **open** (a stale `.llmwiki.lock` / `.llmwiki.txn` with no pages written — the skills stop and report it, and an operator clears it with the `abort` verb after confirming no other ingest is running; see *Recovery* above).

- **Stage 1 (extract)** — the `wiki-ingest-extract` subagent reads the redacted, untrusted raw source with **no write tool by construction** and emits proposed edits only. It also reads the list of existing pages that `begin` wrote (`catalog_path`), and when the source adds to a subject that has an article it proposes an update to that page instead of a new one (see *Articles, dated lines and updates*).
- **Stage 2 (apply)** — the `wiki-ingest-apply` subagent authors page updates with **no write tool by construction** (for each page of its cluster it first Reads the page already at that path under the wiki root, which the orchestrator passes it, and writes an existing page as an update whatever Stage 1's `op` said) and returns them as a page manifest; the orchestrator (in the two sweep skills, the `sweep-next` code) pipes those manifests through the allowlist write tool (`llmwiki/write/write_tool.py`) via the compound `apply-finish` verb, which confines writes to `wiki/` and `wiki/derived/`, rejects `SCHEMA.md` / `.llmwiki` / `raw/` / absolute paths / traversal, adds back, at the end of the page, any dated line of the page it replaces that an update leaves out (see *Articles, dated lines and updates*), and gates on budget. On more than `apply_fanout_k` touched pages, Stage 2 fans out one apply worker per cluster; `apply-finish` then applies every cluster's manifest and centralizes index / log / commit after the join. The total proposed touched-page set is first gated against `max_count`: an ingest proposing more pages than that escalates to the human gate instead of fanning out, so the per-worker write budget can't be silently multiplied by the cluster count. On fan-out, each cluster's worker also receives a code-authored absolute manifest path (`manifest_paths`, returned by `plan-fanout`) so it never has to reconstruct a temp file path itself.

**How a sweep runs (`/wiki-ingest-docs`, single file or glob, and `/wiki-ingest-sessions`).** The loop is in code: `sweep-start` resolves the item set (the files, or the sessions in order), the `write_mode`, and the first action; `sweep-next` composes the existing verbs (`begin`, `plan-fanout`, `apply-finish`, `finish`) in one process for each item, one transaction per item and one item at a time, and keeps the position, the counters and the summary in a state file inside one `llmwiki-sweep-*` directory under the system temp dir (every temporary file of the sweep is in it; it is removed when the sweep ends, and a 24-hour prune covers an abandoned one). Both verbs print one JSON object whose `action` is `dispatch` (start the listed subagents with exactly the given `subagent_type` and `prompt`, in the foreground), `ask` (ask the given question; the answer goes back as the symbol of the chosen option, `--answer=<symbol>`), `done` or `stopped` (show `report`, which holds the summary). The model starts the subagents, asks the questions, shows the `report` lines and calls `sweep-next` again; it counts nothing and chooses no failure route. The exit codes are the existing map: 0 an action was returned, 2 a state notice (`stopped` on transaction residue or on a non-wiki root, an unfinished sweep exists, no sweep is in progress), 3 operational, 64 usage. `sweep-next --pending` prints the waiting action again and changes nothing (use it after the context was compacted); `sweep-next --cancel` ends the sweep, rolling back the one transaction this sweep itself opened if it is still open, and removing the directory. `sweep-start` for a wiki root and session that already has an unfinished sweep exits 2 and names these two. The granular verbs and `/wiki-file` are unchanged.

**Stage replies in a sweep.** The plugin's `PostToolUse` hook `hooks/wiki_sweep_capture.py` (matcher `Agent|Task`, registered with `|| true`, standard library only) saves each Stage subagent's reply to the path `sweep-next` registered for that dispatch, so the parent model never copies a reply or manifest by hand. `sweep-next` ends every Stage prompt with a line `llmwiki-capture: <registration path>`; the hook ignores a call without that line and writes (once, exclusively) only when the registration is a `reg-<n>.json` directly inside a `llmwiki-sweep-*` directory under the system temp dir, the call comes from the main thread (no `agent_id`), the session id, `subagent_type` and SHA-256 of the prompt equal the registration's, the subagent ran in the foreground (`status` `completed`), and the output does not exist yet. Otherwise it writes a reason file beside the registration and nothing else: the item is then reported failed with that reason and rolled back (with the hook disabled the reason reads `the capture hook did not save a reply`). The hook writes nowhere but the registered output and reason paths, never under a wiki root, and runs on every `Agent`/`Task` call of a session in which the plugin is enabled, returning at once for a call that carries no `llmwiki-capture:` line.

**Projection-page metadata.** For cc-log / pi-log transactions, both `apply-finish` and granular `ingest-apply` set root `provenance: derived`, `derived_origin: cc-log` / `pi-log`, and `doc_type: transcript` on every new or updated manifest page, using the transaction sidecar rather than the worker's values. The latest projection transaction wins when origins share a page. Manifest files remain unchanged; only these three root lines differ in the saved page. Other header lines and the whole body retain their exact UTF-8 bytes, including newlines on Windows; the final candidate, including the three lines, then has any missing dated lines added back and is checked against the byte budget. Raw, ledgers, untouched pages and FE-B pages are not normalized or backfilled. The `file` verb (the two-step answer save) writes its page under its own three root lines — `provenance: derived`, `derived_origin: conversation`, `doc_type: default` — and a body that already starts with a header has those three keys replaced and its other lines kept.

The page check validates header boundaries and root axes, not YAML values of other keys: flow, quoted, anchored, nested and multiline values on other keys are retained opaquely. Unsupported header structure or non-scalar root axes give `page_frontmatter`; missing/invalid sidecar origin, CLI origin mismatch, or projection doc_type other than transcript give `transaction_metadata` (origin is checked for FE-B and empty manifests too). See `templates/wiki/README.md` for the accepted structure. Compound rejects roll back the whole ingest before reporting exit 1 / `rolled_back: true`, with all candidates prepared before the first page write. A granular reject has exit 1, no writes or receipt for that call, and no rollback claim: the orchestrator must close with `finish fail --txn=<token>` to restore earlier writes. Success JSON is unchanged.

`begin` fails closed on a `.jsonl` source: when `--kind` is omitted/`auto` and the source path ends in `.jsonl`, `begin` refuses to ingest it (nothing locked or written) rather than silently treating a session log as plain text. This gate protects the docs sweep itself — the text-type allowlist keeps `.jsonl`, so `/wiki-ingest-docs ./docs/` can enumerate a session log sitting in the tree; the refusal counts it `failed` in the summary and the run continues. `/wiki-ingest-docs` therefore never passes `--kind` (an explicit `--kind=fe_b` resolves to the same origin as `auto`, so it buys nothing but disarming the gate). `/wiki-file` and `/wiki-ingest-sessions` pass their own fixed `--kind=fe_b_prime`; an operator ingesting a genuine `.jsonl` DATA file passes `--kind=fe_b` by hand on a direct CLI call.

`begin` prints the transaction's token as `txn` (`null` for a dedup no-op, which opens no transaction). When you call the verbs directly instead of through a skill, pass it back as `--txn=<token>` on every later `plan-fanout`, `apply-finish`, `ingest-apply` and `finish` call. Without it the verb exits `EX_USAGE=64`; with another transaction's token it exits 2 with `lock ownership mismatch`; either way nothing changes. A caller whose own `begin` failed with `.llmwiki.lock already held` has no token, so it cannot advance, close or roll back another session's ingest.

### File this conversation — `/wiki-file [--last=<N> | --whole-session] [--refile] [--root <path>] [narrowing text]`

Files the **running session** as derived synthesis. It takes no path and no session id: the source is fixed to the current sid, the pipeline to FE-B', and the projection stops before your own invocation — the command is an instruction about the wiki, not conversation content, so it and the narration after it are excluded (the previous turn's answer is still filed; only this run's own report is never captured, and the next run picks up anything after the cutoff worth keeping).

**Range.** By default the last 1 exchange; `--last=<N>` the last N; `--whole-session` every turn not filed yet (the two flags exclude each other; with `--refile`, every turn of the session). An exchange runs from one of your own utterances in this conversation to just before the next one. The code finds the starts (`begin --exchanges=<N>`, applied after the cutoff and before the ledger diff): a subagent's instruction, its result notice and an interrupt marker never start an exchange, so a delegating conversation does not lose your question from the window. With the default window a decision is recorded only when its approval and what was approved are both inside it; the 0-page answer below tells you when to widen with `--last=<N>`.

**Narrowing text.** Free text after the flags tells Stage 1 what matters; it never switches pipeline and never overrides the plugin's transcript rules. Only with `--whole-session` does it also drive the drop-only turn narrowing (`/wiki-file --whole-session retry-policy の議論だけ`): the driver re-computes every supplied turn's content hash and refuses the ingest if any entry was edited rather than removed, so the model cannot rewrite, summarize, or invent a turn through that channel. A narrowed-out turn is never filed, hence never ledgered — a later `/wiki-file --whole-session`, or a `--last=<N>` that reaches back to it, can still file it.

**Whole-session preview.** With `--whole-session`, after Stage 1 and before Stage 2, the proposed pages are shown (path, new or overwrite of an existing page, title, summary) and nothing is written unless you approve with `Yes, write these pages`. Whatever else you answer — `No, cancel`, a correction, a condition — cancels with nothing written and no turn recorded; to change what is filed, run the command again with narrowing text. `write_mode=implicit` does not skip this preview, and a run that cannot answer (`claude -p`) stops there; use `/wiki-ingest-sessions` for unattended ingestion. In exchange the usual pre-apply confirmation is not asked a second time.

**Zero pages.** When Stage 1 proposes nothing, the filing commits with 0 pages: the turns of the range are recorded as filed and a plain run does not offer them again (`--refile` does) (with `write_mode=explicit` you are asked first; the question points to `--last=<N>` if what you wanted filed was approved or described in an earlier exchange). With `write_mode=implicit` the report says so after the fact, and a decision approved there whose content sits in an earlier exchange is filed with those turns next time only with `--refile --last=<N>` covering both.

Re-running is incremental: the turn ledger drops every turn a prior run already owns, and the run reports the ledger-skipped count so an incremental re-run never looks like a silent no-op.

**Refile.** The ledger says a turn was shown to Stage 1 once; it does not say a page was written from it, so a plain re-run never returns to a turn whose run wrote 0 pages or fewer pages than you wanted. `--refile` (a bare flag with no value, passed on to `begin`) shows Stage 1 again the turns of **this session** that the ledger already holds, inside the same range (`--last=<N>`, `--whole-session`, narrowing text). Only this session's own ledger rows are ignored: a turn another session owns is still dropped and counted in `ledger_skipped`, so refiling a child session does not show again a prefix its parent owns — refile the parent as well to include it. The rest is unchanged: the same preview or confirmation, the same page gates, and the ledger gets no second row for a hash it already holds. When the projected raw already exists (the usual case when the session has not changed), `begin` does not end as a dedup no-op: the transaction stays open on that existing raw (`reused_raw: true`; a rollback leaves the raw in place), and `refiled` reports how many turns were shown again. Only a refile that shows no turn again (`refiled` 0, every held turn belongs to another session) still ends as a dedup no-op. The `log.md` entry is titled `refile <hash>` instead of `ingest <hash>`. The cost is a Stage 1 and a Stage 2 run over every turn shown again. Stage 1 reads the catalog and proposes updates to articles the wiki already has, but a refile can still produce a second page under a different name. `--refile` needs a projection source, so it applies to `/wiki-file` and `/wiki-ingest-sessions`, not to `/wiki-ingest-docs`.

cc-log (FE-B') input is pinned to `doc_type=transcript` and written as the wiki's articles by rules the plugin owns (`agents/wiki-ingest-extract.md`, section *Transcript: write the wiki's articles*); they apply whatever the wiki's own `transcript` entry says (see *Articles, dated lines and updates*). A decision needs an explicit affirmative token from the deciding speaker (`llmwiki/ingest/transcript_floor.py`, invoked as `llmwiki floor-check`; silence is non-affirmation); a claim without one is not written as a decision, and an alternative that was considered and not adopted is said to be so next to the decision, with the reason. A statement of how things stand is written with the date it rests on and what was checked (with its version or commit when the conversation gives one); what is left to do or still open is not written, and no page is made of the conversation itself.

FE-B' extraction is **fork-aware**: instead of a single-file read it projects a session (`session_id`) — including its agent/fork children, which carry the parent's `session_id` — out of the vendored DuckDB views (`llmwiki/ingest/cc_views.sql`, a byte-for-byte vendored copy of the `inspect-cc-log` skill's `views.sql`, kept in sync and guarded by a contract test) via the projector `llmwiki/ingest/cc_log_project.py`. Injected boilerplate is stripped, compaction-summary records (the harness's recap of earlier turns, flagged `isCompactSummary`) are dropped, and turns are deduped **exact and length-independent** by a content hash `md5(nfc_normalize(role) ‖ 0x1F ‖ nfc_normalize(text))` (thinking blocks excluded at the SQL level). A wiki-local **turn ledger** (`.cc-turn-ledger.jsonl`, written by `llmwiki/ingest/ledger.py`) records each owned turn's hash on the first ingest, so re-ingesting a session — or the same shared prefix across sessions — files each turn **only once** (first-ingested-owns; cross-path and cross-rerun idempotent). The ledger diff is journaled inside the transaction, and the diff itself runs **inside the transaction lock**: `begin` extracts turns before locking (read-only) but reads the seen-set and drops owned turns only after `.llmwiki.lock` is held, so a concurrent ingest's `finish` cannot append between diff and lock (no duplicate filing, no first-owner races). A failed session leaves nothing owned and the next session re-files the shared prefix (no gap). The dedup/ledger unit is the **CC record** (`record_uuid`), not a conversation turn: a synthesized replay record (one record embedding many `USER:`/`ASSISTANT:` blocks) is treated as one unit; splitting into conversation grain is a non-goal.

### Ingest a session set — `/wiki-ingest-sessions [--workspace | --pj <name>] [--root <wiki>] [--focus "<subject or kind>" | --no-focus] [--refile]`

Path B ingests **every cc-log session of a resolved set** in one command. It resolves the session set from, in order: an explicit `--workspace` (every sid across the whole workspace's `_projects/_state/*.json`, no project filter); else an explicit `--pj <name>` (`_projects/_state/*.json` filtered by `project == <name>`); else — no-args — the resolved wiki scope (`WIKI_SCOPE` from `resolve-root`): scope `workspace` follows the same workspace-wide union, scope `pj`/`prompt` resolves this session's own taskflow-applied project (`_projects/_state/<sid>.json`, failing closed with guidance to pass `--pj <name>` if unresolvable), and scope `cwd` (unchanged, legacy/standalone) — as does scope `child`, a CWD-adjacent wiki — resolves the CC project directory of the running session (ground-truth: the directory holding the current session's `<sid>.jsonl`). It then orders the session ids by session-start timestamp ascending and loops the existing per-transaction ingest cycle **one session per transaction** (failure-continue, same `N total / M succeeded / K failed / S dedup-skipped` summary as the glob loop; a held lock or other transaction residue is not a per-session failure and stops the whole run instead — see *Recovery*). Because dedup is ledger-driven, re-running as the project grows is **incremental**: already-owned turns are skipped, and the summary also reports the resolved session count and the number of **ledger-skipped turns** so an incremental re-run is never silently a no-op. Zero matches / an unresolvable session set is an explicit error (fail-closed).

**Write confirmation.** The read-only `session-plan` JSON also returns `write_mode` from the marker-selected schema, or the default `explicit` when config is absent/empty, without applying invocation overrides. The skill uses an explicit `write_mode=` override first, otherwise that field, before the first `begin`; only `implicit` skips the batch-head write confirmation (unknown non-empty values are preserved, as in `begin`, and do not skip it). Schema I/O or UTF-8 errors stop planning with operational exit 3 and no wiki write, not a guessed `explicit`. The field is a read-time value, not a reservation: only the original invocation override is forwarded, and `begin` still resolves and declares its own config, which may have changed. This supplies confirmation input; it does not enforce approval in code or extend the docs-ingest interface.

**Save target.** What is recorded is what the conversation settled about a subject, not the conversation, so you choose what to keep. `--focus "<subject or kind>"` names a subject (`retry と backoff`) or a kind (`決定と仕様だけ`) and reaches Stage 1 as context; `--no-focus` says to go ahead without naming one. With neither, a warning is shown before anything is locked and one question (`Proceed without a target` / `Cancel`) is asked whatever `write_mode` is; a non-interactive run that cannot answer stops and asks for `--focus` or `--no-focus`. A focus narrows only what Stage 1 records: every turn of a processed session is recorded as filed whatever the focus, so running again later with another focus finds nothing new in that session unless you add `--refile` (unlike `/wiki-file --whole-session` narrowing, which files only the turns it kept). A session whose Stage 1 proposes no page commits 0 pages, counts as `succeeded`, and its turns are recorded as filed; a plain run does not offer them again. The summary ends with `focus: <text>` or `focus: none`.

**Refile.** `--refile` shows Stage 1 again, for every session of the set, the turns that session already owns in the ledger (the mechanism is the one described under `/wiki-file`: each `begin` ignores only the ledger rows whose first owner is that session, so a shared prefix owned by an earlier session is still skipped and counted in `ledger_skipped`). Because it costs a Stage 1 and a Stage 2 run for the whole scope, it asks one confirmation (`Yes, show them again` / `No, cancel`) before anything is locked — whatever `write_mode`, `--focus` and `--no-focus` say — and the question states the number of sessions and the number of projected turns (`project-batch` reports `turns_total`, counted before the ledger diff). Under `write_mode=explicit` that question also serves as the batch-head confirmation. A run that cannot answer stops with nothing written. The summary adds a `refiled turns: <n>` line, and a session whose raw already exists is not reported as a dedup no-op unless it shows no turn again: its transaction runs the whole cycle on that raw.

The `--pj <name>` scope (and the no-args `pj`/`prompt` resolution it also backs) covers **only sessions taskflow registered** (`_projects/_state/*.json` with `project == <name>`) — not the whole CC directory; a session with no `_state` file is not in the `--pj` set. `--workspace` (and no-args on a workspace-scoped wiki) widens this to every registered sid regardless of project — still bounded by what taskflow registered, not the whole CC directory. To ingest every CC session of a standalone/legacy repo regardless of taskflow registration, run on a cwd-scoped wiki with both flags omitted (the driver resolves the CC directory as ground truth). To avoid re-scanning the whole CC session-log corpus (`~/.claude/projects`, or `$CLAUDE_CONFIG_DIR/projects` as well when that variable is set) once per session (N sessions → N scans), a read-only `project-batch` verb extracts all sessions' turns in **one** scan before the loop (writing per-session turn files to a temp dir the loop cleans up); each `begin` then consumes its pre-extracted turns via `--turns` and runs only the cheap per-session dedup + ledger diff, keeping the ledger read-after-write sequential. `sweep-start` does this inside its single call and **narrows** both of its scans (the ordering of the session ids and the projection) to the project directories that hold a top-level `<sid>.jsonl` of a planned session, instead of every log under `~/.claude/projects`: on one machine a whole-corpus scan (13,521 files, 7.8 GB) ran past the 600-second limit of one Bash call, and the narrowed call took 2.3 s for two sessions and 6.3 s for one session in the largest directory (measured 2026-12-04). The narrowing reads only the directories of the planned sessions' own files, so a record of a planned session that sits only in a directory holding none of the planned sessions' own files is not read, and a session whose own file no longer exists yields no turns; the standalone `session-plan` and `project-batch` verbs keep the whole-corpus scan.

### Query — the `search` verb and the `wiki-query` skill

When a wiki is active **and not toggled off** (`wiki:off` suppresses the injection for the session), the injected context gives Claude the exact command for the resolved wiki: `llmwiki search <root> --q "<distinctive words>"`. `search` is a content search over the page bodies: it returns the pages that match, best first (the top 10 by default; `--k N` changes that), each with its matching lines and their section headings. Claude reads the pages that look relevant from **both** `wiki/` and `wiki/derived/` and cites every claim by page path, where the path encodes the trust tier (`wiki/` = source, `wiki/derived/` = derived). The `wiki-query` skill documents how to look up and read those results and also activates from its description. A Grep on the wiki is denied by the *Read-path guard* below; to grep a wiki yourself, run grep in your own terminal. A line of a page may start with a date (something that happened in the subject on that day), and a statement may carry a date in parentheses (the day it was decided or checked); the query skill gives the date when it relies on a dated statement, and never presents a line that says an alternative was not adopted as the decision taken (see *Articles, dated lines and updates*). Read-only by default; it files an answer back into the wiki only on an explicit natural-language ask (LLM-judged) — to file deliberately, use `/wiki-file`, which needs no judgement of your intent at all. Two steps are the recommended way to keep an answer as you read it: ask for the summary, read it, then ask *"save that as a page"*; an answer you have already read is filed without a question. If one request asks for the content to be produced as well (*"summarize it and save it"*), the exact page content is shown and written only after you approve it, whatever `write_mode` says. The redaction → write-tool gate → single-transaction envelope is the same either way. The `file` verb never overwrites: a page that already exists is refused (`REJECTED exists`) before anything is written.

### Read-path guard

A `PreToolUse` hook (`hooks/wiki_read_guard.py`, matcher `Grep|Bash|PowerShell`) keeps wiki content on the search path. It denies the call, and the denial message names the exact `search` command to use, for:

- a Grep tool call whose start (`path`, or the working directory when there is none) or whose `glob` (its fixed part, unless the glob is a `!` exclusion) lies in a wiki's content area;
- a Bash or PowerShell command in which `grep`, `egrep`, `fgrep`, `rg`, `findstr`, `Select-String` / `sls` (or `git grep`) searches such a path — named as an operand, fed from an upstream command in the same pipeline (`cat <page> | grep …`, `find <wiki> | xargs grep …`), or, for a recursive search that names no path, the working directory.

A wiki's content area is the wiki root itself (as the start of a search), `wiki/`, `raw/`, `.qmd/`, `index.md` and `log.md`; `SCHEMA.md`, the dotfile ledgers and any other file next to them are not protected. The guard covers every wiki marked with `.llmwiki`, active or not, applies when `wiki:off` is set, and applies to subagents; it reads no session state.

What it does not stop: the Read and Glob tools, a search that starts above the wiki (for example `grep -r … .` at the project root), and other shell routes (`cat`, `awk`, scripts, paths built at run time). It guards the read path; it is not a security boundary. It fails open: if the hook cannot parse a command or fails, the tool call proceeds, and the hook registration (`|| true`) lets a failure of the launcher itself through as well.

A wiki is meant to live in a directory of its own (see *Initializing a wiki*). If the root of the project you work in is also a wiki root — which that note advises against — a recursive search from that root, and a Grep without `path`, count as searches of the wiki and are denied; the denial then tells Claude to start the search in the directory that holds the files it wants (for example `src/`). Moving the wiki to its own directory avoids this.

There is no switch that lets Claude search a wiki with grep. To grep a wiki yourself, run grep in your own terminal.

### Check what a session read — `/wiki-reads`

`[wiki:on]` says that the wiki is on in the session; it does not say that a page was read. What was read is in the session's own log, which Claude Code writes, and the read-only verb `llmwiki reads <root> --sid <session_id> [--last <N>]` lists it: for each exchange you started, the wiki `search` calls and the wiki pages Read. **`/wiki-reads [--last=<N>] [--sid <id>] [--root <path>]`** runs it for the running session (user-run only) and copies the output as it is: `--last=<N>` lists only the last N exchanges, `--sid <id>` reads another session, `--root <path>` names the wiki. The report is made by code from the log, not from Claude's own account.

```
session <sid>  wiki <root>
exchange 1  2026-12-03T04:26:12.345Z  "pj:llm-wiki 進めろ"
  search  "$WIKI_ROOT"  --q "retry backoff 上限"  -> 2 pages: wiki/derived/retry.md, wiki/http.md
  read    wiki/derived/retry.md
  read    wiki/http.md  [subagent general-purpose]
  read    index.md  (not a page)
exchange 2  2026-12-03T04:30:01.002Z  "ありがとう"
  (no wiki reference)
summary: 1 of 2 exchanges referenced the wiki (search 1, pages read 2)
```

- **What counts.** A `search` call (Bash or PowerShell) whose result is not an error, unless its root operand is the absolute path of another wiki (the wiki's own root is left out of the line; a variable or a relative path is shown as written). A Read, whose result is not an error, of a page of this wiki: a `.md` file under `wiki/` other than `README.md`. Subagents' calls count and carry `[subagent <type>]`.
- **Listed, not counted.** A Read that failed (`(error)`); a Read of another protected file — `index.md`, `log.md`, anything under `raw/` or `.qmd/`, a file under `wiki/` that is not a page (`(not a page)`); any call of this plugin's own agents (`[llm-wiki:<agent>]`).
- **Not shown.** Glob, calls the read-path guard refused, other shell commands even when they open a wiki file (`cat`, `type`), other `llmwiki` verbs, MCP tools, browsing in `/wiki-view`, and Reads of `SCHEMA.md`.
- **Exchanges.** Counted as `/wiki-file --last` counts them: a message you typed. Subagent result notices, messages from other sessions, slash-command wrappers and compaction summaries do not start one, and the calls after them stay with the exchange before. A subagent's calls go to the exchange of their own prompt id; calls that cannot be placed are listed apart (`exchange not determined`), and calls recorded before your first message under `before the first exchange`.
- **Limits.** Claude Code logs only: a Pi session id answers `NO-SESSION-LOG <id>` (exit 2). It works while Claude Code keeps the log. Paths are compared as written in the log, without opening any file, and a wiki nested inside another wiki root is not told apart. Exit codes: 2 with `NOT-A-WIKI` or `NO-SESSION-LOG <id>`, 64 for a usage error.

### Search backend (optional external) — qmd

By default the query path is `index`: `llmwiki search <root> --q …` is a content
search over the page bodies. The query is cut into terms (ASCII words, katakana runs,
kanji runs); pages are ranked by the distinct terms they match, each weighted by how
rare it is across the wiki; the top k pages (default 10) are printed with their
matching lines and section headings. Frontmatter, `wiki/README.md` and `raw/` are
not searched — **no external dependency, deterministic**. A query with no usable term
(for example hiragana only) is a usage error (exit 64); a query that matches no page
prints nothing on stdout and one `[search] no page matched` line on stderr. For large
wikis you can opt in to **qmd (Quick Markdown Search)** — an external on-device
full-text engine (installed separately; ~GB models). Set `search_backend: qmd` in the
wiki's `SCHEMA.md` config; the `search` verb then dispatches internally to qmd and
returns qmd's ranked top-k in the same output shape, each page with its matching
lines.

- **Opt-in and isolated.** qmd is never bundled and adds no Python dependency (the
  `read/` layer shells out to the `qmd` CLI). All qmd state lives under
  `<wiki-root>/.qmd/` (project-local; the `wiki/` subtree only — `raw/` is never
  indexed). The two code gates (write allowlist, ingest transaction) are untouched;
  qmd only reads pages.
- **Correctness boundary.** Every qmd hit is filtered through `scan_pages` (the
  single page-ness authority), so `raw/` and `wiki/README.md` are never cited and
  the tier is still decided by path (D22) — never by qmd.
- **Build it with `/wiki-reindex`.** Run it once (and after large ingests) to build
  / refresh the project-local index (`qmd init` → `collection add wiki/` → `embed`
  → `update`). It writes only under `.qmd/`, is idempotent, and is a **no-op when
  `search_backend` is not `qmd` or qmd is not installed** (announce + exit, no
  crash). If qmd is unavailable at query time, `search` loud-announces one line and
  degrades to the index path — the same one-line degrade also covers a qmd error
  mid-query or an empty result (e.g. an index that was never built).
- **Query cost.** A query is sent as a typed document (a `vec:` line plus one
  `lex:` line per term) with `--no-rerank`, which skips both of qmd's
  model-backed stages (query expansion, reranking) and leaves only the embedding
  model. The `lex:` half also keeps a newly indexed page findable before its
  vectors exist, since `qmd update` indexes without embedding. Queries are
  bounded at 30s and degrade to the index path past it. **Index construction is
  not bounded**: skipping
  `/wiki-reindex` pushes it onto the first query, which then blocks inline for as
  long as embedding the wiki takes — minutes, with no ceiling. That is deliberate;
  a ceiling would abort the build partway rather than make it faster.

### Lint — `/wiki-lint`

Read-only. Runs the deterministic link / index graph checks (`llmwiki/lint/link_lint.py`, `llmwiki/core/wiki_index.py`, invoked as `llmwiki lint`) plus the transcript-only type-specific lint (v1), and reports a prioritized "next questions" list. Never writes.

A page written from a transcript does not quote the approval of a decision, so a `FLOOR-VIOLATION` alone does not show that a decision was unapproved: check the approval in the raw transcript the page names (`raw/derived/…`) before relying on the flag.

The transcript decision floor's affirmative-token check (`AFFIRMATIVE_TOKENS`, `transcript_floor.py`) is **English-only**. On a Japanese-language transcript, every decision candidate currently fails the check and fires `FLOOR-VIOLATION` — the floor is effectively inert for Japanese content and manual judgment applies instead. This is a known, accepted limitation (Japanese affirmation/negation is predominantly postfix and isn't reliably coverable by the same token approach), not a bug; the fail direction stays conservative (over-flagging, never a false admit).

### Articles, dated lines and updates

The pages a transcript produces (`/wiki-file`, `/wiki-ingest-sessions`, pi-log) are articles about the subjects the conversation dealt with, written for a reader who has not read the conversation. The rules are the plugin's own (`agents/wiki-ingest-extract.md`, section *Transcript: write the wiki's articles*), and each line is meant to stay true when it is read later without knowing when it was written:

- A statement of how things are now is in the present tense with the date it rests on — `(decided 2026-08-04)`, `(checked 2026-07-29 against duckdb 1.5.5)` — and names what was checked, with its version or commit when the conversation gives one; when it gives none, the page says the version is unknown.
- Something that happened in the subject (a release, a merge, a measure applied, a decision taken) is a bullet line that starts with its date, `- YYYY-MM-DD: …`, in the past tense. A date comes from the conversation when it states one, otherwise from the heading of the turn, which is UTC, so a turn between 00:00 and 09:00 in Japan carries the previous day; "yesterday" is never turned into a date.
- An alternative that was considered and not adopted is said to be so, in its own line next to the decision, with the reason.
- What will stop being true as the work moves on (what is next, what is still open, what is failing now) is not written; it belongs in the project's task tracker. How the conversation got there stays in `raw/` and the session log, and comes onto a page only where a reader of the subject would otherwise have to rediscover it.

Each turn of a Claude Code transcript in `raw/` is headed with where it came from, which the code decides from the log's record attributes: `**Human**:` for the person's side of the conversation, as far as the record tells, `**Assistant**:` for the agent, and other headings for a subagent and what is handed to it, a subagent's result, another agent session, text the harness injected, or a replayed conversation. Only a turn headed `**Human**:` is read as the approval of a decision. An approval given through a question dialog (`AskUserQuestion`) never reaches the transcript, so it is not read as one either; to have a decision recorded, state the approval in your own words. A Pi session log carries no such attribute: every Pi user message is headed `**Human**:`, including text the person did not type, such as the first message of a session started from a handoff.

**Updates are edits.** `begin` writes the list of the pages that already exist in the layer the origin can write — `wiki/derived/` for a projection origin (`/wiki-file`, `/wiki-ingest-sessions`, pi-log), `wiki/` outside `wiki/derived/` for `/wiki-ingest-docs` — one line per page with its path, title and the start of its first paragraph, and prints the path of that file as `catalog_path`. All three write-bearing commands pass it to Stage 1. When a source adds to a subject that has an article, Stage 1 proposes an update to that page instead of a new one: the present-tense statements are rewritten to say how things are now, what happened is added as new dated lines, and every existing dated line stays. Where the source and the page disagree, the statement with the later date is the current one and the earlier one stays as a dated line saying what was in place until then; when the dates cannot tell (two statements from the same day, say), both are kept and the disagreement is listed under `contradictions`. A bulk import (`/wiki-ingest-sessions`) processes sessions in start-time order, one transaction each; sessions can overlap in time, so that order is not the order of the messages, and which statement is newer is decided from the dates in the statements.

- **What is checked.** In every Stage 2 write — `apply-finish` and the `ingest-apply` verb, whatever the origin, documents included — each dated line of the page an update replaces is looked for in the new page. Nothing is rejected for a missing one: the engine adds each missing line at the end of the new page, under the heading `## Earlier dated lines` (under it, without a second heading, when the last heading of the page already is `## Earlier dated lines`), in the order the lines had in the old page and with their spacing normalized, and then writes the page. For each page where it added lines it prints one line on stderr, `CARRIED history <page> <n> of <m>`: `<n>` of the `<m>` dated lines of the old page were missing from the update and were put back. Nothing is printed for a page that lost none. A dated line is a bullet line (`-`, `*` or `+`) that starts with `YYYY-MM-DD`; differences in spacing are ignored, and frontmatter and fenced code are not counted. A page the `file` verb writes (the filing of a query answer) does not go through Stage 2 and is not looked at.
- **What is not checked.** Of the writing rules above, only dated-line retention is enforced by code at write time (separate from the metadata and safety gates), and it holds only dated lines: a fact in a paragraph, a table row or a heading that an update drops is not detected. A dated line that an update rewords counts as left out, so the page ends up with two lines, the old one under `## Earlier dated lines` and the new one where the update put it; a change of bullet mark, bold, final punctuation or line wrapping counts as rewording too. A page that an update replaces wholesale keeps only its dated lines, at the end of the page, and `CARRIED history` then reports `<n>` equal to `<m>` — the sign to check that page. The added lines are not moved back to the section they came from; a later update or an edit by hand may do that, because position and order are not compared. A correction to a dated line is made by hand in the page. Whether an update picked the right page, or the newer of two statements, is not checked either. `lint` does not check dated lines (it would need the previous version of the page).
- **Existing wikis.** The rules come with the plugin, so an existing wiki follows them without changes. Its `SCHEMA.md` is never rewritten; an administrator who wants it to match can copy the new `transcript` entry from `templates/SCHEMA.md` (optional — the older entry is not used).

### Promote — `/wiki-promote <wiki/derived/X.md>`

Promotes a derived synthesis page to source tier (`wiki/derived/X.md → wiki/X.md`) as a code-driven move plus inbound link-rewrite (`llmwiki/write/promote.py`), gated on explicit human approval and a contamination check. The flow is split across read-only and write verbs: `llmwiki declare` (Step 1 resolved-value declaration), read-only `llmwiki promote-check` (Step 2 pre-approval contamination preview, no move), then `llmwiki promote` (Step 3 move, only after approval). The only path from derived to source tier.

### View — `/wiki-view`

Starts a local HTML viewer for the active wiki — a `127.0.0.1`-bound HTTP server on port `17330` (`llmwiki-view view --serve`, wrapping `llmwiki/view/generate_wiki_view.py`, never externally reachable) that renders the wiki's Markdown pages to HTML on demand and turns `[[wikilinks]]` into navigable links between page views. Read-only — it does not write to the wiki. The wiki-root is resolved by the multi-scope resolver (`--root` > pj > workspace > CWD), so it no longer needs the CWD to be the wiki root; pass `--root <path>` to target one explicitly. The skill passes the running session's id (`--sid`), so pj resolves this session's own taskflow project rather than whichever session wrote its state last; a session with no project assigned skips pj.

- Serves `wiki/` + `wiki/derived/` only; `raw/` is **not** exposed.
- Each page shows a tier badge (**source** / **derived**), and pages are **tier-distinct**: a same-name `wiki/X.md` and `wiki/derived/X.md` are separate pages. A `[[X]]` whose basename resolves to both renders **both** as tier-labelled links (`X (source)` / `X (derived)`).
- A `[[link]]` with no target page is shown as a distinct, non-navigable "missing" link.
- **Hardened against untrusted page content**: page bodies are ingested from untrusted sources, so the rendered HTML is sanitized with `nh3` (scripts / event handlers / `javascript:` URLs stripped, wikilink markup preserved) and every response carries a strict `Content-Security-Policy` (`default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:`) as the second layer. Requests whose `Host` header is not a loopback name (`127.0.0.1` / `localhost` / `::1`) are refused with 403 (DNS-rebinding hardening).
- **Exclusive port bind**: the server refuses to start when the port is already in use (`allow_reuse_address` is disabled) instead of silently co-binding with a stale viewer for a *different* wiki — a stale server would otherwise answer some browser connections and show the wrong wiki. The bind error tells you to stop the old viewer or pass `--port <other>`.
- On start it prints the URL + page count (`[wiki-view] serving <N> pages at http://127.0.0.1:17330/ ...`). Stop it with the dedicated **`/wiki-view-stop`** skill, which kills the port-17330 listener cross-platform: on POSIX it runs `pkill -f "llmwiki-view view --serve"`; on Windows/Git Bash — where MSYS `pkill` cannot terminate the native `uv`/`python` processes — it kills by port with `netstat -ano | grep ":17330 " | grep LISTENING | tr -d "\r" | sed "s/.* //" | sort -u | xargs -r -I{} taskkill //F //PID {}`. Pass `--port <n>` to `/wiki-view-stop` if the viewer was started on a non-default port.

## Configuration & defaults (D3–D5)

Config lives in `SCHEMA.md` frontmatter (wiki-local) and is read by the plugin's own scripts, not by the Claude Code settings mechanism. Each axis resolves independently with the precedence **prompt-explicit > wiki-local config > built-in default** (D4); before any write the resolved value and its source are declared in one line (D5). Built-in defaults:

| Key | Default | Meaning |
|---|---|---|
| `activation_scope` | `scoped` | INERT — no code acts on it. A wiki is active when its `.llmwiki` marker resolves; silence it per session with `wiki:off` |
| `read_grounding` | `implicit` | INERT — no code acts on it. The hook always injects the implicit read-grounding text |
| `write_mode` | `explicit` | Confirm before applying writes (D3); `implicit` skips confirmation with a loud session-start notice |
| `write_autocommit` | `auto` | INERT — the engine invokes no git; retained for config stability |
| `override_scope` | `operation` | A prompt override applies to one operation; `session` makes it sticky |
| `apply_fanout_k` | `10` | ≤K touched pages inline; >K fans out per-cluster (D23) |
| `max_count` | `100` | Write-count budget: the per-apply-worker page limit, and the ingest-grain gate — a touched set larger than this escalates to the human gate (F2) |
| `max_bytes` | `10485760` | Write-size budget per write session (10 MiB); overflow escalates to the human gate |
| `search_backend` | `index` | Query read path: `index` (default, no external dep) or `qmd` (opt-in external full-text backend) |
| `qmd_bin` | `qmd` | qmd binary resolved via PATH (used only when `search_backend=qmd`) |
| `qmd_page_threshold` | `100` | Use qmd only when the wiki holds more than this many pages (below it, index-direct) |

The ingest journal checkpoint is taken on every run (D14): `write_mode` controls only whether a confirmation precedes applying writes. Three confirmations do not depend on it: the `/wiki-file --whole-session` page preview, the `/wiki-ingest-sessions --refile` confirmation, and the approval of content that a wiki-query filing had to produce. The engine never commits to git.

`max_bytes` is enforced **cumulatively**, not per write: on a fanned-out ingest (`apply_fanout_k`), the running byte total carries across every cluster in the same transaction, so a combined-over-budget fanout is rejected (`REJECTED budget`, the whole transaction rolled back) even when each individual cluster is under the limit on its own. The same budget also gates a direct page write (the `file` verb, e.g. filing a query answer) using the wiki's configured `max_count`/`max_bytes` rather than a hardcoded default.

## File layout

```
plugins/llm-wiki/
  .claude-plugin/plugin.json   # manifest: name / description / version / author.name
  hooks/
    hooks.json                 # UserPromptSubmit -> wiki_marker_inject.py; PreToolUse (Grep|Bash|PowerShell) -> wiki_read_guard.py; PostToolUse (Write|Edit) -> wiki_note_offer.py; PostToolUse (Agent|Task) -> wiki_sweep_capture.py
    wiki_marker_inject.py      # resolve active wiki -> inject "wiki-active" + "active wiki:" line + the search command; silent when dormant
    wiki_read_guard.py         # deny Grep / grep / rg / findstr / Select-String over wiki content, naming the search command; fail-open
    wiki_note_offer.py         # after a project note is saved in specs/ or investigations/ (pj scope, main thread, once per note per session): cue a one-line /wiki-file offer; fail-silent
    wiki_sweep_capture.py      # after a sweep's Stage subagent returns: save its reply to the path sweep-next registered (stdlib only; fail-open)
  agents/
    wiki-ingest-extract.md     # Stage1 extract (tools: Read; no write tool)
    wiki-ingest-apply.md       # Stage2 apply (authors a page manifest; no write tool)
    wiki-lint.md               # read-centric lint subagent
  skills/                      # all user-facing entries are skills (bare /wiki-*; no plugin namespace prefix)
    wiki-ingest-docs/SKILL.md     # /wiki-ingest-docs (document ingest; single file / glob / directory)
    wiki-file/SKILL.md            # /wiki-file (file the latest exchange of the RUNNING session, or --whole-session; source/kind/cutoff fixed)
    wiki-ingest-sessions/SKILL.md # /wiki-ingest-sessions (Path B: ingest a resolved cc-log session set)
    wiki-init/SKILL.md            # /wiki-init (interactive scope select -> llmwiki init)
    wiki-lint/SKILL.md            # /wiki-lint (read-only lint dispatch)
    wiki-promote/SKILL.md         # /wiki-promote (derived -> source)
    wiki-query/SKILL.md           # query skill (how to look up with search and read its results)
    wiki-reads/SKILL.md           # /wiki-reads (user-run: which wiki searches and pages a session read, per exchange; code-made report)
    wiki-reindex/SKILL.md         # /wiki-reindex (rebuild the optional qmd search index; .qmd/ only)
    wiki-view/SKILL.md            # /wiki-view (start the local HTML page viewer)
    wiki-view-stop/SKILL.md       # /wiki-view-stop (stop the viewer; frees port 17330 cross-platform)
  llmwiki/                     # path-imported package (no install); deterministic engine
    __init__.py                # version + public re-exports
    cli.py                     # verb dispatch (branch-local lazy imports enforce the read-only profile)
    core/                      # single-authority, dep-free
      wiki_index.py marker.py config_resolver.py wiki_root_resolver.py wiki_log.py content_hash.py wiki_toggle.py note_offer.py read_guard.py catalog.py history.py   # wiki_toggle: per-session wiki:on|off state; note_offer: judges the /wiki-file offer after a project note is saved and keeps its per-session state; read_guard: judges Grep / Bash / PowerShell searches over wiki content and lists the llmwiki calls in a command (for reads); catalog: the list of existing pages that begin writes for Stage 1; history: adds back the dated lines an update leaves out
    write/                     # allowlist write gates + promote
      write_tool.py transaction.py promote.py
    ingest/                    # duckdb
      ingest_driver.py frontends.py redaction.py transcript_floor.py
      sweep.py                   # sweep-start / sweep-next: the sweep's state file, item loop, counters, questions, summary
      cc_log_project.py ledger.py cc_views.sql   # fork-aware cc-log projector + turn-hash dedup ledger + vendored SQL views
      cc_reads.py                # stdlib only (no duckdb): per exchange, the wiki searches and page Reads recorded in a CC session log (the reads verb)
    read/                      # dep-free read paths (qmd is an external CLI shell-out, not a Python dep)
      query.py qmd_search.py
    lint/   link_lint.py       # graph/index lint
    view/   generate_wiki_view.py  # local HTML viewer (markdown)
    init/   wiki_init.py       # wiki initializer
  bin/                         # CLI entrypoints (PEP 723 dep decls; uv run)
    llmwiki                    # dep-free: resolve-root scan-pages search file declare promote-check promote lint init marker-detect ingest-apply floor-check reindex reads
    llmwiki-ingest             # duckdb:   ingest {begin|plan-fanout|finish|apply-finish|abort|enumerate|session-plan|project-batch|project-batch-cleanup|sweep-start|sweep-next}
    llmwiki-view               # markdown: view --serve
  pyproject.toml               # version / requires-python / extras(doc); runtime is not installed
  templates/                   # what a new wiki instance is initialized from
    .llmwiki SCHEMA.md index.md log.md raw/ wiki/
```

## License

[MIT](../../LICENSE)
