# taskflow test constraints (v0.5.1)

Facts about the world outside this repository that `plugins/taskflow/tests/` depends on.
A test file cannot state these: it is read by agents that have only this checkout, and a
claim about a host platform, a third-party tool, or the live machine cannot be checked
from here. They are collected once, with the date they were observed and how.

This is the single constraints document for the `plugins/taskflow/tests/` gate. Entries are
allowed to go stale — whoever next finds one dead deletes it. Nothing links back to it and
no check fails when it drifts.

## Host platform — Git-Bash / MSYS on win32

- A `/`-leading pattern handed to `git grep` through a shell is rewritten by MSYS before
  git sees it, silently and with exit 0; a pattern containing backslashes was collapsed by
  a quoting layer and searched for as the wrong string, reporting a real leak as clean.
  Source-scanning checks therefore match in Python against file contents and shell out to
  nothing. Observed 2026-08-23 while authoring the sandbox-guard ratchet.
- `mktemp -d` resolves under `/tmp`, which carries no drive letter. `/c/...` is the
  Git-Bash drive-mount spelling of `C:\...`, and `os.path.isdir("/c/...")` under native
  Windows Python returns False. `cygpath -m` converts between the two spellings and is how
  a fixture derives one from the other instead of hardcoding either. Observed 2026-07-24.
- The em dash (U+2014) is not encodable in the win32 console codepage, so Python's stderr
  `backslashreplace` handler mangles it in transit. A Japanese-locale Windows console is
  cp932 with `errors='strict'`, so anything outside ASCII raises at the write rather than
  degrading — a log line that has not been sanitized fails loudly there (observed
  2026-08-20). An assertion over a hook's stderr
  matches the ASCII halves on either side of it rather than the character itself.
  Observed 2026-08-09.
- A bare `bash` handed to Python's `subprocess` is resolved by Windows' process search,
  which looks in `System32` before PATH, so it starts the WSL launcher
  `C:\Windows\System32\bash.exe`, not Git Bash, even from a Git-Bash shell. On a machine
  with no WSL distribution that launcher exits 1 and prints a UTF-16 message, and the
  suite it was meant to run never starts. `shutil.which("bash")` follows PATH and returns
  Git's `usr\bin\bash.exe` there. Observed 2026-11-27 with
  `subprocess.run(["bash", "-c", "uname -s"])` (exit 1, WSL message) against
  `shutil.which("bash")` (Git Bash, `MINGW64_NT-10.0-22631`).

## Host platform — macOS / BSD

- `/tmp` is a symlink to `/private/tmp`, so a path comparison against a temp directory
  needs `realpath` + `normcase` on both sides or it fails there and nowhere else.
  Observed 2026-08-05.
- `sed -i` requires an explicit empty suffix argument (`sed -i ''`) where GNU `sed` takes
  none, so the empty string is an option argument on this platform and a file operand on
  the other. Observed 2026-08-20.

## Toolchain — uv

- `uv run python <script>` does not parse a script's PEP 723 `# /// script` header; only
  `uv run --script <script>` (equivalently `uv run <script>`) resolves the dependencies
  declared in it. Under the wrong form an inline dependency raises `ModuleNotFoundError`,
  which a redirected or exit-code-ignored call swallows. Observed 2026-07-18.
- `uv run` resolves the enclosing project's environment from any cwd inside it, so a
  script launched from a temp directory that still sits under this repo picks up this
  repo's `pyproject`. `uv run --no-project` is what makes a hook run against the stdlib
  alone. Observed 2026-08-20.

## Third-party library — PyYAML

- `yaml.safe_load` turns an unquoted date or timestamp scalar into `datetime.date` or
  `datetime.datetime` (a subclass of `datetime.date`), and raises `ValueError`, not
  `yaml.YAMLError`, when a component is out of range: `2026-02-30` ("day is out of range for
  month"), `2026-13-01` ("month must be in 1..12"), `2026-09-02T25:00:00+09:00` ("hour must
  be in 0..23"). A frontmatter reader that catches only `yaml.YAMLError` lets those values
  escape as exceptions. The same timestamp in double quotes loads as `str`. Observed
  2026-12-02 with PyYAML 6.0.4 under Python 3.12.11, by loading each value through
  `check_progress.parse_frontmatter` in the `uv run --script` environment the
  `check_progress` tests run in.

## Real-world command corpus

- `>|` (the noclobber override) had 0 genuine occurrences in 13,824 Bash commands from a
  single installation's history, measured 2026-08-20. That is why the ledger's redirect
  scan does not recognise it. One genuine occurrence in any consumer's corpus reopens it.

## Harness — Claude Code

- A PreCompact hook that writes anything to stdout invalidates Claude Code's
  precomputed-compaction reuse, so the common case (nothing pending) has to emit zero
  bytes, not a short line. Observed 2026-08-09.
- haiku-class models under-judge the `/progress` router's main-verb and word-boundary
  fallback; the router sampling suites need a sonnet-class model to measure the router
  rather than the model. Observed 2026-07-18.
- A `UserPromptSubmit` hook's `additionalContext` string is compared against a fixed
  constant `NEr = 10000` as `if (e.length <= s) return e`: a string at or under 10,000
  UTF-16 code units (JS `String.length`, not Python codepoints and not UTF-8 bytes) is
  delivered inline; one unit over collapses the whole payload to a 2,000-UTF-16-unit
  preview, cut back to the nearest preceding line break. Both figures are read directly
  from the shipped Claude Code binary at version 2.1.270, not measured by running a
  hook — a harness upgrade can move either without anything in this repository
  detecting it. Observed 2026-09-15.
- The em dash constraint above (win32 / cp932) also reaches a test's own PASS/FAIL
  message text, not only a hook's stderr: `print()`-ing an assertion message
  containing U+2014 under the default console codepage raises `UnicodeEncodeError`
  from inside the test's own `ok()`/ `bad()` helper, which looks like the assertion
  logic crashed rather than a codec mismatch. Observed 2026-09-15 while adding
  `tests/test_session_init_bootstrap.py`'s harness-anchor assertion message.
- Claude Code expands a slash command only when the prompt begins with `/`, so
  `pj:X /progress sub` reaches the model as plain text and the skill body is not
  injected. `UserPromptSubmit` receives the raw typed text, so a `pj:` token later in a
  prompt such as `/taskflow:progress check pj:X` still reaches the hook inside its parse
  window. That is why the board's progress launch prompt is command-first and carries
  `pj:` last. Observed 2026-11-08 with one CLI 2.1.319 print-mode probe and one VS Code
  2.1.233 transcript turn (small n). Not observed: whether the VS Code extension
  executes a leading `/` prefilled from an `open?prompt=` URL when Enter is pressed.

## Sibling implementation — the Pi taskflow extension

- The `@notes` entry line and its auto-managed comment are a literal contract shared with
  the taskflow extension in the Pi repository, which is not part of this checkout: each
  side parses what the other writes. The two once diverged and could not read each other.
  Changing the entry form means changing both implementations and the shared spec, not
  relaxing the byte-exact assertion on either side. The mirror assertion lives in that
  repository's `binding.test.ts`. Verified 2026-08-08.
- The two runtimes disagree about line endings on win32, and the shared files (`progress.md`,
  the task markdown) are where it shows. CPython's text mode translates `\n` to the platform
  separator on write unless `newline=` is passed, so a Python writer emits CRLF here; Node's
  `readFileSync(p, "utf-8")` performs no translation, so the Pi side sees those `\r` bytes
  while Python's own `read_text` hides them behind universal newlines. A `\n`-literal regex
  on the Pi side therefore stops matching what this side wrote. An assertion that a writer
  emits LF is only discriminating on win32; it passes vacuously on Linux and macOS, where
  the untranslated and translated forms coincide. Observed 2026-08-29 against
  `packages/taskflow` at `dist/task-rebuild.js`.
- That same text-mode round trip rewrites the WHOLE file, not just the appended region:
  the capture hook's first `@log` append re-encodes an entire task markdown to CRLF on
  win32. So a raw-byte digest over any section of a task markdown reads "changed" after
  the first append here and "unchanged" on Linux, and a test comparing a section across
  hook invocations has to normalize line endings before hashing — at the cost of no longer
  seeing an edit that changes only line endings inside that section. Observed 2026-09-02 by
  running `append_auto_binding` against a fixture task markdown in a temp directory and
  reading the bytes back with `od -c`.

## The live machine — `_projects/_state/`

- The real state directory holds live sessions' data and is gitignored, so whatever a
  misdirected run deletes there is not recoverable by git.
- A live session writes and consumes its own `<sid>.touched` continuously, so the
  directory's file count churns while a suite runs: measured 471 → 472 → 471 inside one
  run on 2026-08-21. A before/after file count against the real directory is therefore
  second-order evidence, and a red count is re-run before it is read as a leak.
- Attribution needs a lookup by the full 36-character synthetic session id. A 2–4
  character prefix collides with live sessions: a live `f005be44-….json` made an `f0`
  prefix check false-positive on 2026-08-21.
