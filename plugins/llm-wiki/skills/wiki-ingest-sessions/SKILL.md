---
name: wiki-ingest-sessions
description: Ingest EVERY cc-log session of the active wiki's resolved scope (Path B) into the wiki via the same 2-stage extract→apply core as /wiki-ingest-docs. The driver's `sweep-start` / `sweep-next` verbs resolve the session-id SET (ts-ascending; the set follows `--workspace` / `--pj <name>` / the resolved wiki scope) and run the whole loop in code — order, counters, failure routes, questions and summary — while this skill only carries out the action each call returns; each session is ingested in its OWN independent transaction (one sid = one begin→finish, `--kind=fe_b_prime`). With `--refile` each session's own turns that the ledger already holds are shown to Stage1 again, after one confirmation. Explicit write-bearing skill (hook-independent). Usage `/wiki-ingest-sessions [--workspace | --pj <name>] [--root <path>] [--focus "<subject or kind>" | --no-focus] [--refile] [doc_type=...] [write_mode=...] [apply_fanout_k=...]`.
disable-model-invocation: true
allowed-tools: Bash(uv run --script *), Agent, AskUserQuestion
---

# /wiki-ingest-sessions

Arguments: `$ARGUMENTS`

You run the Path B sweep: every cc-log session of the resolved set, ingested one session per transaction. The `ingest_driver.py` CLI owns the whole sweep — the session set and its order, the loop, the counters, the route taken on every failure, the questions and when they are asked, the summary, and every transaction. You (1) resolve the wiki root, (2) start the sweep with `sweep-start`, and (3) carry out, one after another, the single action that `sweep-start` and then `sweep-next` return: start the subagents it names, ask the question it holds, show the lines it gives you. You author no wiki page: the Stage2 subagent authors page content and returns a manifest, and the driver's `apply-finish` applies it through the allowlist write tool (`write_tool.WriteSession`) inside that session's transaction.

## THE ONE UN-DROPPABLE INVARIANT (read first, never bypass)

> The whole ingest of ONE session is ONE file-journal transaction (git-independent; supersedes D21), owned **entirely by `ingest_driver.py`**, not by you. The driver acquires `.llmwiki.lock` and opens the write-ahead undo journal `.llmwiki.txn.d/` before the front-end, performs exactly ONE `commit` or `rollback`, and always releases the lock; the transaction state lives on disk in the `.llmwiki.txn` sidecar and the sweep's state in its own temporary directory. You never thread a journal, a budget, a lock or a hash. Every byte of a page passes through `write_tool.WriteSession` inside the driver; NEITHER LLM stage has a write tool (`tools: Read`), and Stage1, which alone reads the untrusted projected transcript, can write nothing. Trust is decided by *location* (`wiki/` vs `wiki/derived/`), not by the LLM. No git is invoked anywhere. (driver-plan §2/§3; design D17/D19/D20/D23; gitless-journal-transaction.md.)

If any step would write a wiki page outside the Stage2 allowlist tool, or would have you thread transaction state by hand, STOP and report `[BLOCKED: write outside transaction/allowlist]`.

> **Model requirement — run it on a capable model.** Each action must be carried out exactly as given; a model that drops a subagent start or alters its prompt makes that session fail.

> **Execution discipline — a real Path B run has failed by violating every rule below; each is a hard rule, not style.**
>
> - **NEVER delegate the loop.** YOU — the session running this skill — run `sweep-start` and `sweep-next` and carry out their actions. Do NOT hand any of it to a general-purpose subagent. The ONLY Agent-tool starts in this skill are the entries of an action's `dispatch` list; a delegated orchestrator cannot start them and will improvise a broken harness.
> - **NEVER script the loop.** Do NOT write bash/python/PowerShell scripts that wrap or loop the driver verbs. One driver verb = one Bash invocation, and you never run `begin`, `plan-fanout`, `apply-finish` or `finish` yourself: `sweep-next` does.
> - **NEVER parse driver stdout with tools.** No `jq`, no `ConvertFrom-Json`, no improvised parsers; the stdout JSON is small and you read its fields directly.
> - **NEVER change an action.** Pass a `dispatch` entry's `subagent_type` and `prompt` to the Agent tool exactly as given — not one character changed, added or removed, and the last line of the prompt kept — and run it in the foreground (`run_in_background` false). Never write a subagent's reply to a file yourself: the plugin's capture hook saves it to the path the code registered, and a prompt that differs from the one the code issued is not saved.
> - **NEVER hand-clear a stuck transaction.** Never delete or move a residual `.llmwiki.lock` / `.llmwiki.txn` / `.llmwiki.txn.d`. When `sweep-start`, `sweep-next` or an action reports transaction residue, follow only the section "Transaction-residue rule — stop and report" (at the end).
> - **If you lose your place** (for example after the context was compacted), run `sweep-next` with `--pending`: it prints the action that is waiting and changes nothing.

## Step 0 — Parse arguments (deterministic, do not guess)

Parse `$ARGUMENTS` into:

- `--workspace` — optional explicit selector (a bare boolean flag, no value): every session registered across the whole workspace's `_projects/_state/*.json` is planned. Mutually exclusive with `--pj`; if both are given, `--workspace` wins.
- `--pj <name>` — optional project selector (`--pj <name>` or `--pj=<name>`): only the sessions assigned to `<name>` are planned. When `--pj` and `--workspace` are both absent, the driver follows the resolved wiki scope (`$WIKI_SCOPE` from Step 1). Do not pass a project name from the CWD and do not guess a scope: the driver resolves the session set, and if it cannot, it says so and you report that.
- `--root <path>` — optional top-override for the wiki root. It is not a `key=value` axis; strip it before the axis parse.
- `--focus "<subject or kind>"` (or `--focus=<text>`) — optional naming of the save target: a subject (e.g. `retry と backoff`) or a kind (e.g. `決定と仕様だけ`). It reaches Stage1 as context only. `--no-focus` is the user's explicit instruction to go ahead without a target. When both are given, `--focus` wins. Neither is an axis.
- `--refile` — optional bare flag. It shows Stage1 again the turns each session already owns in the ledger, after one confirmation that the driver asks.
- axis overrides (`doc_type=...`, `write_mode=...`, `apply_fanout_k=...`) — they apply identically to every session. **`external=` is NOT an axis of this skill**: a citation permalink belongs to a 3rd-party document, Path B has no external original, and the driver rejects it. If the invocation carries an `external=` token, say it does not apply here and drop it.

## Step 1 — Resolve `WIKI_ROOT` (multi-scope; do not hardcode the CWD)

The wiki root is resolved, not assumed to be the CWD. Resolve it via `wiki_root_resolver` (scopes: prompt>pj>workspace>cwd>child), honoring an explicit `--root <path>` from Step 0 as the top override. Also capture the running session's own id as `SID` via the `${CLAUDE_SESSION_ID}` skill-template substitution (the harness replaces the placeholder with the literal session id before you see this text) and thread it as `--sid`, so the resolver's session-aware pj fast-path fires instead of degrading to a scan that can cross-talk between concurrent sessions:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki resolve-root --sid "${CLAUDE_SESSION_ID}"
```

Add `--root <path>` to the command when the user passed one. Each command runs in a fresh shell, so no variable carries over: in the commands below, `$WIKI_ROOT` stands for the root printed on line 1, `$WIKI_SCOPE` for the scope on line 2, and `$SID` for this session's id (`${CLAUDE_SESSION_ID}`). Write those values into each command.

The `resolve-root` verb prints ONE VALUE PER LINE on stdout — `<root>` on line 1, `<scope>` on line 2. Do NOT split on a tab, and do NOT let `$WIKI_SCOPE` come out empty: the driver rejects an empty `--scope=` as a usage error (exit 64). If it exits non-zero (`NO-WIKI`), no wiki resolved: report that this skill requires an active wiki (pass `--root <path>` or run from a wiki root) and STOP. Before acting, show the user the resolved root and scope (e.g. `active wiki: <root> (scope: pj|workspace|cwd|child|prompt)`).

## Step 2 — `sweep-start`: resolve the session set and begin the sweep

One command starts the sweep. It resolves the session-id set (ts-ascending), projects all their turns in one scan, resolves `write_mode`, and returns the first action. It opens no transaction before the questions it holds are answered. Write exactly one of the three selector lines: `--workspace` when Step 0 had it, else `--pj="$PJ"` when Step 0 had `--pj`, else `--scope="$WIKI_SCOPE"`. Write each of the other optional lines only when it applies, with its value filled in; never write a line that has no value:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-start \
  "$WIKI_ROOT" --sid="$SID" --items=sessions \
  --workspace \
  --pj="$PJ" \
  --scope="$WIKI_SCOPE" \
  --focus="$FOCUS" \
  --no-focus \
  --refile \
  --doc_type="$DOC_TYPE" \
  --write_mode="$WRITE_MODE" \
  --apply_fanout_k="$APPLY_FANOUT_K"
```

Here `$PJ` is the `--pj` value and `$FOCUS` the `--focus` text from Step 0 (put the text inside the double quotes and escape any double quote in it). Write `--refile` and `--no-focus` only when the user passed them, and `--write_mode`, `--apply_fanout_k` and `--doc_type` only when `$ARGUMENTS` carried that override; never copy a value you read from the driver into an override. Whether the sweep asks the user follows `write_mode`, which the code resolves (an override first, then the wiki's setting, then `explicit`): only `implicit` skips the confirmation questions; `explicit`, or any value it does not recognise, asks.

If `sweep-start` exits non-zero, report its stderr and stop. Exit 2 with no JSON means the set or config could not be resolved (zero matches; a no-args `pj`/`prompt` scope with no active taskflow project, in which case report the driver's guidance to pass `--pj <name>`; a non-wiki-root), or that an unfinished sweep exists for this wiki root and session: continue it with `sweep-next` and `--pending`, or end it with `sweep-next` and `--cancel`. Exit 64 is a usage error. Nothing was locked or written.

**Scope note (`--pj` coverage limit):** `--pj <name>` resolves the set from taskflow's `_projects/_state/*.json` entries whose `project == <name>`, so only sessions taskflow registered for that project. `--workspace` widens it to every `_state` entry. To ingest every CC session of the current project regardless of taskflow registration, omit both flags on a cwd-scoped wiki.

## Step 3 — Carry out each action, then call `sweep-next`

Every `sweep-start` and `sweep-next` prints one JSON object on stdout: `{"action": ..., "report": [...], "dispatch": [...], "ask": {...}}`. First show the user every line of `report`, in order, as written (status lines, the declaration, redaction flags and `CARRIED history` lines; the code decides what they say). Then act on `action`:

- **`dispatch`** — Start every entry of `dispatch` with the Agent tool: its `subagent_type` and `prompt` exactly as given, its `description` as given, in the foreground (`run_in_background` false). When there are several entries, start them all in one message. Write nothing to any file. When every subagent has returned, call `sweep-next`:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-next "$WIKI_ROOT" --sid="$SID"
```

- **`ask`** — Ask the user `ask.question` with the choices `ask.options` (show their `label`s). If your environment gives you a tool for asking the user multiple-choice questions, ask with that tool. If it does not, ask in the chat when `ask.no_tool` is `chat`: print the question and the choices, then end your turn; the user's next message is the answer. Proceed only on explicit approval: the user picks an option, or a free-text answer plainly picks one; return that option's `answer`. Anything else cancels: an answer that does not plainly approve, an answer that adds conditions, the question closed without an answer, or the question tool failing; return `ask.cancel_answer` for it. Then call:

```bash
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest sweep-next "$WIKI_ROOT" --sid="$SID" --answer="$ANSWER"
```

  A non-interactive run (`claude -p` and other automated callers) cannot answer a question and must not guess one. Nothing has been locked or written when a question comes before the loop, so stop and report that the run needs `--focus "<subject or kind>"` or `--no-focus`, an interactive session (a `--refile` run always needs one), or a deliberate `write_mode=implicit` override, and end the sweep with `sweep-next` and `--cancel`. The code asks each question once for the whole sweep; do NOT ask it again yourself, and ask nothing the code did not hold.

- **`done`** — The sweep is over. `report` holds the summary and a `cleaned up <dir>` line; show it and stop.

- **`stopped`** — The sweep ended on transaction residue or on "not a wiki root". Show `report` and follow the section "Transaction-residue rule — stop and report" below. The code has already removed its temporary directory.

To end a sweep early (the user withdraws, or a question cannot be answered), run `sweep-next` with `--cancel`: it rolls back the one transaction this sweep itself opened, if any, removes the temporary directory and returns the summary.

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
