#!/usr/bin/env bash

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
REAL_STATE_DIR="$REPO_ROOT/_projects/_state"
REAL_STATE_BEFORE=$(ls -1 "$REAL_STATE_DIR" 2>/dev/null | wc -l)
HOOK="$REPO_ROOT/plugins/taskflow/hooks/session_init.py"

TMP="$(mktemp -d)" || { echo "ABORT: mktemp -d failed" >&2; exit 2; }
[ -n "$TMP" ] && [ -d "$TMP" ] || { echo "ABORT: mktemp -d yielded no usable dir ('$TMP')" >&2; exit 2; }
cd "$TMP" || { echo "ABORT: cd '$TMP' failed" >&2; rm -rf "$TMP"; exit 2; }

case "$TMP" in
  "$REPO_ROOT"|"$REPO_ROOT"/*)
    echo "ABORT: temp workspace $TMP is INSIDE the repo tree ($REPO_ROOT);" \
         "the hooks' ancestor walk would resolve into the real _projects/_state." >&2
    cd /; rm -rf "$TMP"; exit 2 ;;
esac
d="$TMP"
while :; do
  if [ -d "$d/_projects/_state" ]; then
    echo "ABORT: ancestor $d of temp workspace holds _projects/_state;" \
         "the hooks' ancestor walk would reach it." >&2
    cd /; rm -rf "$TMP"; exit 2
  fi
  p="$(dirname "$d")"; [ "$p" = "$d" ] && break; d="$p"
done

STATE_DIR="$TMP/_projects/_state"
mkdir -p "$STATE_DIR"
SID="pjwindow0-0000-4000-8000-000000000000"
STATE_FILE="$STATE_DIR/$SID.json"
HOOK_STATUS_FILE="$TMP/hook_exit_status"
STATE_SEED='{"project":"","rules_loaded":false,"indexed_project":"","guidelines_loaded":false,"origin":"cc"}'

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
cleanup() {
  cd "$REPO_ROOT"
  rm -rf "$TMP"
  LEAKED=""
  for f in "$REAL_STATE_DIR/$SID".*; do
    [ -e "$f" ] && LEAKED="$LEAKED $(basename "$f")"
  done
  if [ -z "$LEAKED" ]; then
    pass "real _projects/_state/ carries no $SID artifact (queried at full 36-char width)"
  else
    fail "synthetic session leaked into the real state dir:$LEAKED"
  fi
  REAL_STATE_AFTER=$(ls -1 "$REAL_STATE_DIR" 2>/dev/null | wc -l)
  if [ "$REAL_STATE_BEFORE" = "$REAL_STATE_AFTER" ]; then
    pass "real _projects/_state/ file count unchanged ($REAL_STATE_BEFORE -> $REAL_STATE_AFTER)"
  else
    fail "real _projects/_state/ file count CHANGED ($REAL_STATE_BEFORE -> $REAL_STATE_AFTER)"
  fi
  echo ""
  if [ "$FAIL" -eq 0 ]; then echo "All $PASS tests passed."; else echo "$FAIL failed, $PASS passed."; fi
  [ "$FAIL" -eq 0 ] || exit 1
}
trap cleanup EXIT

echo "=== Test: pj:/norouter parse window and charset ==="
  echo ""

run_hook() {
  local prompt="$1"
  local payload
  payload=$(uv run --no-project python -c "
import json, sys
print(json.dumps({'session_id': '$SID', 'prompt': sys.argv[1], 'transcript_path': ''}))
" "$prompt")
mkdir -p "$STATE_DIR"
  echo "$STATE_SEED" > "$STATE_FILE"
  echo "$payload" | uv run --no-project python "$HOOK" 2>/dev/null
  echo "$?" > "$HOOK_STATUS_FILE"
  return 0
}

extract_project() {
  local output="$1"
  echo "$output" | uv run --no-project python -c "
import sys, json, re
data = sys.stdin.read().strip()
if not data:
    print('')
    sys.exit(0)
try:
    obj = json.loads(data)
    ctx = obj.get('hookSpecificOutput', {}).get('additionalContext', '')
    m = re.search(r'current_project=(\S*)', ctx)
    print(m.group(1) if m else '')
except Exception:
    print('')
"
}

is_empty_output() {
  local output="$1"
  [ -z "$(echo "$output" | tr -d '[:space:]')" ] && return 0 || return 1
}

echo "[Case 1] pj: beyond 500-char window — should NOT be recognized"

FILLER=$(uv run --no-project python -c "print('x' * 500)")
PROMPT_WINDOW_OUT="${FILLER} pj:window-out-project do something"

OUT=$(run_hook "$PROMPT_WINDOW_OUT")
PROJECT=$(extract_project "$OUT")

if [ -n "$(echo "$OUT" | tr -d '[:space:]')" ]; then
  pass "Case 1: positive marker — the hook produced output, so the empty project is a parse verdict, not a skipped hook"
else
  fail "Case 1: hook produced NO output; the empty-project assertion above is vacuous"
fi
if grep -q '"indexed_project"' "$STATE_FILE"; then
  pass "Case 1: positive marker — the hook rewrote the sandbox state json"
else
  fail "Case 1: sandbox state json not rewritten by the hook: $(cat "$STATE_FILE")"
fi

if [ -z "$PROJECT" ] || [ "$PROJECT" = '""' ] || [ "$PROJECT" = "" ]; then
  pass "Case 1: pj: beyond window not recognized (project='$PROJECT')"
else
  fail "Case 1: pj: beyond window was recognized as project='$PROJECT'"
fi

  echo ""
echo "[Case 2] pj:foo. — trailing dot should be excluded from project name"

PROMPT_TRAILING_DOT="pj:foo. please do something"
OUT=$(run_hook "$PROMPT_TRAILING_DOT")
PROJECT=$(extract_project "$OUT")

if [ "$PROJECT" = "foo" ]; then
  pass "Case 2: trailing dot excluded, project='foo'"
elif [ "$PROJECT" = "foo." ]; then
  fail "Case 2: trailing dot was included in project name (got 'foo.')"
else
  if echo "$PROJECT" | grep -q "^foo$"; then
  pass "Case 2: trailing dot excluded, project='foo'"
else
    fail "Case 2: unexpected project value='$PROJECT'"
fi
fi

  echo ""
echo "[Case 3] norouter beyond 500-char window — should NOT trigger bypass"

FILLER=$(uv run --no-project python -c "print('x' * 500)")
PROMPT_NOROUTER_OUT="pj:testproject ${FILLER} norouter"

OUT=$(run_hook "$PROMPT_NOROUTER_OUT")

if is_empty_output "$OUT"; then
  fail "Case 3: norouter beyond window triggered bypass (empty output)"
else
  pass "Case 3: norouter beyond window ignored, injection occurred"
fi

  echo ""
check_recognized_project() {
  local label="$1" prompt="$2" want="$3"
  local out project
  out=$(run_hook "$prompt")
  project=$(extract_project "$out")
  [ "$project" = '""' ] && project=""

  if [ -n "$(echo "$out" | tr -d '[:space:]')" ]; then
    pass "$label: positive marker — the hook produced output, so the project verdict is not a skipped hook"
  else
    fail "$label: hook produced NO output (bypass or crash); expected an injection with project='$want'"
  fi
  if [ "$(cat "$STATE_FILE")" != "$STATE_SEED" ]; then
    pass "$label: positive marker — the sandbox state json differs from its seed, so the hook ran and rewrote it"
  else
    fail "$label: sandbox state json still equals its seed, so the hook did not rewrite it: $(cat "$STATE_FILE")"
  fi
  if [ "$project" = "$want" ]; then
    pass "$label: project='$project' as expected, no bypass"
  else
    fail "$label: expected project='$want' without bypass, got project='$project'"
  fi
}

check_bypassed() {
  local label="$1" prompt="$2"
  local out status
  out=$(run_hook "$prompt")
  status=$(cat "$HOOK_STATUS_FILE" 2>/dev/null)

  if is_empty_output "$out"; then
    pass "$label: norouter recognized, hook stdout is empty"
  else
    fail "$label: norouter was not recognized, hook injected output"
  fi
  if [ "$status" = "0" ]; then
    pass "$label: hook exit status is 0"
  else
    fail "$label: hook exit status is '$status', expected 0"
  fi
}

echo "[Case 4] pj:foo inside a single-backtick span — not recognized"
check_recognized_project "Case 4: inline span around pj:foo" $'`see pj:foo here` x' ""
echo ""

echo "[Case 5] pj:foo inside a bare triple-backtick fence — not recognized"
check_recognized_project "Case 5: bare fence around pj:foo, text after" $'```\npj:foo\n```\nhi' ""
echo ""

echo "[Case 6] pj:foo inside a double-backtick span holding a single backtick — not recognized"
check_recognized_project "Case 6: double-backtick span with inner backtick around pj:foo" $'``a ` pj:foo``' ""
echo ""

echo "[Case 7] pj:foo inside a single-backtick span that crosses a newline — not recognized"
check_recognized_project "Case 7: newline-crossing inline span around pj:foo" $'`a\npj:foo`' ""
echo ""

echo "[Case 8] pj:foo inside a fence with an info string — not recognized"
check_recognized_project "Case 8: fence with info string around pj:foo" $'```python\npj:foo\n```' ""
echo ""

echo "[Case 9] pj:foo on the line right after a closed fence — recognized"
check_recognized_project "Case 9: pj:foo after a closed fence" $'```\ncode\n```\npj:foo' "foo"
echo ""

echo "[Case 10] pj:a inside a span then pj:b outside it — b wins"
check_recognized_project "Case 10: span with pj:a, then pj:b" $'`see pj:a here` pj:b' "b"
echo ""

echo "[Case 11] lone backtick in a word before pj:foo — recognized"
check_recognized_project "Case 11: lone backtick, then pj:foo" $'it`s pj:foo' "foo"
echo ""

echo "[Case 12] pj:foo after an unclosed fence — recognized"
check_recognized_project "Case 12: unclosed fence, then pj:foo" $'```\npj:foo\nrest' "foo"
echo ""

echo "[Case 13] pj:foo glued to a closing backtick — not recognized"
check_recognized_project "Case 13: pj:foo glued to a closed span" $'`a`pj:foo' ""
echo ""

echo "[Case 14] span opened inside the window and closed beyond it — pj:foo masked"
PAD10=$(uv run --no-project python -c "print('x' * 10)")
PAD600=$(uv run --no-project python -c "print('x' * 600)")
PROMPT_SPAN_PAST_WINDOW="${PAD10}"'` pj:foo '"${PAD600}"'`'
check_recognized_project "Case 14: span closing beyond the window around pj:foo" "$PROMPT_SPAN_PAST_WINDOW" ""
echo ""

echo "[Case 15] equal-length fence run inside fence content, pj:x after it — recognized"
check_recognized_project "Case 15: fence content holds an equal-length run, then pj:x" $'```\na ``` b pj:x\n```' "x"
echo ""

echo "[Case 16] lone backtick pairing with a later span — pj:foo masked"
check_recognized_project "Case 16: lone backtick pairs with a later span around pj:foo" $'it`s pj:foo and `x`' ""
echo ""

echo "[Case 17] norouter inside a span after pj:p — no bypass"
check_recognized_project "Case 17: pj:p, then norouter inside a span" $'pj:p `x norouter y`' "p"
echo ""

echo "[Case 18] norouter outside a span after pj:p — bypass"
check_bypassed "Case 18: pj:p, a span, then norouter outside it" $'pj:p `x` norouter y'
echo ""

echo "=== Done ==="
