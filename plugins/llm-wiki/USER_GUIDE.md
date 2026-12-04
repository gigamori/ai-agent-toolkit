# llm-wiki — User Guide

A friendly, task-oriented walkthrough for **using** llm-wiki day to day. It assumes
no knowledge of the plugin's internals. If you want the design rationale, code
layout, or the full option reference, see the [README](README.md); this guide
sticks to *what you do* and *what happens*.

[日本語版はこちら](USER_GUIDE_ja.md)

---

## 1. What llm-wiki is, in one minute

llm-wiki turns your scattered sources — documents, notes, command outputs, chat/session
logs — into a small **wiki of Markdown pages** that Claude writes and keeps up to date,
and that you can then **ask questions against**.

Two ideas are worth knowing up front:

- **A wiki is just a folder.** It holds your source material, the pages Claude wrote,
  a catalog, and a log. There is no database and no server. You can open every file
  yourself, and you version it (or not) however you like — llm-wiki never touches git.
- **Trust is decided by *where a page lives*.** Pages under `wiki/` are treated as
  established facts you can cite. Pages under `wiki/derived/` are Claude's own
  synthesis, kept separate until you explicitly *promote* them. You always know which
  is which by the folder.

```mermaid
flowchart LR
    DER["wiki/derived/<br/>Claude's synthesis"] -- "/wiki-promote<br/>(after you approve)" --> SRC["wiki/<br/>established facts"]
    ASK["Questions cite<br/>by page path"] -.-> DER
    ASK -.-> SRC
```

You interact with it entirely through Claude Code — a few slash commands plus plain
natural-language questions.

---

## 2. Before you start

- **Claude Code** with the plugin installed:

  ```
  /plugin marketplace add gigamori/ai-agent-toolkit
  /plugin install llm-wiki@ai-agent-toolkit
  ```

- **[uv](https://docs.astral.sh/uv/)** on your PATH. The plugin runs its engine with
  `uv run`; you don't install anything else. The everyday read/query path has **no
  extra dependencies**.

Once the plugin is enabled it activates on its own the moment you're working inside a
wiki — there's no separate "turn it on" step.

---

## 3. Create your wiki

Run:

```
/wiki-init
```

It asks where to put the wiki and creates it as a plain folder. If you'd rather skip
the menu, point it straight at a location:

```
/wiki-init --root ./path/to/wiki
```

That's it — you now have a wiki folder containing an empty catalog, a log, and the
`raw/` and `wiki/` subfolders that will fill up as you use it.

---

## 4. The everyday loop

Keep working from your project folder as usual: a project (pj) or workspace wiki is
found automatically (see §5); for a wiki anywhere else, pass `--root <path>` to any
command. Each turn, Claude quietly shows a line like `active wiki: <path>` so you always
know which wiki you're in. When no wiki is found, the plugin adds nothing to your
prompts; the one thing it still does is refuse a Grep or `grep`-style search aimed at a
wiki's content, wherever you run it from (see §7).

```mermaid
flowchart LR
    ING["Add a document<br/>/wiki-ingest-docs"] --> WIKI[("Your wiki<br/>Markdown pages")]
    FILE["File this conversation<br/>/wiki-file"] --> WIKI
    WIKI --> ASK["Ask questions<br/>(plain language)"]
    ASK --> FILE
    WIKI --> LINT["Keep healthy<br/>/wiki-lint"]
    WIKI --> VIEW["Browse<br/>/wiki-view"]
    WIKI --> PROM["Promote<br/>/wiki-promote"]
    PROM --> WIKI
```

### Add a document — `/wiki-ingest-docs`

Each command is named after **what you are putting in**: a document, this conversation,
or other sessions' logs. For a document, point it at a file, a folder, or a quoted glob (relative paths are resolved from the directory you run the command in):

```
/wiki-ingest-docs ./docs/rfc-routing.md     # one document
/wiki-ingest-docs "./docs/**/*.md"          # many files at once (quote the glob!)
/wiki-ingest-docs ./docs/                   # a whole folder (text files only)
```

On Windows under Git Bash, write an absolute glob in drive form (`"C:/docs/**/*.md"`): an MSYS-form glob such as `"/c/docs/**/*.md"` is passed on unconverted and matches nothing.

Optionally attach a link so answers can cite the original:

```
/wiki-ingest-docs ./docs/rfc.md external=https://example.com/rfc
```

Where that link ends up: in the wiki's own **source-ref ledger** — a file named
`.llmwiki.source-ref.jsonl` at the wiki root. Each ingested source appends one line
there recording the link alongside the copy's path under `raw/`, its content hash, and
the date. It is not written into the page itself. Nothing about your machine goes in:
local absolute paths are never recorded. The ledger is written by the engine, not by
Claude, and it lives inside the same transaction as everything else — if an ingest
rolls back, its line goes with it.

The link belongs to **documents only**. `/wiki-file` and `/wiki-ingest-sessions` work
from a transcript, which has no external original to point at, so they take no
`external=` at all — asking for one there is refused outright rather than quietly
ignored.

Two things worth knowing as of today. Re-adding a document the wiki already holds
changes nothing (it is skipped as a duplicate, so no line is recorded). And a wiki you
built before this ledger existed keeps working exactly as it did — its older sources
simply have no recorded link, and there is no way to fill them in afterwards, because
the original address cannot be recovered from the copy.

What happens: you see a one-line note of the settings in effect, and **you review the
pages before they are written**. Point it at a **single file** and nothing is asked up
front: the file is copied into `raw/` (secrets are scrubbed first), Claude reads it and
works out which pages it would write, and then you are shown that list — for each page,
whether it is **new** or **overwrites an existing page**, its path, its title and its
summary. Nothing is written unless you approve with `Yes, write these pages`. Decline and
that file's changes are rolled back, the copy in `raw/` included.

Point it at a **folder or a glob** and you are first asked **once** about the whole sweep,
before anything is read or copied, with the list of files: `Yes, show each file's pages
before writing`, `Yes, write without showing pages`, or `No, cancel`. Cancel and nothing
has been touched yet: there is no transaction to roll back. Choose the first and each file
gets the page question above, with three answers: `Yes, write these pages`, `Skip this file`
(that file is rolled back and the sweep goes on), or `Stop the sweep` (that file is rolled
back and the files after it are not started; an answer that does not plainly approve counts
as this one). Choose the second and the sweep writes every file without showing its pages;
the report lists the pages written. A file you skipped or stopped is not counted as failed:
the summary gets one more line, `skipped by you: <n> / stopped at: <file> / not started: <u>`.
If anything goes wrong mid-way, that source's changes are rolled back cleanly, as if you'd
never run it. When you ingest many files at once, each file is handled in its own
independent transaction and you get a `succeeded / failed / skipped` summary at the end.

The page question is asked while that file's import is open, so the wiki's lock is held
until you answer. If you leave without answering, the lock stays and the next import stops
and reports it (see *A `/wiki-ingest-docs` or `/wiki-ingest-sessions` import stopped before it finished* in section 7). With `write_mode=implicit` nothing is
asked, and the report lists the pages written.

A non-interactive caller (`claude -p`, a script) has no way to answer. If it cannot ask at
all, it stops before anything is locked; if it can ask but gets no answer, it is rolled back
at the page question. Either way nothing is written rather than guessed. Use
`write_mode=implicit` deliberately if you want such a run to proceed.

```mermaid
flowchart TD
    S["Source: file / folder / glob"] --> CONF{"Folder or glob only:<br/>confirm the input set?<br/>asked ONCE"}
    S -- single file --> R["Copied into raw/<br/>(secrets scrubbed)"]
    CONF -- decline --> STOP["Nothing touched —<br/>no rollback needed"]
    CONF -- approve --> R
    R --> PLAN["Claude reads it and<br/>proposes the pages"]
    PLAN --> SHOW{"Show the pages?<br/>(write_mode: explicit)<br/>asked per file"}
    SHOW -- "decline / skip / stop" --> RB["Rolled back —<br/>as if never run"]
    SHOW -- approve --> DRAFT["Claude drafts the pages"]
    DRAFT --> W["Pages written to<br/>wiki/ or wiki/derived/"]
    W --> OK["Catalog and log updated"]
    PLAN -. "error at any step" .-> RB
    DRAFT -. "error at any step" .-> RB
```

### Ingest a session set — `/wiki-ingest-sessions`

`/wiki-file` takes the conversation you are in. When you want to pull in **every Claude
Code session of a resolved set** at once — including ones from other days — use the
session-set command:

```
/wiki-ingest-sessions                 # follows the resolved wiki scope (workspace/pj/cwd)
/wiki-ingest-sessions --workspace     # every session registered anywhere in the workspace
/wiki-ingest-sessions --pj my-proj    # only sessions tagged to a named project
/wiki-ingest-sessions --pj my-proj --focus "retry and backoff"   # keep only what concerns a subject or kind
/wiki-ingest-sessions --workspace --no-focus                    # go ahead without naming a target
/wiki-ingest-sessions --pj my-proj --refile                     # show the already-filed turns to Claude again (asks first)
```

With no flags, the session set **follows the active wiki's resolved scope** — a
workspace-scoped wiki unions every session the workspace's projects registered; a
pj-scoped wiki resolves this session's own active project; a standalone/legacy
cwd-scoped wiki keeps resolving the current project's session directory directly
(a wiki resolved as the single folder below you behaves the same as the cwd case).

It finds the session set, ingests each session **one at a time** (each in its own
transaction, so one bad session never sinks the others), and prints a
`succeeded / failed / skipped` summary plus how many sessions it resolved and how many
turns it skipped, and the focus you used (`focus: none` when there was none).

Before the first session is opened, the driver supplies the wiki's `write_mode` for the
batch-head write confirmation; Claude does not need to search or parse the setting.
A wiki setting of `implicit` is honored, and an explicit invocation override such as
`write_mode=implicit` or `write_mode=explicit` takes priority. Without either setting the
default is `explicit`: ask once before the sweep. Only `implicit` skips this confirmation;
an unknown non-empty value does not. If the schema cannot be read as UTF-8, planning
stops with an operational error (exit 3) and no wiki writes, rather than guessing a value.
The returned value describes the setting when it was read, not a reservation: each
session's `begin` still resolves and announces its own config, using the original override
if supplied, so a setting changed in between may differ. This does not enforce approval
in code, and applies to this session-set command, not document ingestion.

What gets written is what the conversation settled, not the conversation itself (see
*File this conversation* below), so you choose what to keep: `--focus "<subject or kind>"` names a subject (`retry and backoff`)
or a kind (`decisions and specs only`); `--no-focus` says to go ahead without naming one.
With neither, you get a warning before anything is locked and one question — `Proceed
without a target` or `Cancel` — whatever `write_mode` is. A run that can't answer (`claude -p`)
stops and asks for `--focus` or `--no-focus`.

Four things worth knowing:

- **It's incremental and safe to re-run.** Each turn is remembered the first time it's
  looked at for filing (in a small ledger) — whether or not a page came out of it — so running it again as the project grows only files the
  *new* turns — the same turn is never filed twice, even across `/wiki-file` and
  `/wiki-ingest-sessions`. The summary's **ledger-skipped turns** count tells you how much
  was already there, so a re-run is never a silent no-op.
- **A focus narrows what is written, not what counts as filed.** Every turn of a session it
  processed is recorded as filed whatever the focus, so running again later with another
  focus finds nothing new in that session unless you add `--refile` (the `--whole-session`
  narrowing of `/wiki-file` is different: it files only the turns it kept). A session with
  nothing worth keeping finishes with 0 pages, counts as `succeeded`, and its turns are
  recorded as filed; a plain run does not offer them again.
- **`--refile` shows filed turns to Claude again.** When a session was filed but little or
  nothing came of it, `--refile` hands that session's own already-filed turns to the first
  stage once more. Only each session's own turns come back: a turn that another session
  filed first is still skipped (the **ledger-skipped turns** count says how many), so a
  prefix shared with an earlier session is not shown again once per session. Because it
  costs a first-stage and a second-stage run for everything it shows again, it asks one
  question before anything starts — `Yes, show them again` or `No, cancel` — whatever
  `write_mode`, `--focus` and `--no-focus` say. The question gives the number of sessions
  and the number of turns the sessions hold; a run that can't answer stops with nothing
  written. The summary adds a **refiled turns** line. The turns are not added to the ledger
  a second time, and the log entry is titled `refile …`.
- **`--pj` (and `--workspace`) cover only what taskflow tagged.** With `--pj <name>`, the
  scope is the sessions taskflow registered for that project; `--workspace` widens that
  to every project's registered sessions — neither is *every* session on disk. To sweep
  in every CC session of a standalone/legacy project regardless of taskflow, run on a
  cwd-scoped wiki with no flags and let it resolve the project's session directory
  itself.

### Ask questions — just ask

No command needed. Ask in plain language:

> what did we decide about retry backoff?

Claude looks your wiki up by content — it searches the text of your pages and reads the
ones that match — and answers, **citing each point by page path** so you can see whether
it came from an established (`wiki/…`) or a synthesized (`wiki/derived/…`) page. Asking
never changes anything — it's read-only.

To keep an answer exactly as you read it, use two steps (details under *File this
conversation*): ask for the summary, read it, then ask for that answer to be saved.

Claude is not allowed to search your wiki with grep: a Grep, or a `grep` / `rg` / `findstr`
/ `Select-String` command aimed at the wiki, is refused, and Claude is pointed at the
wiki's own search instead. If you want to grep the wiki yourself, do it in your own
terminal.

### Check what Claude read — `/wiki-reads`

`[wiki:on]` at the start of a reply only tells you that the wiki is switched on for this session; it does not mean Claude read a page. To see what it actually looked at:

```
/wiki-reads
```

Claude Code keeps a log of every step of a session, including each wiki search and each page Claude opened. `/wiki-reads` reads that log and lists, for each message you sent, the searches and the pages read:

```
session <session id>  wiki <path>
exchange 1  2026-12-03T04:26:12.345Z  "what did we decide about retry backoff?"
  search  --q "retry backoff"  -> 2 pages: wiki/derived/retry.md, wiki/http.md
  read    wiki/derived/retry.md
exchange 2  2026-12-03T04:30:01.002Z  "thanks"
  (no wiki reference)
summary: 1 of 2 exchanges referenced the wiki (search 1, pages read 1)
```

The list is made by code from the log, not from Claude's own account, and Claude shows it unchanged. A search counts as a reference even when no page was opened afterwards; a page counts when Claude opened it with Read and the read worked. Reads that failed, reads of files such as `index.md` or anything under `raw/`, and work done by the plugin's own agents are shown with a note but not counted. A subagent's work is shown under the message that started it, marked `[subagent <type>]`.

Options: `--last=<N>` shows only the last N messages, `--sid <id>` looks at another session instead of the current one, and `--root <path>` names the wiki. It only works for Claude Code sessions, and only while Claude Code still keeps the session's log.

### File this conversation — `/wiki-file`

Nothing is saved unless you ask. To keep an answer **exactly as you read it**, use two
steps:

1. Ask for the summary — e.g. *"summarize this investigation as decisions and verified
   findings, with the date and target of each"* — and read the reply.
2. Ask for that answer to be saved — *"save that as a page."* What you read is saved under
   `wiki/derived/` as synthesis, with no question asked, because you have already read it.
   If a page with that name already exists, nothing is written and Claude asks you what to do:
   save the answer under another page name you give (the text stays exactly as you read it), or
   use `/wiki-file --last=<N>`, with N reaching the exchange that holds the answer. That command
   writes the exchange up again, so the wording changes, and it decides from the conversation
   whether to update the existing article or write another page; with `write_mode=explicit` it
   shows the pages before writing, each marked as a new page or as overwriting an existing one.

If one request asks for both (*"summarize it and save it"*), Claude shows you the exact page
content first and writes only after you approve — whatever `write_mode` says. Asking for the
date and target in step 1 (*"with the date and target of each"*) makes the saved page carry them (see
*Reading dates on a page* below).

The conversation you just had also has its own command, which keeps the **latest exchange**
by default:

```
/wiki-file                          # the last exchange (your last message and what came back)
/wiki-file --last=3                 # the last 3 exchanges
/wiki-file --whole-session          # everything not filed yet, after you approve the proposed pages
/wiki-file --whole-session the retry-policy part   # the whole session, narrowed to one topic
/wiki-file --last=3 --refile        # the last 3 exchanges again, even if an earlier run already filed them
```

You don't need to know your session id or type a path — `/wiki-file` already knows which
conversation you're in. It stops just before your `/wiki-file` line, because that line is
an instruction to the wiki rather than part of the conversation. An **exchange** starts with
a message you typed and runs to just before your next one; a subagent's instruction or result
notice, or an interrupt marker, never starts one, so a conversation that delegated work still
files your question. Unlike the two-step save, `/wiki-file` writes the exchange up again, so the
page can differ from the wording you read.

**What gets kept.** `/wiki-file` does not store the conversation. It writes what the
conversation settled, as articles about its subjects: how things stand now (each statement
with the date it rests on), decisions you approved, findings that were checked (with the date
and what they were checked against), events in your subject as lines that start with their
date, and an alternative that was considered and not adopted, said so next to the decision
with the reason. What is left to do, still open or failing right now is not written (it
belongs in your task tracker), and no page is made of the chat itself. How the conversation
got there stays in the session log; it comes onto a page only where a reader of the subject
would otherwise have to rediscover it. A decision is kept only when your approval
and what was approved are both in range: if the approval comes in a later exchange than the
proposal, use `--last=<N>` so the range reaches back to it. A summary you asked for is not an
approval, so a decision inside it may not be recorded as a decision — use the two-step save
for that. An approval you give by picking an answer in a question dialog is not read either,
so to have a decision recorded, state the approval in your own words.

**Page labels are automatic.** On new or updated pages from cc-log or pi-log,
the engine sets `provenance: derived`, `derived_origin: cc-log` (or `pi-log`), and
`doc_type: transcript`. A later update from the other origin replaces that label;
it is not a list of all sources. Other header fields and the body keep their exact
bytes, including newlines. The worker's draft is kept unchanged; the saved page
can differ by these three lines, which count toward the size limit. Pages not
updated, source copies, ledgers and document imports are not relabeled. A page saved by the
two-step answer save gets its own three lines, `provenance: derived`,
`derived_origin: conversation` and `doc_type: default`; if the saved answer already starts with
a page header, those three keys are replaced and its other lines are kept, and a header the
engine cannot read stops the save with nothing written.

**Pages that already exist.** If your wiki already has an article on a subject, `/wiki-file`
(like `/wiki-ingest-docs` and `/wiki-ingest-sessions`) updates it instead of starting a
second page: its present-tense statements are rewritten to say how things stand now, what
happened is added as new lines that start with a date, and no line that already starts with
a date is removed. When the conversation and the page disagree, the later date wins and the
older statement stays as a dated line saying what was in place until then; when the dates
cannot tell, both are kept and the disagreement is noted.

**The whole session shows the pages first.** `--whole-session` always shows the proposed
pages (path, new or overwrite, title, one-line summary) before anything is written — whatever
`write_mode` says — and writes only if you choose `Yes, write these pages`. Any other answer
cancels, with nothing written and nothing marked as filed; to change what is filed, run it
again with narrowing text. A run that cannot ask (`claude -p`) stops there; for unattended
imports use `/wiki-ingest-sessions`.

With the default `write_mode=explicit`, the default and `--last` runs show the exact page
list first — each marked as a new page or as overwriting an existing one — and write nothing until you approve.

**Nothing worth keeping?** If nothing in the range qualifies, `/wiki-file` writes no pages and
records those turns as filed, and a plain run does not offer them again. With
`write_mode=explicit` it asks first and says so; if what you wanted kept was approved or
described in an earlier exchange, cancel and run `/wiki-file --last=<N>`. With
`write_mode=implicit` it only reports `0 pages` afterwards, and those turns can be filed
together with an earlier approval next time only with `--refile --last=<N>` covering both.

**Run it as often as you like.** Each turn is remembered the first time it's filed, so a
second run only picks up what's new. That also means you can file early, keep working,
and file again later — nothing is duplicated.

**Show filed turns again with `--refile`.** The memory says a turn was looked at once, not
that a page was written from it. If a run wrote nothing, or less than you wanted, add
`--refile` (a bare flag, no value) and the turns of this conversation that were already
filed go through the first stage again, inside the same range (`--last=<N>`,
`--whole-session`, narrowing text). Only this conversation's own turns come back; a turn that
another session filed first is still skipped, so refiling a session does not show again what
its parent session owns — refile the parent too if you want that. The usual confirmation or
page preview still applies, a turn already remembered is not added to the memory a second
time, and the log entry is titled `refile …`. The cost is a first-stage and a second-stage
run over everything shown again, and a subject the wiki already covers is updated, but a
refile can still produce a second page under a different name.

Text after the flags tells Claude what matters; it cannot override what is kept. Only with
`--whole-session` can it also narrow *which turns* get filed, and then it cannot change what
they say: Claude may only drop whole turns, and the engine verifies this by re-checking each
remaining turn's fingerprint, so a filed turn is always the real one.

**Reading dates on a page.** A line that starts with a date (`- 2026-04-01: …`) is something
that happened in your subject on that day. A date in parentheses, such as `(decided
2026-08-04)` or `(checked 2026-07-29 against duckdb 1.5.5)`, is the day a statement was
decided or checked; when the conversation named no version, the page says the version is
unknown. Dates taken from a transcript are UTC, so a turn between 00:00 and 09:00 in Japan
carries the previous day. An ingest (`/wiki-file`, `/wiki-ingest-docs`, `/wiki-ingest-sessions`)
that leaves a dated line out of a page that already exists is not refused: the engine puts the
missing line back at the end of the page, under a heading `## Earlier dated lines`, and the
report says so (see the entry about `CARRIED history` in §7). A page saved from a query answer
(the two-step save above) is written by the `file` verb and does not go through that step, and
`/wiki-lint` does not check dated lines.

### Keep it healthy — `/wiki-lint`

```
/wiki-lint
```

Read-only. It checks the wiki's links and catalog for problems and hands you a
prioritized list of "next questions" worth resolving. It never edits anything. It also
flags transcript claims that don't carry a clear yes/no signal — currently English-only
(see §7 if you work in Japanese transcripts).

### Browse it — `/wiki-view`

```
/wiki-view
```

Starts a small local web viewer at `http://127.0.0.1:17330/` that renders your pages and
lets you click through `[[wikilinks]]`. Each page shows a **source / derived** badge.
It only serves your `wiki/` pages — your `raw/` sources are never exposed. Stop it with:

```
/wiki-view-stop
```

That dedicated skill frees the port (17330) and works on both POSIX and Windows. Pass
`--port <n>` if you started the viewer on a non-default port.

### Promote a page — `/wiki-promote`

When a `wiki/derived/` synthesis has proven itself and you want it treated as an
established fact:

```
/wiki-promote wiki/derived/retry-policy.md
```

After you approve, it moves to `wiki/retry-policy.md` and fixes up links pointing to it.
This is the **only** way a page crosses from derived to established tier — so the trust
boundary is always a deliberate choice you made.

---

## 5. Working across projects (taskflow integration)

If you also use the **taskflow** plugin, llm-wiki follows your active project
automatically — you don't switch wikis by hand.

It picks the active wiki by taking the first of these that exists, in order:

1. **An explicit `--root <path>`** you passed to the command — always wins.
2. **The active taskflow project's wiki** — `<project-root>/<project>/wiki/`, for
   whichever project taskflow currently has active. This is what makes the wiki
   switch when you switch projects.
3. **A workspace wiki** — `_llm-wiki/` at the root of your workspace.
4. **The current folder** — if you're standing inside a wiki.
5. **A single wiki folder directly below you** — if the current folder itself is not
   a wiki but exactly one folder inside it is, that one is used. This is the rescue
   for the common case of opening the *parent* of your wiki. It looks one level down
   only, never deeper; and if **two or more** folders below you are wikis, llm-wiki
   deliberately picks none of them (guessing could write to the wrong wiki) — open the
   wiki folder itself, or pass `--root`.

So to change which wiki you reference per project, just switch your taskflow project
(`pj:<project>`); the next command uses that project's `wiki/`. For a one-off, pass
`--root`.

The link is **one-way**: llm-wiki reads taskflow's active-project marker but never
writes to taskflow. If there's no active project — or that project has no `wiki/`
yet — llm-wiki quietly falls through to the workspace or current folder; it never
creates a wiki on its own (that's `/wiki-init`).

**A saved note prompts a one-line offer to file.** When the active project's wiki is on
and Claude saves a note in that project's `project-notes/specs/` or
`project-notes/investigations/` (a Write or Edit; `index.md` doesn't count), llm-wiki asks
Claude to end its reply with a one-line mention of `/wiki-file`, so you can decide whether
the conversation that produced the note should become a wiki article. The request is made
once per note per session, only in your main conversation (not inside a subagent's work),
and not after `wiki:off`. Nothing is saved until you run `/wiki-file` yourself, and llm-wiki still never
writes to taskflow. In any scope, Claude may also mention `/wiki-file` after a turn that
settles something worth keeping — filing is always your choice.

Project roots come from `$TASKFLOW_PROJECT_ROOTS` (`;`-separated); if it's unset,
llm-wiki looks under `_projects/` in your workspace.

### Set it up once per project

1. Switch to the project in taskflow (`pj:<project>`).
2. Run `/wiki-init` and accept the suggested `<project-root>/<project>/wiki/` location
   (it's offered first when a project is active).

From then on, every turn in that project resolves that project's wiki automatically —
Claude reads it when answering, and the `active wiki:` line shows the `(scope: pj)` tag.

**Concurrent sessions are safe.** Each session resolves the project *its own* session is
in — so two Claude Code sessions in different projects never read each other's wiki, even
running side by side. A session with no taskflow project assigned has no pj wiki at all —
it falls through to the workspace or current-folder wiki (or resolves nothing), rather
than borrowing another session's.

### Turn the wiki off (and on) for a session — `wiki:on` / `wiki:off`

The wiki is **on by default** whenever one resolves. To silence it for the current
session — no reading, no filing prompts — put `wiki:off` anywhere in a message:

```
just a quick shell question, no wiki needed  wiki:off
```

While off, Claude leads its reply with `[wiki:off]` and leaves the wiki untouched. Turn
it back on with `wiki:on`; on turns the reply leads with `[wiki:on]` (mirroring
taskflow's `[pj:…]`) — it only says that the wiki is on for this session, not that a page was read; `/wiki-reads` (§4) shows what was read. The switch is **per session and sticky within it** — it stays how
you last set it until you flip it — and a **new session always starts on**. The off
state is remembered **per wiki**: if you switch projects mid-session (`pj:<other>`), the
newly-resolved wiki appears on, and switching back restores your earlier off. (There is
no permanent-off setting: the `activation_scope` key in `SCHEMA.md` is INERT.) If no wiki
resolves at all, `wiki:on|off` does nothing — there's nothing to toggle.

### Keep the wiki current — re-run `/wiki-ingest-sessions` at milestones

The pj link makes Claude *read* the wiki automatically, but sessions aren't filed into it
until you ask. At natural milestones (end of a work chunk, before a handoff), sweep the
project's sessions in:

```
/wiki-ingest-sessions --pj <project>
```

It's incremental and safe to re-run — the turn ledger means only *new* turns are filed,
so you can run it as often as you like without duplicating anything (see §4). With no
`--focus` or `--no-focus` it warns you first: a focus narrows only what is written, while every
turn of a processed session is recorded as filed, so a later run with another focus finds
nothing new in that session unless you add `--refile`.

---

## 6. Handy recipes

- **Bulk-import a docs tree:** `/wiki-ingest-docs "./docs/**/*.md"` — always quote the glob so
  your shell doesn't expand it. The wiki's own internal files (its `raw/`, `wiki/`, `SCHEMA.md`,
  `log.md`, `index.md` and state files) and any `.git/` folder are skipped; same-named folders elsewhere are not. From a
  repository root, a `**` glob also picks up vendored trees such as `.venv/` and `node_modules/`,
  so check the list in the confirmation before approving.
- **Import a folder including notes and logs:** `/wiki-ingest-docs ./notes/` — folders pick up
  text files (`.md .markdown .txt .text .json .jsonl`) and skip images and binaries.
- **Turn on full-text search for a big wiki (optional):** see the next section.

### Faster search for large wikis (optional)

By default, queries search the text of all pages — great for small and medium wikis, with
zero extra setup. For a large wiki you can opt in to **qmd**, an on-device full-text search engine
(installed separately). Turn it on by setting `search_backend: qmd` in your wiki's
`SCHEMA.md`, then build the index once:

```
/wiki-reindex
```

Run `/wiki-reindex` again after large imports to refresh it. Everything qmd stores stays
inside your wiki (in a `.qmd/` folder); your `raw/` sources are never indexed. If qmd
isn't installed or hits a problem, queries automatically fall back to the built-in search
and tell you they did — nothing breaks.

**Build the index before you query.** If you skip `/wiki-reindex`, the first question you
ask builds it instead — and that question then sits there, for minutes on a large wiki,
with nothing to interrupt it. Once built, questions come back quickly.

---

## 7. When something goes wrong

**"Another ingest is already running" but nothing is.**
An import that was killed partway can leave a stale lock behind. If it left only a bare
lock (no in-progress transaction), you don't need to do anything: the next import notices
the previous process is gone and clears the lock automatically. But if it was killed mid-transaction (a journal dir remains) —
or the lock's owner can't be verified — the lock is NOT auto-cleared, and the import skills
stop and report it instead of clearing it. First make sure no other session is importing
into this wiki; then look at the open transaction and roll it back explicitly:

```
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort <wiki-root>
```

Run like this, it does not roll anything back yet. When the wiki holds an in-progress
transaction, it stops with an error and prints that transaction's token, origin, source,
start time and the time of its last recorded stage. If those details describe an import that
is really abandoned, run the same command again with the token it printed:

```
uv run --script ${CLAUDE_PLUGIN_ROOT}/bin/llmwiki-ingest ingest abort <wiki-root> --txn=<token>
```

This returns the wiki to its state *before* the interrupted import (removing any
half-written source) and releases the lock. `abort` refuses, and changes nothing, while one of
the steps that mark their work (`plan-fanout`, `finish`, `apply-finish`, `ingest-apply`) is
running on the transaction; `sweep-start` and `sweep-next` leave no such mark. If the process it
names is not running, add
`--not-running=<pid>`. It cannot tell whether an import that is between steps, or waiting
for your answer, will continue: giving the token is your statement that it will not. Run
against a live import, it discards that import's changes, and that import then fails with
`no .llmwiki.txn sidecar`. If the import was interrupted very early, before the transaction
record was written, no token is needed once its process is gone.

**An import stalled — a lock remains but no pages were written.**
`/wiki-file` runs as a multi-step orchestration: Claude itself runs the import's steps one after
another. On a very small/fast model it can drop a step partway — leaving the transaction open,
just like an interrupted import. Prefer a capable model for imports; to clear a stuck one, use the
same `abort` shown above. (`/wiki-ingest-docs` and `/wiki-ingest-sessions` run those steps in
code; for them, see the next entry.) An import that is waiting for your answer to the page question looks
the same from another session — the lock is held and nothing has been written yet — so
check that no session is waiting for you before you name its token with `--txn`: that discards the import.

**A `/wiki-ingest-docs` or `/wiki-ingest-sessions` import stopped before it finished.**
`/wiki-ingest-docs` and `/wiki-ingest-sessions` run the whole loop in code (`sweep-start`, then
`sweep-next` after each step) and keep its place in a temporary `llmwiki-sweep-*` folder. If the
session ended, a question went unanswered or the context was compacted, ask Claude to carry on:
`sweep-next --sid=<this session's id> --pending` shows the step that is waiting. To give up, run
it with `--cancel` instead: it rolls back only the import that sweep itself opened and removes its
temporary folder. Starting the same import again while one is unfinished is refused (exit 2) and
names both options. If the lock is still held afterwards, the transaction was not this sweep's
own: handle it with `abort` as above, after checking that no other session is importing and none is waiting for your answer.

**Items fail with "no reply saved … (the capture hook did not save a reply)".**
In those two commands a small plugin hook (`wiki_sweep_capture.py`, run after every `Agent` call)
saves each Stage reply for the code; Claude does not copy it. If the hook is switched off, or
Claude changed the prompt it was given or ran the step in the background, the reply is not
saved, the item is reported failed with the reason, and it is rolled back (nothing is written).
Re-run the import with the hook enabled. In `claude -p`, also allow the subagents to read
temporary files (for example `--allowedTools Read`); without that, Claude Code 2.1.326 denied the
read and the items failed.

**Ingesting a `.jsonl` file was refused.**
`/wiki-ingest-docs` refuses every `.jsonl` file; in a folder or glob it counts that file
as failed and goes on with the rest. A session log taken in as a plain document would land
a conversation in the wiki as an established source, so the command never treats a
`.jsonl` file as plain text, even when you ask it to. To keep a conversation, use
`/wiki-file` (the one you are in) or `/wiki-ingest-sessions`. A genuine `.jsonl` data
file (not a session log) can be ingested only through the CLI by hand, passing
`--kind=fe_b` to `begin` (README, *Ingest a document*).

**`/wiki-file` stopped with "cc session file not found."**
`/wiki-file` files the conversation you are in right now, and it does that by reading that
session's own log file. If no log for this session exists in any Claude Code log location,
the import stops immediately — before anything is locked or written — so there is nothing
to roll back. The usual cause is that Claude Code keeps its logs somewhere other than
`~/.claude`: point `CLAUDE_CONFIG_DIR` at the config directory it is actually using and run
`/wiki-file` again. Don't retry with a hand-typed session id. (Before 2026-08-12 this case
did not stop — it filed an empty import instead — so a wiki used before then may hold a
source file containing nothing but a transcript heading.)

**An import finished but wrote no pages.**
When the range settled nothing a later reader would need (an approved decision, a checked
finding, an event in the subject), the import commits with 0 pages and records the turns as filed, so a plain run does not
offer them again (`--refile` does). A document import keeps its `raw/` copy, and re-importing identical content is a
duplicate no-op — a document that was wrongly judged empty cannot be re-imported unless its
content changes. For a session import, the turns are recorded as filed, so a later plain run does not
return to them; `--refile` shows them again.

**A page ends with a `## Earlier dated lines` section, or the report has a `CARRIED history` line.**
A page update the model wrote left out one or more lines that start with a date (such as
`- 2026-04-01: …`) from the page that already exists. Nothing is rejected for this: the engine
adds the missing lines at the end of the page, under the heading `## Earlier dated lines` (under
it, without a second heading, when the last heading of the page already is `## Earlier dated lines`),
in the order they had in the old page, and the import goes on. The engine prints one line per such
page on stderr, `CARRIED history <page> <n> of <m>`, and the command passes it on in its report:
the update left out `<n>` of that page's `<m>` dated lines, and the engine put them back. How to
read it:

- `<n>` smaller than `<m>`: a few dated lines were left out. If a dated line was reworded, the
  page now has two lines — the old one under the heading and the new one where the update put
  it. A change of bullet mark, bold, final punctuation or line wrapping counts as rewording too.
- `<n>` equal to `<m>`: the update kept none of the page's dated lines, typically because it
  replaced the page as a whole. The dated lines are now at the end of the page and the rest of
  the body is the new text, so check that page.

The engine does not compare where a dated line sits, so you (or a later update) can move the
lines back into the section they belong to. To correct a dated line itself, edit the page by
hand: an update that rewords it brings the old line back.

**It stopped with `REJECTED page_frontmatter` or `transaction_metadata`.**
The former means a projection page's header has unsupported structure (for example,
a missing closing fence, duplicate root keys or a list instead of a scalar for one
of the three automatic labels). Other fields' values, including lists and nested
content, are preserved without being parsed. The message names the page and line,
not the rejected value. The latter means the transaction's origin is missing or
inconsistent, or its projection type is not transcript; Claude must not guess a
label. The skill rolls back that transaction's changes; report the gate rather
than bypassing it. For direct granular
CLI use, a rejection alone has not rolled back: close the transaction with
`finish fail --txn=<token>` (the `txn` that `begin` printed). The full accepted header structure is in
[the page template](templates/wiki/README.md).

**It stopped with `REJECTED cluster_pageset` and "omits planned rel_path(s)".**
Stage 1 planned pages that Stage 2 did not all return, so the engine refuses to write part of a
plan. The whole item is rolled back: no page is written and no turn is recorded as filed. When
the run wrote a new copy under `raw/`, that copy is removed, so a document or a session's turns
are offered again; import the same source again. A `--refile` run that reused an existing `raw/`
copy leaves it in place, and a plain re-run does not offer its turns again, so run it again with
`--refile`. The message names the `rel_path`s that were left out. The same gate with
"not in planned cluster" means Stage 2 returned a page the plan did not contain. With the
granular CLI a left-out page is caught by `finish success`, which rolls back, exits 3 and names
the pages after "omits planned rel_path(s)". A page the plan did not contain is refused by
`ingest-apply` itself when the call carries its cluster ordinal: it exits 1 with
`REJECTED cluster_pageset` and "not in planned cluster", writes nothing and records no receipt,
and leaves the transaction open for `finish fail`.

**`/wiki-file` only saved the last exchange.**
That is the default range. Pass `--last=<N>` for the last N exchanges, or `--whole-session` for
everything not filed yet (it shows the proposed pages first).

**I approved a decision, but `/wiki-file` did not keep it.**
A decision is kept only when your approval and what was approved are both in the range. When
the approval sits in a later exchange than the content, the default one-exchange range holds
only one of them. With `write_mode=explicit` the zero-pages question lets you cancel and run
`/wiki-file --last=<N>` reaching back to it. With `write_mode=implicit` the turns were already
recorded as filed, so a plain later run cannot combine them with the earlier approval; next time pass
`--refile --last=<N>` covering both.

**"No save target named" appeared.**
`/wiki-ingest-sessions` was run without `--focus` or `--no-focus`. Choose `Proceed without a
target`, or cancel and run it with `--focus "<subject or kind>"`. A focus narrows only what is
written: every turn of a processed session is recorded as filed whatever the focus, so a later
run with a different focus finds nothing new in that session unless you add `--refile`.

**An import was rejected as "too large."**
A single import that would write more pages than the configured limit (`max_count`, 100
by default), or more total bytes than `max_bytes` (10 MiB by default), is stopped and
handed to you rather than silently writing hundreds of pages. For a large import split
into batches, the byte total is tracked *across the whole import*, not reset per batch,
so a combined-over-limit import is still caught even when each individual batch looks
small enough on its own. The same size limit also applies when you save a single answer
as a page. Import a smaller slice, or raise the limit in `SCHEMA.md` if you really mean
it.

**A page write was refused.**
Writes are only ever allowed inside `wiki/` and `wiki/derived/`. Attempts to write
elsewhere — your source files, the catalog, anything outside the wiki — are refused by
design. This is the safety boundary working, not a bug.

**Search says it's "using index-direct fallback."**
That just means the optional qmd backend wasn't available (not installed, still building,
or empty) and the query used the built-in content search instead. Answers are still
correct; run `/wiki-reindex` if you expected qmd to be active.

**Claude says a search of the wiki is blocked.**
That is the read-path guard: a Grep, or a `grep` / `rg` / `findstr` / `Select-String`
command, aimed at your wiki's content (`wiki/`, `raw/`, `.qmd/`, `index.md`, `log.md`, or
the wiki root itself) is refused on purpose, and Claude is told to use the wiki's search
command instead. It applies even when the wiki is switched off for the session. Nothing
is broken, and no setting turns it off for Claude; to grep the wiki yourself, run grep in
your own terminal. A wiki is meant to live in a directory of its own, not at the root of
the project you work in; if it does sit at that root, searches that start at that root are
refused too, and Claude is told to start in the directory that holds the files it wants —
moving the wiki to its own directory avoids this.

**Re-ingesting an old source filed a second `raw/` copy instead of being recognized as a
duplicate.**
A 2026-07-17 fix corrected what redaction masks before a source is stored (URLs and a
bare `~` are no longer treated as sensitive paths). Because the duplicate-detection hash
is computed on the *redacted* text, a source you ingested before that fix will hash
differently the next time you re-ingest it, so it's filed as a new source instead of
recognized as the same one — a one-time effect; later re-ingests dedup normally again.
Session-log ingestion's own duplicate tracking (the turn ledger) is separate and
unaffected.

**`/wiki-lint` flags every decision in a Japanese-language transcript.**
The decision floor that `/wiki-lint` checks only recognizes English affirmation phrases
("approved", "lgtm", "sounds good", …). On a Japanese transcript, every candidate
decision currently fails that check and gets flagged — this is a known limitation
(Japanese affirmation/negation isn't reliably detectable with the same approach), not a
sign your wiki is broken. Treat flagged Japanese-transcript decisions as needing your own
manual read rather than the floor's verdict; the floor still fails in the *safe*
direction (over-flagging, never silently accepting a claim that wasn't actually agreed).
A filed page does not quote the approval of a decision, so a flag on an English-language
page does not show the decision was unapproved either: check the approval in the raw
transcript the page names (`raw/derived/…`) before relying on the flag. A claim that was
never approved is not written as a decision.

---

## 8. Settings you might touch

All settings live in your wiki's `SCHEMA.md` (under `config:`). You rarely need to change
them; the defaults are sensible. The ones most worth knowing:

| Setting | Default | What it does |
|---|---|---|
| `write_mode` | `explicit` | Confirm before pages are written. Set to `implicit` to skip the prompt (announced loudly at session start). Three confirmations ignore it: the `/wiki-file --whole-session` page preview, the `/wiki-ingest-sessions --refile` question, and the approval of content Claude had to produce when you ask to summarize and save in one request. |
| `apply_fanout_k` | `10` | How many pages an import handles at once before splitting the work into batches. |
| `max_count` | `100` | Most pages one import may write. A bigger import is handed to you instead of running unattended. |
| `search_backend` | `index` | `index` = the built-in search of page text (no setup). `qmd` = opt-in full-text search (see §6). |

A settings change applies only to the wiki it's in — it never leaks to your other wikis.

---

## More detail

This guide covers the common path. For the full command reference, every setting, the
safety model, and the design rationale, see the [README](README.md).
