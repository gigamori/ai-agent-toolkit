#!/usr/bin/env bash

set -u
unset CLAUDE_CODE_SESSION_ID

HERE="$(cd "$(dirname "$0")" && pwd)"
OBS="$HERE/stop_observe.js"

[ -f "$OBS" ] || { echo "stop_observe.js not found next to this script" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "node not on PATH (the observer runs on it)" >&2; exit 2; }

WORK="$(mktemp -d)" && [ -d "$WORK" ] || { echo "mktemp -d failed (no temp dir to work in)" >&2; exit 2; }
WORK="$(cd "$WORK" && { pwd -W 2>/dev/null || pwd; })"

cleanup() {
  rm -rf "$WORK"
}
trap cleanup EXIT

PASS=0
FAIL=0
SKIP=0
N=0

OUT=""
ERR=""
RC=0
SESS=""

run_obs() {
  local errfile
  errfile="$(mktemp)"
  OUT="$(CLAUDE_CODE_SESSION_ID="$SESS" node "$OBS" "$@" 2>"$errfile")"
  RC=$?
  ERR="$(cat "$errfile")"
  rm -f "$errfile"
}

check() {
  local name="$1" cond="$2"
  N=$((N + 1))
  if [ "$cond" = "1" ]; then
    PASS=$((PASS + 1))
    printf 'ok   %-3s %s\n' "$N" "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %-3s %s\n' "$N" "$name"
    printf '        rc=%s\n        stdout=%s\n        stderr=%s\n' "$RC" "${OUT:0:200}" "${ERR:0:300}"
  fi
}

verdict_is() {
  local name="$1" want="$2" wrc="$3"
  check "$name" "$([ "$OUT" = "$want" ] && [ "$RC" = "$wrc" ] && echo 1 || echo 0)"
}

refusal() {
  local name="$1" wrc="$2"
  check "$name" "$([ "$RC" = "$wrc" ] && [ -z "$OUT" ] && [ "${ERR%%:*}" = "stop_observe" ] && echo 1 || echo 0)"
}

TS='2026-10-02T00:00:00.000Z'
TEXT_LINE="{\"type\":\"assistant\",\"timestamp\":\"$TS\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"working\"}]}}"
DENIAL_LINE="{\"type\":\"user\",\"timestamp\":\"$TS\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"is_error\":true,\"tool_use_id\":\"toolu_d1\",\"content\":\"stopped\"}]},\"toolDenialKind\":\"cancelled\"}"

call_line() {
  local input="${3-}"
  [ -n "$input" ] || input='{}'
  printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$TS" "$1" "$2" "$input"
}

result_line() {
  printf '{"type":"user","timestamp":"%s","message":{"content":[{"type":"tool_result","tool_use_id":"%s","content":"done"}]}}\n' "$TS" "$1"
}

mk_agent() {
  local root="$1" session="$2" id="$3" desc="$4" extra="${5:-}"
  local dir="$root/proj/$session/subagents"
  mkdir -p "$dir"
  printf '{"agentType":"general-purpose","description":"%s"%s}' "$desc" "${extra:+,$extra}" > "$dir/agent-$id.meta.json"
  : > "$dir/agent-$id.jsonl"
  echo "$dir/agent-$id.jsonl"
}

cc_run() {
  local root="$1" stem="$2" desc="$3" stop="$4"
  shift 4
  run_obs cc --stem "$stem" --desc "$desc" --task-stop "$stop" --cause ended --deadline 600 --window "${WINDOW:-1}" --project-root "$root" "$@"
}

new_case() {
  CASE="$WORK/$1"
  mkdir -p "$CASE"
}

SESS=sessA

new_case q1
T="$(mk_agent "$CASE" sessA aaa 'turn quiet')"
printf '%s\n' "$TEXT_LINE" > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn quiet' stopped
verdict_is "quiet transcript, TaskStop stopped: confirmed" "CONFIRMED" 0

new_case q3
T="$(mk_agent "$CASE" sessA aaa 'turn stop failed')"
printf '%s\n' "$TEXT_LINE" > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn stop failed' failed
verdict_is "TaskStop failed: unconfirmed" "UNCONFIRMED" 1

new_case q5
T="$(mk_agent "$CASE" sessA aaa 'turn open call')"
{ printf '%s\n' "$TEXT_LINE"; call_line toolu_b1 Bash '{"command":"sleep 600"}'; } > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn open call' stopped
verdict_is "a tool call without a result: unconfirmed" "UNCONFIRMED" 1

new_case q6
T="$(mk_agent "$CASE" sessA aaa 'turn background agent')"
{ call_line toolu_a1 Agent '{"prompt":"x"}'; result_line toolu_a1; } > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn background agent' stopped
verdict_is "an Agent call is background work unless it says otherwise: unconfirmed" "UNCONFIRMED" 1

new_case q8
T="$(mk_agent "$CASE" sessA aaa 'turn background bash')"
{ call_line toolu_b1 Bash '{"command":"make","run_in_background":true}'; result_line toolu_b1; } > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn background bash' stopped
verdict_is "a Bash call started in the background: unconfirmed" "UNCONFIRMED" 1

new_case q11
T="$(mk_agent "$CASE" sessA aaa 'turn interrupted call')"
{ printf '%s\n' "$TEXT_LINE"; call_line toolu_d1 Bash '{"command":"x"}'; printf '%s\n' "$DENIAL_LINE"; } > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn interrupted call' stopped
verdict_is "a call refused or interrupted (the mark TaskStop leaves on a running call): unconfirmed" "UNCONFIRMED" 1

new_case q12
T="$(mk_agent "$CASE" sessA aaa 'turn still writing')"
printf '%s\n' "$TEXT_LINE" > "$T"
( sleep 0.3; printf '%s\n' "$TEXT_LINE" >> "$T" ) &
WINDOW=2 cc_run "$CASE" "$CASE/05-1" 'turn still writing' stopped
wait
verdict_is "a transcript that grows during the window: unconfirmed" "UNCONFIRMED" 1

new_case q13
T="$(mk_agent "$CASE" sessA aaa 'turn with a child')"
call_line toolu_c1 Agent '{"prompt":"x","run_in_background":false}' > "$T"
result_line toolu_c1 >> "$T"
K="$(mk_agent "$CASE" sessA kid1 'child' '"toolUseId":"toolu_c1"')"
call_line toolu_k1 Bash '{"command":"sleep 600"}' > "$K"
cc_run "$CASE" "$CASE/05-1" 'turn with a child' stopped
verdict_is "an open call inside an agent the turn started: unconfirmed" "UNCONFIRMED" 1

new_case q14
T="$(mk_agent "$CASE" sessA aaa 'turn with a skill child')"
printf '%s\n' "$TEXT_LINE" > "$T"
K="$(mk_agent "$CASE" sessA kid2 'forked' '"parentAgentId":"aaa"')"
printf '%s\n' "$TEXT_LINE" > "$K"
( sleep 0.3; printf '%s\n' "$TEXT_LINE" >> "$K" ) &
WINDOW=2 cc_run "$CASE" "$CASE/05-1" 'turn with a skill child' stopped
wait
verdict_is "a child that names the turn as its parent agent and still grows: unconfirmed" "UNCONFIRMED" 1

new_case q18
mkdir -p "$CASE/proj"
cc_run "$CASE" "$CASE/05-1" 'no such turn' stopped
verdict_is "a description that resolves no transcript: unconfirmed" "UNCONFIRMED" 1

new_case q20
T="$(mk_agent "$CASE" sessB aaa 'turn of another session')"
printf '%s\n' "$TEXT_LINE" > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn of another session' stopped
verdict_is "a description found only in another session is not this turn" "UNCONFIRMED" 1

new_case q22
T="$(mk_agent "$CASE" sessA aaa 'turn observed once')"
printf '%s\n' "$TEXT_LINE" > "$T"
cc_run "$CASE" "$CASE/05-1" 'turn observed once' failed
cc_run "$CASE" "$CASE/05-1" 'turn observed once' stopped
verdict_is "a second look cannot turn an unconfirmed stop into a confirmed one" "UNCONFIRMED" 1

new_case q25
T="$(mk_agent "$CASE" sessA aaa 'turn bad window')"
printf '%s\n' "$TEXT_LINE" > "$T"
run_obs cc --stem "$CASE/05-1" --desc 'turn bad window' --task-stop stopped --cause ended --deadline 600 --window 0 --project-root "$CASE"
refusal "a window of 0 is refused" 64

new_case q26
run_obs cc --stem "$CASE/05-1" --desc x --task-stop stopped --cause hurried --deadline 600 --window 1
refusal "a cause other than deadline or ended is a usage error" 64

new_case q30
T="$(mk_agent "$CASE" sessA aaa 'turn starts a call late')"
printf '%s
' "$TEXT_LINE" > "$T"
( sleep 0.3; call_line toolu_late Bash '{"command":"sleep 600"}' >> "$T" ) &
WINDOW=2 cc_run "$CASE" "$CASE/05-1" 'turn starts a call late' stopped
wait
verdict_is "a call started during the window: unconfirmed" "UNCONFIRMED" 1

new_case q40
T="$(mk_agent "$CASE" sessA aaa 'turn of the origin session')"
printf '%s\n' "$TEXT_LINE" > "$T"
SESS=sessB
cc_run "$CASE" "$CASE/05-1" 'turn of the origin session' stopped
verdict_is "without --session only the calling session's turns are found" "UNCONFIRMED" 1
cc_run "$CASE" "$CASE/05-2" 'turn of the origin session' stopped --session sessA
verdict_is "--session observes the stop in the session the turn ran in" "CONFIRMED" 0
SESS=sessA

new_case q41
T="$(mk_agent "$CASE" sessA aaa 'turn with an origin child')"
printf '%s\n' "$TEXT_LINE" > "$T"
K="$(mk_agent "$CASE" sessA kid3 'child of the origin turn' '"parentAgentId":"aaa"')"
printf '%s\n' "$TEXT_LINE" > "$K"
SESS=sessB
( sleep 0.3; printf '%s\n' "$TEXT_LINE" >> "$K" ) &
WINDOW=2 cc_run "$CASE" "$CASE/05-1" 'turn with an origin child' stopped --session sessA
wait
SESS=sessA
verdict_is "--session also watches the agents the turn started in that session" "UNCONFIRMED" 1

new_case q42
run_obs cc --stem "$CASE/05-1" --desc x --task-stop stopped --cause ended --deadline 600 --session
refusal "a bare --session is a usage error" 64

echo
echo "passed $PASS / $((N - SKIP)) (skipped $SKIP)"
[ "$FAIL" -eq 0 ]
