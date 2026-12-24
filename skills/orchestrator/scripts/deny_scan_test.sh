#!/usr/bin/env bash

set -u
unset CLAUDE_CODE_SESSION_ID

HERE="$(cd "$(dirname "$0")" && pwd)"
SCAN="$HERE/deny_scan.sh"

[ -f "$SCAN" ] || { echo "deny_scan.sh not found next to this script" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
N=0

DS_OUT=""
DS_RC=0

run_ds() {
  DS_OUT="$(bash "$SCAN" "$@" 2>/dev/null)"
  DS_RC=$?
}

bounded() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 10 "$@"
  else
    "$@"
  fi
}

expect() {
  local name="$1" ew="$2" erc="$3"
  N=$((N + 1))
  if [ "$DS_OUT" = "$ew" ] && [ "$DS_RC" = "$erc" ]; then
    PASS=$((PASS + 1))
    printf 'ok   %2d  %s\n' "$N" "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %2d  %s — expected [%s]/%s, got [%s]/%s\n' \
      "$N" "$name" "$ew" "$erc" "$DS_OUT" "$DS_RC"
  fi
}

mk_agent() {
  local root="$1" session="$2" id="$3" desc="$4"
  local dir="$root/proj/$session/subagents"
  mkdir -p "$dir"
  printf '{"agentType":"general-purpose","description":"%s"}' "$desc" \
    > "$dir/agent-$id.meta.json"
  echo "$dir/agent-$id.jsonl"
}

DENIAL_CLASSIFIER='{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"Permission for this action was denied by the Claude Code auto mode classifier. Reason: Blocked."}]}}'
DENIAL_MANUAL="{\"type\":\"user\",\"message\":{\"content\":[{\"type\":\"tool_result\",\"is_error\":true,\"content\":\"The user doesn't want to proceed with this tool use.\"}]}}"
DENIAL_TOOL_PLAIN='{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"tool_use_id":"toolu_x"}]},"toolUseResult":"Error: Permission to use Bash has been denied. IMPORTANT: You *may* attempt to accomplish this action using other tools."}'
DENIAL_RULE_NO_KIND='{"type":"user","message":{"content":[{"type":"tool_result","content":"<tool_use_error>File is in a directory that is denied by your permission settings.</tool_use_error>","is_error":true,"tool_use_id":"toolu_r"}]},"toolUseResult":"Error: File is in a directory that is denied by your permission settings."}'
OK_RESULT='{"type":"user","message":{"content":[{"type":"tool_result","is_error":false,"content":"file written"}]}}'
ASSISTANT='{"type":"assistant","message":{"content":[{"type":"text","text":"working"}]}}'
DENIAL_HOOK='{"type":"user","message":{"content":[{"type":"tool_result","content":"Blocked by a project hook: take the sanctioned route.","is_error":true,"tool_use_id":"toolu_h"}]},"toolUseResult":"Error: Blocked by a project hook: take the sanctioned route.","toolDenialKind":"permission-rule"}'

R="$WORK/t2"
T="$(mk_agent "$R" sess1 bbb 'turn two desc')"
printf '%s\n%s\n%s\n' "$ASSISTANT" "$DENIAL_CLASSIFIER" "$OK_RESULT" > "$T"
run_ds --desc 'turn two desc' --project-root "$R"
expect "classifier denial detected" "DENIED 1" 1

R="$WORK/t3"
T="$(mk_agent "$R" sess1 ccc 'turn three desc')"
printf '%s\n' "$DENIAL_MANUAL" > "$T"
run_ds --desc 'turn three desc' --project-root "$R"
expect "manual denial detected" "DENIED 1" 1

R="$WORK/t4b"
T="$(mk_agent "$R" sess1 ddb 'turn four-b desc')"
printf '%s\n%s\n' "$ASSISTANT" "$DENIAL_TOOL_PLAIN" > "$T"
run_ds --desc 'turn four-b desc' --project-root "$R"
expect "current tool-denial wording detected" "DENIED 1" 1

R="$WORK/t4e"
T="$(mk_agent "$R" sess1 dde 'turn four-e desc')"
printf '%s\n' "$DENIAL_RULE_NO_KIND" > "$T"
run_ds --desc 'turn four-e desc' --project-root "$R"
expect "permission-settings denial without toolDenialKind detected" "DENIED 1" 1

R="$WORK/t6"
mkdir -p "$R/proj"
run_ds --desc 'no such turn' --project-root "$R"
expect "unresolvable desc fails visible" "NO-TRANSCRIPT" 2

R="$WORK/t7"
T="$(mk_agent "$R" sess1 fff 'turn seven desc (re-run)')"
printf '%s\n' "$DENIAL_CLASSIFIER" > "$T"
run_ds --desc 'turn seven desc' --project-root "$R"
expect "prefix desc does not collide" "NO-TRANSCRIPT" 2

R="$WORK/t10"
T="$(mk_agent "$R" sess1 jjj 'turn ten desc')"
printf '%s\n%s\n' "$ASSISTANT" "$DENIAL_HOOK" > "$T"
run_ds --desc 'turn ten desc' --project-root "$R"
expect "hook-worded denial detected by its toolDenialKind" "DENIED 1" 1

R="$WORK/t13"
T="$(mk_agent "$R" sess1 mmm 'turn thirteen desc')"
: > "$T"
run_ds --desc 'turn thirteen desc' --project-root "$R"
expect "empty transcript fails visible" "NO-TRANSCRIPT" 2

R="$WORK/t14"
T="$(mk_agent "$R" sess1 nnn 'turn fourteen desc')"
printf '%s\n' "$DENIAL_CLASSIFIER" > "$T"
printf '{"type":"assistant","message":{"content":[{"type":"text","text":"a\0b"}]}}\n' >> "$T"
run_ds --desc 'turn fourteen desc' --project-root "$R"
expect "NUL byte in transcript does not hide a denial" "DENIED 1" 1

R="$WORK/t15"
T="$(mk_agent "$R" sess1 ooo 'turn fifteen desc')"
printf '%s\n' "$OK_RESULT" > "$T"
run_ds --desc 'turn fifteen desc' --project-root "$R" --out "$R/15-deny.txt"
DS_OUT="$(head -n 1 "$R/15-deny.txt" 2>/dev/null)"
expect "--out file starts with the verdict" "CLEAN" 0

DS_OUT="$(bounded bash "$SCAN" --desc 2>/dev/null)"
DS_RC=$?
expect "a bare --desc is a usage error, not a hang" "" 64

R="$WORK/t21"
T_A="$(mk_agent "$R" sessA aaa2 'shared desc')"
printf '%s\n' "$DENIAL_CLASSIFIER" > "$T_A"
touch -d '2001-01-01 00:00:00' "${T_A%.jsonl}.meta.json" 2>/dev/null \
  || touch -t 200101010000 "${T_A%.jsonl}.meta.json"
T_B="$(mk_agent "$R" sessB bbb2 'shared desc')"
printf '%s\n' "$OK_RESULT" > "$T_B"
export CLAUDE_CODE_SESSION_ID=sessA
run_ds --desc 'shared desc' --project-root "$R"
unset CLAUDE_CODE_SESSION_ID
expect "the calling session's turn wins over a newer one elsewhere" "DENIED 1" 1

R="$WORK/t27"
T="$(mk_agent "$R" sess1 ttt 'turn with a child')"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_child1","name":"Agent","input":{}}]}}' > "$T"
D="$R/proj/sess1/subagents"
printf '{"agentType":"general-purpose","description":"child","toolUseId":"toolu_child1","spawnDepth":2}' > "$D/agent-kid1.meta.json"
printf '%s\n' "$DENIAL_HOOK" > "$D/agent-kid1.jsonl"
run_ds --desc 'turn with a child' --project-root "$R"
expect "a denial inside an agent the turn started counts" "DENIED 1" 1

R="$WORK/t28"
T="$(mk_agent "$R" sess1 uuu 'turn with a skill child')"
printf '%s\n' "$ASSISTANT" > "$T"
D="$R/proj/sess1/subagents"
printf '{"agentType":"general-purpose","parentAgentId":"uuu","spawnDepth":2}' > "$D/agent-kid2.meta.json"
printf '%s\n' "$DENIAL_HOOK" > "$D/agent-kid2.jsonl"
run_ds --desc 'turn with a skill child' --project-root "$R"
expect "a denial inside a child that names the turn as its parent agent counts" "DENIED 1" 1

R="$WORK/t30"
T_X="$(mk_agent "$R" sessX xxx 'origin session desc')"
printf '%s\n' "$DENIAL_CLASSIFIER" > "$T_X"
T_Y="$(mk_agent "$R" sessY yyy 'origin session desc')"
printf '%s\n' "$OK_RESULT" > "$T_Y"
export CLAUDE_CODE_SESSION_ID=sessZ
run_ds --desc 'origin session desc' --project-root "$R"
expect "without --session only the calling session's turns are scanned" "NO-TRANSCRIPT" 2
run_ds --desc 'origin session desc' --project-root "$R" --session sessX
expect "--session scans the turn of the session it ran in" "DENIED 1" 1
run_ds --desc 'origin session desc' --project-root "$R" --session sessY
expect "--session does not take another session's turn of the same description" "CLEAN" 0
run_ds --desc 'origin session desc' --project-root "$R" --session sessX --out "$R/30-deny.txt"
unset CLAUDE_CODE_SESSION_ID
DS_OUT="$(sed -n 4p "$R/30-deny.txt" 2>/dev/null)"
DS_RC=$?
expect "--out records the session that was scanned" "session: sessX" 0

DS_OUT="$(bounded bash "$SCAN" --desc x --session 2>/dev/null)"
DS_RC=$?
expect "a bare --session is a usage error, not a hang" "" 64

echo
echo "passed $PASS / $N"
[ "$FAIL" -eq 0 ]
