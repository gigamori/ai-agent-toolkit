# Test constraints — the standalone skills

Facts about the world outside this repository that the test suites under `skills/` depend
on. A test file cannot state these: it is read by agents that hold only this checkout, and
a claim about a host platform, a third-party CLI, or a measured model behaviour cannot be
checked from here. They are collected once, with the date each was observed and how.

This is the single constraints document for the `skills/` test-knowledge gate
([`test-gate.md`](test-gate.md)). Entries are allowed to go stale — whoever next finds one
dead deletes it. Nothing links back to it and no check fails when it drifts.

## Host platform — win32 with a Japanese locale (cp932)

- The byte `0x8f` is a valid cp932 lead byte and is not valid UTF-8 on its own. Decoded
  through the host locale on such a machine it produced garbage; decoded with
  `errors="strict"` it kills `subprocess`'s reader thread outright, so the caller gets
  `stdout is None` and hands that to `json.loads`. Observed 2026-08-18 while fixing the
  child-CLI decode path.
- cp932 has no representation for characters such as an emoji, so encoding a prompt
  through the locale codec raises `UnicodeEncodeError` before the child process ever sees
  it. `encoding=` governs stdin as well as stdout. Observed 2026-08-18.
- A host whose locale codec is already UTF-8 cannot observe either failure — the same code
  is correct there. That is why the launcher call sites are pinned by assertions over the
  source text and not by behaviour alone. Observed 2026-08-18.
- Role and rules bodies in this repository are routinely Japanese, so a system-prompt file
  written with the platform default encoding is corrupted silently on such a host.
  Observed 2026-07-28.

## xml-wf layer A and run-dir locking -- Windows byte-range file locking

- A second open handle on the same lock file, in the same process, gets `PermissionError` (errno 13 EACCES, winerror None) from `msvcrt.locking(LK_NBLCK, ...)` while another handle holds byte 0 -- the same result whether the second handle belongs to the same process or a different one. Closing a handle that never held the lock leaves the real holder's lock intact. Observed 2026-09-29 on this host (Windows 11, CPython 3.12.11 base interpreter, uv 0.7.18); the cross-process case held in 5 of 5 trials.
- After the process holding the lock is killed, the lock stays held for roughly 0.2-0.4 ms, then becomes acquirable within about 5.2-5.6 ms (measured with perf_counter, 5 ms poll interval, 5 of 5 trials). Observed 2026-09-29, same host.
- Hard-killing (`TerminateProcess`) the real detached `wfrun _wrapper` process that held the lock, then probing the lock every 50 ms with a non-blocking attempt (`runlock.probe`): the first probe, made right after the kill, still saw it held in every kill, and the next probe saw it free 50.5-51.2 ms after the kill (timed with perf_counter; 10 of 10 kills, 2 per run over 5 runs). That is an upper bound quantized by the 50 ms poll interval, consistent with the 5.2-5.6 ms above. Observed 2026-09-29, same host, while running the integration test that kills a real wrapper.
- `os.replace` onto a file another handle has open for reading raises `PermissionError` (winerror 5) on Windows, in-process and cross-process alike; a read that overlaps the replace can also raise `PermissionError` on the reader's side. A tight-loop reader measured 1384 failed replacements out of 2000 and 922 failed reads out of 35093; the roughly 1 Hz poll rate an actual wait loop uses was not measured, so this is an upper bound on exposure, not the expected rate at that poll interval. Observed 2026-09-29, same host.
- A `subprocess.Popen` launched through a uv-managed venv's `Scripts\python.exe` reports a `.pid` that is the launcher's pid, not the child interpreter's own `os.getpid()`; the child's own `ppid` is the launcher's pid. One measured pair: `proc.pid` 21620 vs. the child's own `os.getpid()` 23924. Observed 2026-09-29, same host.

## The claude CLI (`claude -p`)

- A non-zero exit still carries a fully formed error JSON on stdout. Discarding stdout on
  a non-zero exit throws away the only classification signal there is. Observed
  2026-07-28.
- `subtype: "success"` is emitted together with `is_error: true`, so subtype is not a
  success signal. Observed 2026-07-28.
- `permission_denials` was observed with `returncode` 0 and `is_error: false`: a denial is
  invisible to both. Observed 2026-07-28.
- A denial entry's `tool_input.command` carries the command that was refused. `tool_name`
  alone cannot separate "reached for a tool it was never granted" from "sent a command no
  allow-prefix could match" — a distinction an eval spent three runs failing to make.
  Observed 2026-08-12.
- An `is_error` reply whose `terminal_reason` is `api_error` carries `api_error_status`;
  529 (overloaded) is retryable, a 4xx such as 404 is not. Observed 2026-07-28.
- An npm install on Windows puts a `claude.cmd` shim on PATH. The real executable sits
  beside it at `node_modules/@anthropic-ai/claude-code/bin/claude.exe`, and a file smaller
  than 4096 bytes at that path is a stub rather than the real binary. A prompt containing
  shell metacharacters cannot be passed safely through the shim. Observed 2026-07-28.
- `--append-system-prompt-file` is absent from older installs. The probe separates
  "unknown option" (unsupported) from "file not found" (supported); anything else is
  indeterminate. Observed 2026-07-28.
- `--output-format stream-json --verbose` prints one `type:"result"` event per turn;
  `--output-format json` prints only the last. A child that starts an agent in the
  background gets a further turn for each task notification, and a refusal inside that
  agent is listed in `permission_denials` on the result of the turn that started it, not
  on the last result. `json` showed it in 1 of 7 agent-refusal runs, the only
  foreground agent. The union over every stream result event showed it in 6 of 6
  shapes:
  - a background agent;
  - a refusal 20 s into the agent;
  - a foreground agent;
  - an agent started in a later turn;
  - a hook refusal;
  - a refusal two agent levels down.

  Result events need not sit at the end of the stream. Observed 2026-09-26 on 2.1.270
  with haiku, one stream per shape, by running each shape through `claude -p`.
- Within one turn, `permission_denials` listed every direct refusal that could be
  produced:
  - a tool not granted (Bash running `node -e`, and Write);
  - a settings `deny` rule on a command prefix;
  - a PreToolUse hook denying through JSON or through exit 2;
  - a call needing an approval that print mode cannot give.

  An entry carries only `tool_name`, `tool_use_id` and `tool_input`; there is no kind
  and no reason. Observed 2026-09-26 on 2.1.270.
- The `permission_denials` key was on every result: 35 of 35 `json` results and every
  result event of 16 streams, `is_error` results included. Observed 2026-09-26 on
  2.1.270.
- Under `stream-json`, an API error still ends with a `type:"result"` event. That event
  carries `is_error: true`, `terminal_reason: "api_error"`, `api_error_status` and
  `permission_denials: []`, next to `subtype: "success"`. It is preceded by an
  `assistant` line whose top-level `error` names the cause. With an unknown `--model`
  the status was 404 and the exit code 1, and the run still reported a small haiku
  usage. Observed 2026-09-26 on 2.1.270, with one run.
- On the last result event `total_cost_usd` is the session total; `num_turns` and
  `usage` count the one turn. Observed 2026-09-26 on 2.1.270.
- A settings `deny` rule naming a whole tool (`"deny": ["Bash"]`) removes the tool. The
  call fails with `No such tool available`, is not in `permission_denials`, and carries
  no `toolDenialKind`. Observed 2026-09-26 on 2.1.270.
- `--allowedTools Read` does not stop every Bash call. `echo` ran without approval,
  while `node -e` under the same flags was refused. Observed 2026-09-26 on 2.1.270.
- `--permission-mode auto` was accepted without a message, and the session ran as
  `default` (haiku). Observed 2026-09-26 on 2.1.270.
- `--no-session-persistence` writes no transcript, yet each agent the child starts
  still leaves its `subagents/agent-*.meta.json` under the child's project directory.
  Observed 2026-09-26 on 2.1.270.
- `toolDenialKind` never appears in `-p` output, `json` or `stream-json`: 0 of 16
  streams. A `system` event of subtype `permission_denied` appears for rule and approval
  refusals (with an `agent_id` when inside an agent), but not for a PreToolUse hook's.
  Observed 2026-09-26 on 2.1.270.
- A `claude -p` child (2.1.286, `--model haiku`) refused a standalone `sleep 30` with
  `Blocked: standalone sleep 30. To wait for a condition, use Monitor with an
  until-loop …` although its allow list held `Bash(sleep *)`, so the refusal came from an
  input guard and not from a permission rule. `sleep 2` and
  `node -e "setTimeout(()=>{},2000)"` ran. Only those values were tried: where the guard
  starts, and whether `sleep 120` is refused (expected, never run in a child), were not
  measured. Observed 2026-10-02.
- Headless `claude -p` 2.1.286 with `--permission-mode manual --permission-prompts none`
  refused `exec bash <path>/watchdog.sh …` although the allow list held the exact rule
  `Bash(exec bash <path>/watchdog.sh *)`; the reason given was `'exec' evaluates
  arguments as shell code`. One run, and the child did not retry. Other permission modes
  and an interactive session were not tried. Observed 2026-10-02.
- A `bash <path>/watchdog.sh` started in the background without `exec` kept running
  after TaskStop: two such watchdogs were still alive at 00:38:36 JST, 2 min 54 s and
  about 2 min after their TaskStops, found by searching live process command lines and
  then killed by pid. One session, Claude Code 2.1.286 on Windows. Observed 2026-10-03
  JST (still 2026-10-02 in UTC). A search for the watchdogs of an earlier run on
  2026-10-02 at 23:22 JST found none; no cause was established (an exit at their own
  stall or deadline limit is possible but fits the times only in part).

## The pi CLI (`pi -p`)

- On Windows the `pi.CMD` npm shim silently truncates a multi-line prompt at the first
  newline. The launcher therefore resolves node plus the package entry point instead, and
  refuses to run at all when it cannot. Observed 2026-07-29.
- An open stdin pipe makes `pi -p` block forever before dispatch; it has to be launched
  with stdin closed. Observed 2026-07-29.
- `@file` on the command line attaches the file as content to reason about rather than as
  the turn's instruction — a probe that used it drew a prompt-injection refusal. The
  prompt has to ride on argv. Observed 2026-07-29.
- A reply to a JSON-shaped question comes back wrapped in a ```json code fence often
  enough that the brace-extraction pass is load bearing. Observed 2026-07-29.
- A tool-using step emits one `turn_end` per agent-loop iteration. The intermediate ones
  carry `stopReason: "toolUse"` and an empty content list; only the last carries the
  reply. Reading the first classified every tool-using step as an empty result. Observed
  2026-07-30.
- `turn_end` usage is per-iteration, not a running total, so it has to be summed. Real
  values from one captured tool-using step: input 2247 then 2438, output 189 then 160.
  Observed 2026-07-30.
- pi's model matcher falls back to a substring match on the model id, so the canonical
  name `opus` reaches `opus[1m]`. An exact-equality check would reject the default
  adjudicator on every pi workflow. Observed 2026-07-30.
- pi has no per-command tool matching, so a Claude-Code-style `Bash(git:*)` specifier can
  only be widened to the whole tool. Observed 2026-07-30.
- pi leaves a tool-spawned child alive when the parent is reaped by a plain
  `subprocess.run(timeout=)`: a Bash-tool `sleep 120` survived after node.exe was gone.
  The launcher has to kill the process tree. Observed 2026-07-30.
- The `pi -p --mode json` stream fixtures under
  `skills/mode-orchestrator/scripts/fixtures/` are carved from a real stream captured
  against pi 0.84.1 on 2026-08-13. Only long text and thinking bodies were trimmed and
  toolResults emptied; every key and nesting level is as measured.
- A skill whose `SKILL.md` frontmatter is not valid YAML is dropped from Pi's skill list,
  and the session runs without it. A bare double quote inside a double-quoted frontmatter
  value ended the YAML scalar: Pi's own `parseFrontmatter` rejected `skills/xml-wf/SKILL.md`
  with `Nested mappings are not allowed in compact mappings at line 4, column 16`; the
  `pi -p --mode json` session's system prompt listed no `xml-wf` skill; the driver's stderr
  was 0 bytes; and the same parser accepted the other 28 of the 29 `SKILL.md` files of the
  tree. Calling `loadSkills` directly returned 0 skills with the warning in its
  diagnostics, so the message exists in the API and did not reach stderr in that run. Observed
  2026-11-07 in one end-to-end arm run (Windows 11, Node v24.22.1; Pi version not recorded),
  by reading the session's system prompt and calling `parseFrontmatter` and `loadSkills`
  from node on the tree's files.
- Pi's `read` tool returns at most 2,000 lines or 51,200 bytes (`50 * 1024`) of a file per
  call, whichever it reaches first. Past that point the result is cut and ends with a
  `Use offset=N to continue.` notice; the rest arrives only if the reader follows it. The
  bytes are the file as stored, so a CRLF checkout counts each line ending as two. A file
  the orchestrator or a builder reads once (`SKILL.md`, `references/run-llm.md`,
  `references/spec.md`) is therefore cut for a reader that does not follow the notice.
  Observed 2026-11-08 in the installed `@earendil-works/pi-coding-agent` 1.1.0
  (`dist/core/tools/truncate.js`: `DEFAULT_MAX_LINES`, `DEFAULT_MAX_BYTES`; `dist/core/tools/read.js`
  appends the notice), and on 2026-11-07 in one end-to-end arm whose orchestrator read the
  47,551-byte CRLF `run-llm.md` in one call and received it byte for byte, without a notice.

## Git Bash on Windows — process ids, `node` and PowerShell

- A bash `$!` in Git Bash is an MSYS process id, not a Windows one; `/proc/<pid>/winpid`
  maps one to the other. A node process started in the background with `node -e … &` had
  `$!` 142580, `/proc/$!/winpid` 27740 and a `process.pid` of 27740 as node itself
  reported it; the shell's own `$$` mapped to 2828. Observed 2026-10-02 from Git Bash,
  one run; no Git for Windows version was recorded.
- Started from node as `usr/bin/bash.exe -c '<two statements>'` (`cat /proc/$$/winpid;
  true`), the spawned child's `child.pid` equalled the shell's `/proc/$$/winpid` (25448 in
  the one trial). With a lone command (`cat /proc/$$/winpid`) the two differed in all 4
  trials (two shells, two runs each), for example 2636 and 30620. That fits bash
  executing a lone command in place, which moves the shell's MSYS pid onto another
  Windows process, but the cause was not measured. Observed 2026-10-02.
- Git's `bin/bash.exe` is a wrapper: started from node with the same two-statement
  script, `child.pid` was 25000 and the shell's winpid 26992. That the shell is the
  wrapper's child is inferred from the mismatch and from a `taskkill /F /T` of the
  wrapper's tree, after which both recorded process ids were gone within 0.2 s; no
  parent pid was read. Observed 2026-10-02, one trial.
- Reading a process through `powershell.exe` and
  `[System.Diagnostics.Process]::GetProcessById`: a pid that does not exist raises
  `ArgumentException`; a running one yields its name and its start time as a FILETIME;
  pid 4 cannot be read; one call took 150 to 250 ms; a FILETIME is about 1.3e17, beyond
  the exact range of a JavaScript number, so it has to travel as a string. Observed
  2026-10-02 on Windows; the number of trials and the tool versions were not recorded.

On Git Bash, the `judge_gate_test.sh` case for an MSYS citation refused
`/tmp/...` under the default temporary mount (94 of 95 cases passed). Setting
`TMPDIR` to a drive-prefixed scratch directory (such as `/c/.../tmp/judge`)
made the same case pass and the same suite report 95 of 95, with no judge-code
changes. Observed 2026-11-26 by running the suite under both configurations.
`cygpath -u` returns `/tmp/...` for a file under that mount, and the path
helpers (`gate_util.js::nativePath`) translate only the drive form
(`/c/...`). Since 2026-11-27 `judge_gate_test.sh` and `delegation_plan_test.sh`
build the drive form from `cygpath -m` instead, so both pass under the default
`TMPDIR` (observed 2026-11-27 under Git Bash with `TMPDIR` unset). Paths under
MSYS virtual mounts remain unsupported.

## Claude Code transcripts — how a permission denial is serialized

- The current template family puts the phrase in the transcript line's `toolUseResult`
  field, not in the `tool_result` content: `Error: Permission to use Bash has been
  denied. …` and `Error: Permission to use Bash with command <cmd> has been denied.` Both
  were real Bash denials that the two older phrasings missed completely. Measured
  2026-08-12 from two real transcripts.
- The two older phrasings still occur: `Permission for this action was denied by the
  Claude Code auto mode classifier.` and `The user doesn't want to proceed with this tool
  use.` Observed 2026-08-12.
- An ordinary tool failure uses the same `is_error: true` line shape, so a detector keyed
  on `is_error` alone reports every failed command as a denial. Observed 2026-08-12.
- Current transcripts put a top-level `toolDenialKind` field on the denied call's own line,
  next to `is_error: true`. Five values were observed: `permission-rule` (Claude Code's own
  denial templates, its don't-ask mode included, and PreToolUse hooks; no settings file on
  that machine had a `deny` rule), `user-rejected`, `automode-blocked`,
  `automode-unavailable` and `cancelled`. All 967 lines carrying it also carried
  `is_error: true`. The earliest version seen carrying it was 2.1.201; every phrase-matched
  line without it, bar the one false positive below, came from 2.1.195 or older. Measured
  2026-09-23 over one machine's `~/.claude/projects` (8123 transcripts).
- A PreToolUse hook's deny reason is written verbatim as the tool_result content, under
  `toolDenialKind: "permission-rule"`, so its wording is the hook author's and no fixed
  phrase covers it. Observed 2026-09-23 on three real denials from 2026-09-22.
- In a `claude -p` session, a refusal recorded because print mode cannot ask for an
  approval carries `toolDenialKind: "user-rejected"`, not `permission-rule`. This held
  for a tool not granted and for a Write needing permission. A settings `deny` rule
  and both PreToolUse hook forms carry `permission-rule`, and so does the same refusal
  inside an agent the session started. The refused call's line in an agent's own
  transcript carries the field; the parent session's transcript has no line for it.
  Observed 2026-09-26 on 2.1.270: 8 refusals across 8 persisted sessions.
- `cancelled` reads `The user doesn't want to take this action right now. STOP what you are
  doing …` and `automode-unavailable` reads `<model> is temporarily unavailable, so auto
  mode cannot determine the safety of <Tool> right now. …`; neither contains an older
  phrase. Observed 2026-09-23.
- A failing Bash command's stdout lands in an `is_error: true` line of the same shape, so a
  phrase detector trips on program output that quotes a denial phrase: one such line, on
  2.1.226, was a `diff` of a file containing the phrases. The field cannot match that way,
  because inside tool output it is JSON-escaped. Observed 2026-09-23.
- Claude Code sets `CLAUDE_CODE_SESSION_ID` in its Bash tool, and it names the session whose
  `<project>/<session>/subagents/` directory holds the `agent-*.meta.json` of the agents that
  session starts. Observed 2026-09-25 in one session: the variable held that session's id,
  and that directory held the metas of the agents started from it.
- A subagent's `agent-*.meta.json` names its parent in one or both of two fields:
  `toolUseId`, the id of the Agent tool call in the parent's transcript that started it, and
  `parentAgentId`, the parent's agent id. An agent the Agent tool started carries `toolUseId`,
  some of them `parentAgentId` as well; an agent a Skill forks carries only `agentType`,
  `parentAgentId` and `spawnDepth`. All sit in the calling session's `subagents/` directory.
  Observed 2026-09-25 over one machine's `~/.claude/projects`.
- GNU grep 3.0 (Git for Windows) answers a file containing a NUL byte with the single line
  `Binary file <path> matches` instead of the matching lines, unless given `-a`. One session
  transcript on this machine held 11679 NUL bytes; no subagent transcript held any.
  Observed 2026-09-23.
- A TaskStop that cut a running tool call left that call in the transcript as a refused
  one, `toolDenialKind: user-rejected`, and the denial check reported it. Three
  occurrences on 2026-10-02: a foreground Agent call of a mode-orchestrator turn stopped
  at its deadline, about 04:09 JST (Claude Code 2.1.284; `deny_scan.sh` printed
  `DENIED 1`, kind `user-rejected`); a Bash `node -e` call waiting on a timer, about
  20:42 JST (2.1.286; wfrun's refusal check recorded `DENIED 1` and the step
  `error: denied`); and a Bash call `node -e "setTimeout(()=>{},120000)"`, about 23:08
  JST (2.1.286; `deny_scan.sh` printed `DENIED 1`, `user-rejected=1`). In each, the
  transcript line carrying `toolDenialKind: user-rejected` is the result of the cut call
  (for the first, stamped at the second of the stop). Two runs in which no call was open
  at the stop read clean. One sample each.

## Measured model behaviour — prompt protocols

- A prose rule asking a step to report its value and nothing else produced 0 bare values
  in 28 samples across three substrates; every sample was prose carrying the number.
  Labeled lines are the only steering this prompt has actually achieved. Measured
  2026-08-18.
- Steps reporting `work-state: complete` omitted the `output:` field in 3 of 6 samples
  while posing the fork correctly every time. Measured 2026-08-13.
- Of 28 value-typed decision payloads, 0 carried a value the ruling could have chosen; 23
  were self-invalidating prose. Measured 2026-08-13.
- 7 of 45 unambiguous steps wrapped a completion report in the decision channel instead of
  reporting completion. Measured 2026-08-13.

Every count above is a sample from one harness on one date, not a rate that holds for
another model or another prompt. Re-measure before relying on one; the harnesses that
produced them live in `skills/xml-wf/scripts/evals/`.

## officecli

No tracked skill in this repository consumes `officecli`. The measurements taken against
it on 2026-09-02 (1.0.146) moved out of this document with their only consumer when that
skill left the tracked tree; keeping them here would leave constraints whose consumer no
reader of this checkout can open. Re-measure from scratch if a tracked skill starts using
`officecli` — do not reconstruct them from memory or from a copy.
