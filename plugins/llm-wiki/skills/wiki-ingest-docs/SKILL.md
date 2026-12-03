---
name: wiki-ingest-docs
description: Ingest a 3rd-party DOCUMENT into the active wiki via the 2-stage extract→apply core. Accepts a single file OR a glob / directory (expanded by the driver, ingested one file per transaction); the driver's `sweep-start` / `sweep-next` verbs run the loop, counters, failure routes, questions and summary in code, and this skill only carries out the action each call returns. To file the conversation you are having, use `/wiki-file`; to ingest OTHER sessions' logs, use `/wiki-ingest-sessions`. Explicit write-bearing skill (hook-independent). Usage `/wiki-ingest-docs <path-or-glob> [doc_type=...] [external=...]`.
disable-model-invocation: true
allowed-tools: Bash(uv run --script *), Agent, AskUserQuestion
---

# /wiki-ingest-docs

Arguments: `$ARGUMENTS`

You run the ingest of a 3rd-party DOCUMENT source: one file, or a glob / directory ingested one file per transaction. The `ingest_driver.py` CLI owns the whole run — whether the token is one file or a glob / directory, the file list and its order, the loop, the counters, the route taken on every failure, the questions and when they are asked, the summary, and every transaction. You (1) resolve the wiki root, (2) start the run with `sweep-start`, and (3) carry out, one after another, the single action that `sweep-start` and then `sweep-next` return: start the subagents it names, ask the question it holds, show the lines it gives you. You author no wiki page: the Stage2 subagent authors page content and returns a manifest, and the driver's `apply-finish` applies it through the allowlist write tool (`write_tool.WriteSession`) inside that file's transaction.

**This command's object is a DOCUMENT** — a 3rd-party source you are dropping into the raw collection. Conversations are a different object with their own commands: use `/wiki-file` to file the session you are having, and `/wiki-ingest-sessions` to ingest OTHER sessions' logs. All three converge on the same 2-stage core; they differ only in what they point it at.

## THE ONE UN-DROPPABLE INVARIANT (read first, never bypass)

> The whole ingest of ONE file is ONE file-journal transaction (git-independent; supersedes D21), owned **entirely by `ingest_driver.py`**, not by you. The driver acquires `.llmwiki.lock` and opens the write-ahead undo journal `.llmwiki.txn.d/` before the front-end, performs exactly ONE `commit` or `rollback`, and always releases the lock; the transaction state lives on disk in the `.llmwiki.txn` sidecar and the run's state in its own temporary directory. You never thread a journal, a budget, a lock or a hash. Every byte of a page passes through `write_tool.WriteSession` inside the driver; NEITHER LLM stage has a write tool (`tools: Read`), and Stage1, which alone reads the untrusted raw source, can write nothing. Trust is decided by *location* (`wiki/` vs `wiki/derived/`), not by the LLM. No git is invoked anywhere. (driver-plan §2/§3; design D17/D19/D20/D23; gitless-journal-transaction.md.)

If any step would write a wiki page outside the Stage2 allowlist tool, or would have you thread transaction state by hand, STOP and report `[BLOCKED: write outside transaction/allowlist]`.

> **Model requirement — run it on a capable model.** Each action must be carried out exactly as given; a model that drops a subagent start or alters its prompt makes that file fail.

> **Execution discipline — each rule is a hard rule, not style.**
>
> - **NEVER delegate the run.** YOU run `sweep-start` and `sweep-next` and carry out their actions. Do NOT hand any of it to a general-purpose subagent. The ONLY Agent-tool starts are the entries of an action's `dispatch` list.
> - **NEVER script the run.** No bash/python/PowerShell scripts wrapping or looping the driver verbs. One driver verb = one Bash invocation, and you never run `enumerate`, `begin`, `plan-fanout`, `apply-finish` or `finish` yourself: the driver does.
> - **NEVER parse driver stdout with tools.** No `jq` / `ConvertFrom-Json` / improvised parsers; the stdout JSON is small and you read its fields directly.
> - **NEVER change an action.** Pass a `dispatch` entry's `subagent_type` and `prompt` to the Agent tool exactly as given — not one character changed, added or removed, and the last line of the prompt kept — and run it in the foreground (`run_in_background` false). Never write a subagent's reply to a file yourself: the plugin's capture hook saves it to the path the code registered, and a prompt that differs from the one the code issued is not saved.
> - **NEVER hand-clear a stuck transaction.** Never delete or move a residual `.llmwiki.lock` / `.llmwiki.txn` / `.llmwiki.txn.d`. A transaction-residue signal is handled only as the section "Transaction-residue rule — stop and report" (at the end) says.
> - **If you lose your place** (for example after the context was compacted), run `sweep-next` with `--pending`: it prints the action that is waiting and changes nothing.

## Step 0 — Parse arguments (deterministic, do not guess)

Parse `$ARGUMENTS` into the source token (the file, glob or directory) plus any axis overrides (`write_mode=...`, `apply_fanout_k=...`, `doc_type=...`, `external=...`) and the optional `--root <path>` (strip it first; it is not a `key=value` axis). The driver decides whether the token is a single file or a glob / directory: do not infer it, and do not expand a glob yourself. Pass the token double-quoted so the shell does not expand `*`, `?` or `[`. On Windows under Git Bash, write an absolute token in drive form (`C:/docs/**/*.md`): an MSYS-form glob (`/c/docs/**/*.md`) reaches the driver unconverted and matches nothing. A relative token is resolved against the process working directory: run every command of this skill from the same directory and do not `cd` in between.

> **`external=` — where the value goes, and where it does NOT.** It is a citation permalink for the DOCUMENT this skill ingests. You never write it into page frontmatter and never hand it to a stage worker: the driver appends it to the wiki-root source-ref ledger `.llmwiki.source-ref.jsonl` (an append-only driver-written state file, journaled inside the transaction and out of reach of the allowlist write tool; absolute paths are never recorded). It is valid ONLY on the FE-B origin this skill uses.

> **NEVER pass `--kind` from this skill (D11).** The driver's fail-closed `.jsonl` gate stays reachable only while the kind is left to `auto`: `/wiki-ingest-docs ./docs/` can enumerate a session log sitting in the tree and the gate refuses it per file. `sweep-start` does not accept `--kind`. Session logs are not this command's object: use `/wiki-file` for the conversation you are having, `/wiki-ingest-sessions` for other sessions' logs.

## Step 1 — Resolve `WIKI_ROOT` (multi-scope; do not hardcode the CWD)

The wiki root is resolved, not assumed to be the CWD. Resolve it via `wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit `--root <path>` from `$ARGUMENTS` as the top override. Also capture the running session's own id as `SID` via the `${CLAUDE_SESSION_ID}` skill-template substitution (the harness replaces the placeholder with the literal session id before you see this text) and thread it as `--sid`, so the resolver's session-aware pj fast-path fires instead of degrading to a scan that can cross-talk between concurrent sessions:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki resolve-root --sid "${CLAUDE_SESSION_ID}"
```

Add `--root <path>` to the command when the user passed one. Each command runs in a fresh shell, so no variable carries over: in the commands below, `$WIKI_ROOT` stands for the root printed on line 1 and `$SID` for this session's id (`${CLAUDE_SESSION_ID}`). Write those values into each command.

The `resolve-root` verb prints ONE VALUE PER LINE on stdout — `<root>` on line 1, `<scope>` on line 2. Do NOT split on a tab. If it exits non-zero (`NO-WIKI`), no wiki resolved: report that this skill requires an active wiki (pass `--root <path>` or run from a wiki root) and STOP. Before acting, show the user the resolved root and scope (e.g. `active wiki: <root> (scope: pj|workspace|cwd|child|prompt)`).

## Step 2 — `sweep-start`: begin the run

One command starts the run. It resolves `write_mode`, decides single file or glob / directory, expands a glob in the driver (never in the shell), and returns the first action. It opens no transaction before the questions it holds are answered. Write each optional line only when it applies, with its value filled in; never write a line that has no value:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-start \
  "$WIKI_ROOT" --sid="$SID" --items=docs \
  --source="$SOURCE" \
  --doc_type="$DOC_TYPE" \
  --external="$EXTERNAL" \
  --write_mode="$WRITE_MODE" \
  --apply_fanout_k="$APPLY_FANOUT_K" \
  --no-question-tool
```

Here `$SOURCE` is the source token from Step 0. Write `--doc_type`, `--external`, `--write_mode` and `--apply_fanout_k` only when `$ARGUMENTS` carried that override; never copy a value you read from the driver into an override. Write `--no-question-tool` when your environment gives you no tool for asking the user multiple-choice questions. Whether the run asks the user follows `write_mode`, which the code resolves (an override first, then the wiki's setting, then `explicit`): only `implicit` skips every question (the head question of a glob / directory and the per-file question about the proposed pages); `explicit`, or any value it does not recognise, asks. A run that would ask and has no question tool stops before any file is listed: nothing is locked or written, and `report` says it needs an interactive session or a deliberate `write_mode=implicit`.

If `sweep-start` exits non-zero, report its stderr and stop. Exit 2 with no JSON means zero files matched (including "all matches excluded"), the glob could not be expanded, the wiki root has no marker, or an unfinished run exists for this wiki root and session: continue it with `sweep-next` and `--pending`, or end it with `sweep-next` and `--cancel`. Exit 64 is a usage error. Nothing was locked or written.

## Step 3 — Carry out each action, then call `sweep-next`

Every `sweep-start` and `sweep-next` prints one JSON object on stdout: `{"action": ..., "report": [...], "dispatch": [...], "ask": {...}}`. First show the user every line of `report`, in order, as written (the pattern and base directory, the declaration, redaction flags, status lines, the pages written and `CARRIED history` lines; the code decides what they say). Then act on `action`:

- **`dispatch`** — Start every entry of `dispatch` with the Agent tool: its `subagent_type` and `prompt` exactly as given, its `description` as given, in the foreground (`run_in_background` false). When there are several entries, start them all in one message. Write nothing to any file. When every subagent has returned, call `sweep-next`:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-next "$WIKI_ROOT" --sid="$SID"
```

- **`ask`** — Ask the user `ask.question` with the choices `ask.options` (show their `label`s); the question can be the head question of a glob / directory run, or the proposed pages of one file. The transaction of a file is open while its pages are asked about. If your environment gives you a tool for asking the user multiple-choice questions, ask with that tool. If it does not, `ask.no_tool` is `cancel`: do NOT ask in the chat — a transaction may be open — and answer with `ask.cancel_answer`. Proceed only on explicit approval: the user picks an option, or a free-text answer plainly picks one; return that option's `answer`. Anything else cancels: an answer that does not plainly approve, an answer that adds conditions or corrections ("drop the second page", "change the title"), the question closed without an answer, or the question tool failing; return `ask.cancel_answer` for it. Do not let the user pick or edit pages inside the list. Then call:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-next "$WIKI_ROOT" --sid="$SID" --answer="$ANSWER"
```

  A non-interactive run (`claude -p` and other automated callers) cannot answer a question and must not guess one: report that the run needs an interactive session or a deliberate `write_mode=implicit` override, and end the run with `sweep-next` and `--cancel`. The code asks each question once; do NOT ask it again yourself, and ask nothing the code did not hold.

- **`done`** — The run is over. `report` holds the summary and a `cleaned up <dir>` line; show it and stop.

- **`stopped`** — The run ended on transaction residue or on "not a wiki root". Show `report` and follow the section "Transaction-residue rule — stop and report" below. The code has already removed its temporary directory.

To end a run early (the user withdraws, or a question cannot be answered), run `sweep-next` with `--cancel`: it rolls back the one transaction this run itself opened, if any, removes the temporary directory and returns the summary.

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-next "$WIKI_ROOT" --sid="$SID" --cancel
```

Use `--pending` in place of `--cancel` to print the waiting action again.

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

⟦INGEST-DISCIPLINE⟧ Before every driver call, re-confirm: no delegation, no wrapper scripts, no stdout-parsing tools, no manual lock removal — one verb, one Bash call.
