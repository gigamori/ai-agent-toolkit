#!/usr/bin/env bash

set -u
unset CLAUDE_CODE_SESSION_ID

HERE="$(cd "$(dirname "$0")" && pwd)"
WATCHDOG="$HERE/watchdog.sh"
HARNESS_CC="$HERE/../references/harness-cc.md"

[ -f "$WATCHDOG" ] || { echo "watchdog.sh not found next to this script" >&2; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
N=0

WD_OUT=""
WD_RC=0
WD_ERR=""
WD_STDOUT=""
WD_PID=""

run_wd() {
  WD_ERR="${CASE:-$WORK}/wd.err"
  WD_OUT="$(bash "$WATCHDOG" "$@" 2>"$WD_ERR")"
  WD_RC=$?
}

bounded() {
  if command -v timeout >/dev/null 2>&1; then
    timeout 10 "$@"
  else
    "$@"
  fi
}

start_wd() {
  WD_ERR="$CASE/wd.err"
  WD_STDOUT="$CASE/wd.out"
  bash "$WATCHDOG" "$@" >"$WD_STDOUT" 2>"$WD_ERR" &
  WD_PID=$!
}

wait_wd() {
  wait "$WD_PID"
  WD_RC=$?
  WD_OUT="$(cat "$WD_STDOUT")"
}

expect() {
  local name="$1" ew="$2" erc="$3"
  N=$((N + 1))
  if [ "$WD_OUT" = "$ew" ] && [ "$WD_RC" = "$erc" ]; then
    PASS=$((PASS + 1))
    printf 'ok   %2d  %s\n' "$N" "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %2d  %s — expected [%s]/%s, got [%s]/%s\n' \
      "$N" "$name" "$ew" "$erc" "$WD_OUT" "$WD_RC"
  fi
}

expect_grep() {
  local name="$1" pat="$2" file="$3"
  N=$((N + 1))
  if grep -qE "$pat" "$file" 2>/dev/null; then
    PASS=$((PASS + 1))
    printf 'ok   %2d  %s\n' "$N" "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %2d  %s — pattern not found: %s\n' "$N" "$name" "$pat"
  fi
}

now() { date +%s; }

newcase() {
  CASE="$WORK/$1"
  mkdir -p "$CASE"
  DELIV="$CASE/NN-mode.md"
  PROOT="$CASE/projects"
  mkdir -p "$PROOT"
}

fake_agent() {
  local desc="$1" meta_age="$2" jsonl_age="$3"
  local dir="$PROOT/some-project/session-id/subagents"
  mkdir -p "$dir"
  printf '{"description":"%s"}\n' "$desc" > "$dir/agent-x.meta.json"
  printf 'line\n' > "$dir/agent-x.jsonl"
  touch -d "@$(( $(now) - meta_age ))" "$dir/agent-x.meta.json"
  touch -d "@$(( $(now) - jsonl_age ))" "$dir/agent-x.jsonl"
  AGENT_JSONL="$dir/agent-x.jsonl"
}

echo "watchdog self-tests"
echo

newcase deliv-fresh
start_wd --deliv "$DELIV" --desc "d1" --deadline 12 --poll 1 \
  --project-root "$PROOT" --log "$CASE/trace.log"
sleep 2
printf 'content\n' > "$DELIV"
sleep 4
wait_wd
expect "a turn whose deliverable was written still ends at its deadline" TIMEOUT 1

newcase stall-active
fake_agent "turn desc active" 5 0
( for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'line\n' >> "$AGENT_JSONL"; sleep 0.5; done ) &
APPENDER=$!
run_wd --deliv "$DELIV" --desc "turn desc active" --deadline 4 --stall 3 --poll 1 \
  --project-root "$PROOT"
expect "a transcript still being appended does not STALL" TIMEOUT 1
kill "$APPENDER" 2>/dev/null
wait "$APPENDER" 2>/dev/null

newcase stall-after-deliv
fake_agent "turn desc tail hang" 5 0
start_wd --deliv "$DELIV" --desc "turn desc tail hang" --deadline 60 --stall 6 --poll 1 \
  --project-root "$PROOT"
sleep 1
printf 'content\n' > "$DELIV"
wait_wd
expect "a hung tail after the deliverable is STALL, not an early exit" STALL 2

newcase resolve-other-session
fake_agent "turn desc elsewhere" 5 120
export CLAUDE_CODE_SESSION_ID=another-session
run_wd --deliv "$DELIV" --desc "turn desc elsewhere" --deadline 3 --stall 2 --poll 1 \
  --project-root "$PROOT"
unset CLAUDE_CODE_SESSION_ID
expect "an agent record in another session is not this turn's" TIMEOUT 1

newcase resolve-own-session
fake_agent "turn desc own" 5 120
export CLAUDE_CODE_SESSION_ID=session-id
run_wd --deliv "$DELIV" --desc "turn desc own" --deadline 30 --stall 3 --poll 1 \
  --project-root "$PROOT"
unset CLAUDE_CODE_SESSION_ID
expect "an agent record in the calling session is resolved" STALL 2

newcase args
for flag in --deliv; do
  WD_OUT="$(bounded bash "$WATCHDOG" --deliv - --desc d "$flag" 2>/dev/null)"
  WD_RC=$?
  expect "a bare $flag is a usage error, not a hang" "" 64
done

newcase mode-flag
run_wd --deliv - --desc "d" --mode plan --deadline 2 --poll 1 --project-root "$PROOT"
expect "a turn-mode flag is an unknown argument: the deadline is not selected by mode" "" 64

expect_grep "the P2 launch line execs, so stopping the task reaches the watchdog" '^exec bash <this skill.s dir>/scripts/watchdog\.sh ' "$HARNESS_CC"

echo
printf '%d passed, %d failed (%d total)\n' "$PASS" "$FAIL" "$N"
[ "$FAIL" -eq 0 ] || exit 1
