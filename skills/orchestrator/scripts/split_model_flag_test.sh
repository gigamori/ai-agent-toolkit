#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass=0

native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

helper=$(native "$root/split_model_flag.js")

run() {
  local script=$1; shift
  set +e
  out=$(node "$script" "$@" 2>"$tmp/err")
  status=$?
  set -e
  err=$(cat "$tmp/err")
}

expect_json() {
  local label=$1 value=$2 expected=$3
  run "$helper" --value "$value"
  if [[ $status -ne 0 || "$out" != "$expected" || -n "$err" ]]; then
    printf 'FAIL %s: expected %s, got exit %s: %s %s\n' "$label" "$expected" "$status" "$out" "$err" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_refused() {
  local label=$1 value=$2 reason=$3
  run "$helper" --value "$value"
  if [[ $status -ne 1 || -n "$out" || "$err" != *"$reason"* ]]; then
    printf 'FAIL %s: expected exit 1 mentioning %s, got exit %s: %s %s\n' "$label" "$reason" "$status" "$out" "$err" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_json "three values map to ultra, pro, basic by position" "gpt-6.2-sol,sonnet,haiku" '{"ultra":"gpt-6.2-sol","pro":"sonnet","basic":"haiku"}'
expect_json "a :level suffix stays in its slot" "gpt-6.2-sol:xhigh,gpt-6.1-terra:xhigh,gpt-6-luna:high" '{"ultra":"gpt-6.2-sol:xhigh","pro":"gpt-6.1-terra:xhigh","basic":"gpt-6-luna:high"}'
expect_json "one value fills all three efforts" "sonnet" '{"ultra":"sonnet","pro":"sonnet","basic":"sonnet"}'
expect_json "an empty middle slot is null" "a,,c" '{"ultra":"a","pro":null,"basic":"c"}'

expect_refused "two values are refused" "a,b" "got 2"
expect_refused "an empty value is refused" "" "no value"

printf 'split_model_flag_test: %s cases passed\n' "$pass"
