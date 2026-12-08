# llm-wiki test constraints (v0.2.0)

Facts about the world outside this repository that `plugins/llm-wiki/tests/` depends on.
A test file cannot state these: it is read by agents that have only this checkout, and a
claim about a host platform, a database engine, a third-party binary, another harness, or
the live machine cannot be checked from here. They are collected once, with the date they
were observed and how.

This is the single constraints document for the `plugins/llm-wiki/tests/` gate. Entries are
allowed to go stale — whoever next finds one dead deletes it. Nothing links back to it and
no check fails when it drifts.

Dates below are the date each fact first entered the test suite, read from git history
rather than from the comment that carried it.

## Host platform — Windows

- Piped Python stdio defaults to the host ANSI codepage, which is cp932 on a
  Japanese-locale machine. A verb that reads page content from stdin therefore dies with
  `UnicodeDecodeError`, or silently mojibakes, unless the entrypoint reconfigures its
  streams to UTF-8. `PYTHONIOENCODING=cp932` plus `PYTHONUTF8=0` in a child process
  reproduces that hostile locale on any host OS, which is how the contract is tested
  deterministically off Windows. Observed 2026-07-07.
- U+20BB7 (𠮷) is not representable in cp932, so any non-UTF-8 hop drops or corrupts it.
  That is what makes it a discriminating canary rather than a decorative non-ASCII sample.
  Observed 2026-07-07.
- `subprocess`'s `encoding=` governs stdin as well as stdout, so a call that pins strict
  UTF-8 for its captured output also pins how the input text reaches the child. Observed
  2026-08-18.
- Both DuckDB and `os.path.expanduser` resolve `~` from `USERPROFILE`, not `HOME`, so a
  fixture that redirects only `HOME` silently leaves `~` pointing at the real profile.
  Probed 2026-07-29.
- `[` and `]` are legal characters in a directory name, while DuckDB reads them as glob
  metacharacters. An unescaped path with brackets passes a `pathlib` existence check and
  then matches nothing in DuckDB. Observed 2026-07-29.
- A temp path reconstructed from parts (`AppData\Local\Temp\...`) is resolved against the
  current working directory rather than treated as absolute, which is why the driver hands
  back absolute paths instead of letting a caller rebuild them. Observed 2026-07-13.

## Toolchain — DuckDB

- A glob that matches nothing aborts `CREATE VIEW` outright, so an empty universe must
  never be injected into the view SQL. Probed 2026-07-29 against duckdb 1.5.5.
- A native DuckDB runtime keeps its own copy of the environment block and does not observe
  an in-process `os.environ` change. With `USERPROFILE` monkeypatched in the parent, a
  `~/...` glob still resolved to the real profile and read the live corpus, so a hermetic
  test of the default universe has to spawn a child process. Measured 2026-07-29.
- Version 1.5.4 eagerly evaluates the ARRAY-cast subquery of a `CASE` expression whatever
  branch is taken, so a plain-string value raised `ConversionException` from the branch
  that was not selected. `try_cast` returns NULL instead and is what the view SQL uses.
  Observed 2026-07-03.

## Third-party — qmd

- The `--json` output's `file` field is `qmd://` followed by an absolute native path
  (observed against qmd 2.5.3), which is why the wrapper reconstructs a wiki-relative path
  rather than reading one out of the payload. Observed 2026-07-03.
- The live hybrid query path downloads and loads multi-gigabyte models. Unit tests point
  the wrapper at a binary name that cannot resolve, which exercises the availability
  predicate and the loud-announce fallback without installing anything. Observed
  2026-07-03.
- The npm distribution installs a `qmd.CMD` shim on Windows, so invoking a bare `qmd`
  fails with WinError 2 and the binary has to be resolved through `shutil.which`. The shim
  also locates its project index from `PWD`, which `subprocess`'s `cwd=` does not set, so
  the child environment carries `PWD` explicitly. Observed 2026-07-03.
- Running that shim through `subprocess`, a newline inside any argument truncates the
  command line: everything after it is discarded silently, with exit 0. Measured
  2026-09-16 by sending a two-line typed query document — only the first line reached
  qmd and the trailing `--json` and `--no-rerank` were both lost, so the call reranked
  for 29.5s and returned CLI-formatted output that then failed to parse as JSON. The
  discarded text is dropped, not executed as a second command. The identical argv run as
  `node <the JS entry named on the shim's own invocation line>` delivered both lines and
  honored both flags. Attribution is the shim, not Python's quoting: the two arms differ
  only in the launcher. Scope: one Windows machine, npm-installed qmd 2.5.3, node
  v24.x — other shim generators are unmeasured.
- `qmd update` does not embed. It re-indexes collections lexically and then prints
  `Run 'qmd embed' to update embeddings (N unique hashes need vectors)`, leaving vectors
  to a separate `embed`. A page added since the last embed is therefore reachable through
  the FTS half of a query and not through the vector half. Read out of
  `dist/cli/qmd.js` (`updateCollections`) on qmd 2.5.3, 2026-09-16.

## Harness — Claude Code

- The running session's id is published as `CLAUDE_CODE_SESSION_ID`; `CLAUDE_SESSION_ID`
  is the prompt-template substitution name and is unset in the process environment. Probed
  2026-07-10: the first was set with length 36, the second absent.
- `CLAUDE_CONFIG_DIR` is taken literally: a value of `~/cfgtest` produced
  `<cwd>/~/cfgtest`, a directory actually named `~`. A reader that expands the tilde looks
  somewhere the harness never writes. Observed 2026-07-29.
- Session-log records carry `isMeta` on more than the harness's own noise: an expanded
  skill body is a user-role text record with `isMeta` true, and so is human steering typed
  mid-turn. A locally handled slash command emits three records of which only the caveat
  one carries the flag. That is why a drop verdict is the conjunction of the flag and a
  content denylist, and never the flag alone. Measured 2026-08-12.
- A context-compaction summary is written to the session log as a user-role record with
  `isCompactSummary` true, `isVisibleInTranscriptOnly` true, no `isMeta` key at all, and a
  plain-string body: the harness's recap of earlier turns. The `isMeta`-plus-denylist rule
  above therefore never drops it; only its own `isCompactSummary` flag identifies it.
  Observed 2026-11-17 by reading one session log as JSON, which held one such record. A
  summary written without that flag (another version or harness) and any other record that
  carries `isVisibleInTranscriptOnly` are unmeasured.
- On a main-thread user record, `origin.kind` is `human` for text the person typed and
  `task-notification` for a subagent's result notice (text starting `<task-notification>`);
  the interrupt marker `[Request interrupted by user …]` and the prompt of an `sdk-cli` run
  carry no `origin` at all. Counted 2026-11-17, reading the logs as JSON, over the 60 most
  recently modified main session files of this repository's Claude Code project (831 files
  existed; the other 771 were not read; Claude Code 2.1.216 to 2.1.318). Of 1146 main-thread
  user records with non-empty text and neither `isMeta` nor `isCompactSummary`: 690 of 692
  records whose text starts with none of `<task-notification>`, `[Request interrupted by user`
  or a slash command wrapper had `origin.kind` `human` (the other 2 had no `origin`); 318 of 318 starting `<task-notification>` had `task-notification`; 0 of
  48 starting `[Request interrupted by user` had an `origin`. The remaining 88 are slash
  command wrappers, which project to empty text. "Typed by a person" is judged from the start
  of the text only. Interactive 2.1.31x sessions, other projects and older versions are
  unmeasured.
- The session store is the live machine's own log corpus. It is not hermetic and it grows
  while a suite runs, so the projector tests stub the extraction seam rather than reading
  it. Observed 2026-07-03.
- Before checking permissions, Claude Code blanks every `{` that sits inside single quotes,
  double quotes or backticks, and then refuses the Bash command as too complex ("Contains
  brace with quote character (expansion obfuscation)") when what is left matches
  `\{[^}]*['"]`: an unquoted `{` with a quote before the next `}`, such as
  `|| { echo "…"; }` or `${T:+--title="$T"}`. In `-p` with the default permission mode the
  call is denied; `--dangerously-skip-permissions` lets it through, which is why runs made
  that way never showed it. The same tool description states "Shell state does not
  persist", so a variable set in one Bash call is gone in the next. Observed 2026-12-03 on
  2.1.326: the mask (`function Ft`), the pattern and both texts read from the strings of
  the installed `claude.exe`, and one live `-p` run of a skill whose first command was
  denied with that reason. Interactive sessions were not observed.
- In `claude -p` an Agent-tool call whose `run_in_background` is unset is launched
  asynchronously: the PostToolUse `tool_response` has `status` `async_launched` and no
  reply text. With `run_in_background` false it has `status` `completed` and the reply in
  `content[].text`; `tool_input.prompt` and the reply were byte-identical to what was sent
  and expected. When the subagent used a tool first, `content` also carries a
  `<tools-used-before-summary>…</tools-used-before-summary>` block ahead of the reply, with
  `harnessNoteCount` / `harnessTailCount` fields; what those counts mean is inferred from
  two probes only. `agent_id` was absent on a main-thread input; whether a subagent's own
  call carries it was not observed. Observed 2026-12-03 on 2.1.326 with `claude -p` (haiku),
  an isolated project whose settings registered a PostToolUse hook that saved its stdin.
- In `claude -p` a subagent's `Read` of a file outside the project directory (the system
  temp dir, where a sweep keeps its files) was denied until `--allowedTools Read` was
  given; the items of the run failed, and a rerun with the flag showed no permission
  denials. Observed 2026-12-03 on 2.1.326 over two `claude -p` runs of `/wiki-ingest-docs`
  on two files.
- The Bash tool stops a call at 600 seconds. One call that scanned the whole session-log
  corpus of one machine (13,521 `*.jsonl` files, 7.8 GB, 879 project directories, counted
  2026-12-04) did not finish within it and was killed; the same call narrowed to the project
  directories of two planned sessions took 2.3 s, and one session in the largest directory
  (821 files, 2.9 GB) took 6.3 s. Measured 2026-12-03/04 on one Windows machine; the
  unnarrowed time was never measured to completion, and a corpus of another size is
  unmeasured.
- In one `claude -p` run of `/llm-wiki:wiki-lint` (a skill whose frontmatter lists
  `allowed-tools: Bash(uv run *), Agent, Read, Write`), a Bash call of the form
  `uv run --script <plugin>/bin/llmwiki floor-check --new-candidates-file` was rejected
  (`permission_denied`, reason type `other`, text "This command requires approval"). It was
  the first call of the turn that began after the background subagent's
  `task_notification`. In the same run the `resolve-root` call (retried after its first
  attempt, which carried a model-added `; echo "rc=$?"` and was denied for that part) and the
  `lint` call, both before the Agent call, were accepted with the same prefix. Observed
  2026-12-04 on 2.1.326 (sonnet, default permission mode, permissions not skipped) in one
  session, by reading the `permission_denied` and `permission_decision` events of its
  stream-json log.
  Cause, read from source: in 2.1.326 a skill's `allowed-tools` is held as turn-scoped
  `command` allow rules. At the start of every SDK or `-p` turn they are replaced by the
  `allowedTools` of that turn's own input, and the turn a task notification starts carries
  none, so the skill's rules are gone there; only a poll-event or empty-dispatch turn skips
  the replacement. Read 2026-12-04 from the strings of the installed `claude.exe` 2.1.326 by
  a byte search, nothing executed; the minified names are specific to that build and are
  not recorded here, and the link from a turn's input to the replacement call is inferred
  from matching field sets, not traced.
  Recurrence, read from logs: among the main-session logs under `~/.claude/projects` of one
  machine modified in the 10 days before 2026-12-04 (409 files), 6 default-permission-mode
  sessions on 2.1.326 had a skill turn followed by a task-notification turn. All 13 Bash
  decisions in those task-notification turns missed the skill's rule (`bashMiss:no-rule-match`),
  although 16 commands of the same class were accepted from the skill's rule in the skill
  turns. In the 2 `-p` sessions they were rejected, one of them a session of another skill
  whose notification came from a background Bash task, not an Agent; in the 4 SDK-embedded
  sessions they went to a host approval, and so did all 6 `Write` calls there. No
  task-notification-turn decision accepted by a skill's rule was found in that scope.
  Not established: interactive sessions, other versions, other models, and whether an
  Agent call with `run_in_background` false keeps the next step in the skill's own turn
  (it returns `completed`, per the entry above, so no notification turn should start;
  that is an inference, no run was made). Any skill step that runs after a task
  notification would meet the same loss; this is an inference too.

## Harness — Pi

- A user message's content is typed `string | (TextContent | ImageContent)[]`, and both
  shapes occur in real session data, so the reader has to handle a plain string as well as
  the block array. Observed 2026-07-03.
- The prompt template of a slash command is expanded BEFORE the turn is persisted, so an
  invocation turn's stored text is the command's whole prompt body. Left in place, the next
  run of the same command files those lines as conversation content. Measured 2026-08-12.

## Sibling implementations

- The Python core is vendored into the Pi extensions repository as `packages/llm-wiki`,
  which is not part of this checkout. Test fixtures therefore resolve package assets
  relative to the package root rather than to this repository's root, so the same file
  works in both trees. Observed 2026-07-03.
- `hooks/` and the canonical `skills/inspect-cc-log/scripts/views.sql` are Claude Code-only
  assets that a Pi-style harness does not carry. The tests that need them skip rather than
  fail when they are absent. Observed 2026-07-03.
- `file --content-file` exists because pi-studio's bundled-tooling review exemption cannot
  admit a stdin-fed call; Claude Code has no such review. The flag is carried here as
  shared-core parity, not because this harness needs it. Observed 2026-08-08.
