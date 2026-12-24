#!/usr/bin/env bash
# deny_scan.sh — mechanical permission-denial check for one finished turn.
#
# The reply contract makes any permission denial `blocked`, but the status
# line is the turn's self-report. The denial *is* machine-visible: the subagent transcript
# records it as a tool_result with `"is_error":true` and, on the same line, a
# `"toolDenialKind"` field; transcripts older than that field carry only a
# stable phrase ("Permission for this action was denied by the Claude Code
# auto mode classifier"). This
# script greps for both, so the orchestrator can override a self-reported
# `ok` with `blocked` on evidence instead of trust.
#
# Run it on a finished attempt after its status line has been read, and on a
# stopped attempt after its stop was observed (references/harness-cc.md). It
# covers only what the transcripts hold when it runs: background work a turn
# leaves running past its reply is not covered.
# Claude Code only: Pi has no permission layer, so no denial can occur there
# (see references/harness-pi.md).
#
# Output (stdout is the verdict, like watchdog.sh):
#   CLEAN          exit 0 — no denial in the turn's transcript
#   DENIED <n>     exit 1 — n denial results found: the turn's status is
#                  `blocked` regardless of what its reply said — unless
#                  TaskStop was called for the attempt: a stop can leave a
#                  trace that reads like a refusal, so the run's code reads
#                  it then as `needs-human` (scripts/exec_state.js)
#   NO-TRANSCRIPT  exit 2 — the description resolved no transcript, or an
#                  empty one; the check could not run (fail-visible: it is
#                  recorded as NO-TRANSCRIPT, never treated as CLEAN)
#
# --out <file> writes the same verdict to <file> as its first line, followed
# by the description, the transcript scanned and the scan time. The harness can
# drop the tool result from the session log, so a verdict printed only on
# stdout can be lost. A failed write is
# reported on stderr and changes neither the verdict nor the exit code.
#
# Resolution reuses the watchdog's key: the delegation call's description,
# matched verbatim against agent-*.meta.json of one session only — the one
# --session names (the session the attempt was reserved in, which a session
# that took the run over passes), else the calling session, the one
# CLAUDE_CODE_SESSION_ID names, which Claude Code sets in its Bash tool (the
# Start probe in SKILL.md reads it). Descriptions repeat across
# sessions, so a machine-wide search can take another run's turn for this one. With
# the variable empty or unset the search is machine-wide again, which is how
# a transcript of another session is scanned on purpose (the canary below).
# Descriptions are unique per attempt within a workspace (the run's code names
# each `<attempt> <mode> <run directory name>`); if several files match anyway,
# the most recently modified one is taken.

set -u

# Denial patterns, matched as FIXED STRINGS (grep -F) and only on lines that
# also carry "is_error":true. That guard does not exclude program output: a
# failing Bash command's stdout is written to an "is_error":true line too, so
# a turn that greps or diffs a file containing these phrases trips the scan.
# The structural field below cannot be tripped that way.
#
# Every entry here must be MEASURED on a real transcript, never guessed: a
# pattern that matches nothing is indistinguishable from a run with no denial,
# and this script fails open. Keep superseded phrases rather than replacing
# them — old logs stay scannable and a reverted wording still trips the scan.
#
#   1. Auto-mode classifier wording.
#   2. Manual-deny wording; UNVERIFIED against a real manual deny.
#   3. Current template family. The texts take the forms
#        "Error: Permission to use Bash has been denied. IMPORTANT: ..."
#        "Error: Permission to use Bash with command hostname has been denied."
#      so the tool name and an optional " with command <cmd>" clause both vary.
#      The pattern is therefore the invariant prefix, deliberately stopping
#      before the tool name so an Edit/Write/WebFetch denial trips it too. It
#      is NOT narrowed to Bash.
#   4. Permission-rule wording for a file access: the tool_result carries
#        "<tool_use_error>File is in a directory that is denied by your
#        permission settings.</tool_use_error>" with "is_error":true and no
#      "toolDenialKind" field, so patterns 1-3 and the field do not match it.
#
# `deny_scan_test.sh` runs on fixed fixtures, so it cannot notice the real
# format changing. The canary is the manual check, an obligation: after any
# Claude Code upgrade, or whenever a turn is known to have been denied, scan a
# transcript that holds a real denial and confirm DENIED (for a transcript of
# another session, put CLAUDE_CODE_SESSION_ID= in front of the command). A
# CLEAN there means the field or the phrases moved and need re-measuring.
PATTERNS=(
  'Permission for this action was denied'
  "The user doesn't want to proceed"
  'Permission to use '
  'denied by your permission settings'
)

# Structural denial marker. Claude Code writes it on the denied call's own
# tool_result line, next to "is_error":true, whatever refused the call: a
# permission rule, a PreToolUse hook's own reason text, the auto-mode
# classifier, or a permission prompt that was not approved. It is the
# primary key; the PATTERNS above remain for transcripts written before the
# field existed. Observed shapes and dates: docs/dev/test-constraints.md.
#
# Every kind counts, `cancelled` (the call was interrupted) and
# `automode-unavailable` (the classifier could not be reached) included:
# each is a call the turn asked for that did not run.
DENIAL_FIELD='"toolDenialKind":"'

PROJECT_ROOT="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects"
SESSION="${CLAUDE_CODE_SESSION_ID:-}"

usage() {
  cat >&2 <<'EOF'
usage: deny_scan.sh --desc <delegation description> [--session <id>] [--out <file>] [--project-root <p>]

  --desc <text>      The description string passed on the delegation call,
                     used verbatim to resolve the agent's transcript.
  --session <id>     The session the attempt was reserved in; only that
                     session's agents are searched. Default: the calling
                     session (CLAUDE_CODE_SESSION_ID).
  --out <file>       Also write the verdict, the description, the transcript
                     scanned and the scan time to <file>.
  --project-root <p> Override the session-log root.
EOF
  exit 64
}

DESC=""
OUT=""
# A flag given last, with no value, is a usage error: `shift 2` would leave
# the arguments unchanged and this loop would never end.
while [ $# -gt 0 ]; do
  case "$1" in
    --desc)         [ $# -ge 2 ] || usage; DESC="$2"; shift 2 ;;
    --out)          [ $# -ge 2 ] || usage; OUT="$2"; shift 2 ;;
    --session)      [ $# -ge 2 ] || usage; SESSION="$2"; shift 2 ;;
    --project-root) [ $# -ge 2 ] || usage; PROJECT_ROOT="$2"; shift 2 ;;
    -h|--help)      usage ;;
    *) echo "deny_scan: unknown argument: $1" >&2; usage ;;
  esac
done
[ -n "$DESC" ] || { echo "deny_scan: --desc is required" >&2; usage; }

# File mtime, portable across GNU coreutils (stat -c) and BSD/macOS
# (stat -f). Either failing falls through to 0, which only matters when
# several meta files match the same description — a contract violation to
# begin with; the unique-description case never compares mtimes.
mtime_of() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0
}

# The --out record. Its first line is the verdict exactly as stdout prints
# it, so `head -n 1` reads it back; the rest says what was scanned and when.
write_out() {
  [ -n "$OUT" ] || return 0
  {
    echo "$1"
    echo "desc: $DESC"
    echo "transcript: ${transcript:--}"
    echo "session: ${SESSION:-all}"
    [ -z "$descendants" ] || printf '%s\n' "$descendants" | sed 's/^/descendant: /'
    [ -z "$kinds" ] || echo "kinds:$kinds"
    echo "scanned: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } 2>/dev/null > "$OUT"
}

# The meta.json files a description may resolve to: the calling session's
# own agents, or every agent on the machine when no session is known.
candidate_metas() {
  if [ -n "$SESSION" ]; then
    find "$PROJECT_ROOT" -maxdepth 4 -name 'agent-*.meta.json' \
      -path "*/$SESSION/subagents/*" -print0 2>/dev/null
    return
  fi
  find "$PROJECT_ROOT" -maxdepth 4 -name 'agent-*.meta.json' -print0 2>/dev/null
}

# One grep over the whole candidate set, not one per file.
# Only matching files reach the loop, so mtime_of runs once per match.
needle="\"description\":\"$DESC\""
transcript=""
kinds=""
descendants=""
best_mtime=0
while IFS= read -r meta; do
  [ -n "$meta" ] || continue
  mtime=$(mtime_of "$meta")
  if [ "$mtime" -ge "$best_mtime" ]; then
    best_mtime=$mtime
    transcript="${meta%.meta.json}.jsonl"
  fi
done <<EOF
$(candidate_metas | xargs -0 -r grep -lF -- "$needle" 2>/dev/null)
EOF

# -s as well as -f: a resolved 0-byte transcript would otherwise scan CLEAN,
# indistinguishable from a turn with no denial.
if [ -z "$transcript" ] || [ ! -f "$transcript" ] || [ ! -s "$transcript" ]; then
  write_out "NO-TRANSCRIPT"
  echo "NO-TRANSCRIPT"
  echo "deny_scan: no usable transcript for --desc \"$DESC\"${transcript:+ (resolved $transcript, missing or empty)}" >&2
  exit 2
fi

# Every agent the turn started, at any depth, is scanned with it: a denial in
# an agent the turn delegated to is still a refused call of the turn's work,
# and the turn's own transcript shows only that agent's final reply. A child names its parent in its meta.json one of two ways:
# `toolUseId`, the id of the Agent call that started it, or `parentAgentId`,
# the parent's agent id, which is all a child forked by a Skill carries.
AGENT_DIR="$(dirname "$transcript")"
children_of() {
  local id pats
  id="$(basename "$1" .jsonl)"
  pats="\"parentAgentId\":\"${id#agent-}\""
  while IFS= read -r tu; do
    [ -n "$tu" ] || continue
    pats="$pats
\"toolUseId\":\"$tu\""
  done <<EOF
$(grep -ao '"id":"toolu_[A-Za-z0-9_]*"' "$1" 2>/dev/null | sed 's/.*:"//; s/"$//' | sort -u)
EOF
  find "$AGENT_DIR" -name 'agent-*.meta.json' -print0 2>/dev/null \
    | xargs -0 -r grep -lF -- "$pats" 2>/dev/null \
    | sed 's/\.meta\.json$/.jsonl/'
}

frontier="$transcript"
while [ -n "$frontier" ]; do
  found="$(printf '%s\n' "$frontier" | while IFS= read -r t; do children_of "$t"; done | sort -u)"
  frontier=""
  while IFS= read -r c; do
    [ -n "$c" ] && [ -f "$c" ] && [ "$c" != "$transcript" ] || continue
    printf '%s\n' "$descendants" | grep -qxF -- "$c" && continue
    descendants="${descendants:+$descendants
}$c"
    frontier="${frontier:+$frontier
}$c"
  done <<EOF
$found
EOF
done

# One pass over the "is_error":true lines, matching the structural field or
# any phrase, so a line that trips several needles counts once. -a on every
# grep: without it a transcript holding a NUL byte is answered with the
# single line "Binary file ... matches", which carries no needle, and the
# verdict comes out CLEAN.
needles="$DENIAL_FIELD"
for pat in "${PATTERNS[@]}"; do
  needles="$needles
$pat"
done
count=0
while IFS= read -r t; do
  [ -n "$t" ] || continue
  n=$(grep -aF '"is_error":true' "$t" 2>/dev/null | grep -caF -- "$needles" || true)
  count=$((count + n))
done <<EOF
$transcript
$descendants
EOF

if [ "$count" -gt 0 ]; then
  kinds=$(printf '%s\n' "$transcript" "$descendants" | sed '/^$/d' \
    | while IFS= read -r t; do grep -aF '"is_error":true' "$t" 2>/dev/null; done \
    | grep -ao '"toolDenialKind":"[^"]*"' | sed 's/.*:"//; s/"$//' \
    | sort | uniq -c | awk '{printf " %s=%s", $2, $1}')
  write_out "DENIED $count"
  echo "DENIED $count"
  echo "deny_scan: $count denial tool_result(s) in $transcript${descendants:+ and the agents it started}${kinds:+ --${kinds}}" >&2
  exit 1
fi
write_out "CLEAN"
echo "CLEAN"
exit 0
