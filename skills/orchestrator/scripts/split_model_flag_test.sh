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

expect_usage() {
  local label=$1 reason=$2; shift 2
  run "$helper" "$@"
  if [[ $status -ne 64 || -n "$out" || "$err" != *"$reason"* ]]; then
    printf 'FAIL %s: expected exit 64 mentioning %s, got exit %s: %s %s\n' "$label" "$reason" "$status" "$out" "$err" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

positions_hold() {
  local script=$1
  run "$script" --value "gpt-6.2-sol,sonnet,haiku"
  [[ $status -eq 0 && "$out" == '{"ultra":"gpt-6.2-sol","pro":"sonnet","basic":"haiku"}' ]]
}

expect_json "three values map to ultra, pro, basic by position" "gpt-6.2-sol,sonnet,haiku" '{"ultra":"gpt-6.2-sol","pro":"sonnet","basic":"haiku"}'
expect_json "provider/id slots stay as written" "openai-codex/gpt-6.1-terra,pi-claude-agent-sdk/sonnet,pi-claude-agent-sdk/haiku" '{"ultra":"openai-codex/gpt-6.1-terra","pro":"pi-claude-agent-sdk/sonnet","basic":"pi-claude-agent-sdk/haiku"}'
expect_json "a :level suffix stays in its slot" "gpt-6.2-sol:xhigh,gpt-6.1-terra:xhigh,gpt-6-luna:high" '{"ultra":"gpt-6.2-sol:xhigh","pro":"gpt-6.1-terra:xhigh","basic":"gpt-6-luna:high"}'
expect_json "a model id that contains colons stays whole" "ns:model:v2,provider/id:custom:tag,plain" '{"ultra":"ns:model:v2","pro":"provider/id:custom:tag","basic":"plain"}'
expect_json "one value fills all three efforts" "sonnet" '{"ultra":"sonnet","pro":"sonnet","basic":"sonnet"}'
expect_json "one value with a :level suffix fills all three efforts unchanged" "gpt-6.2-sol:xhigh" '{"ultra":"gpt-6.2-sol:xhigh","pro":"gpt-6.2-sol:xhigh","basic":"gpt-6.2-sol:xhigh"}'
expect_json "an empty middle slot is null" "a,,c" '{"ultra":"a","pro":null,"basic":"c"}'
expect_json "an empty first slot is null" ",b,c" '{"ultra":null,"pro":"b","basic":"c"}'
expect_json "an empty last slot is null" "a,b," '{"ultra":"a","pro":"b","basic":null}'
expect_json "two empty slots leave one value" ",b," '{"ultra":null,"pro":"b","basic":null}'
expect_json "slot characters are not trimmed" " a,b ,c" '{"ultra":" a","pro":"b ","basic":"c"}'

expect_refused "two values are refused" "a,b" "got 2"
expect_refused "four values are refused" "a,b,c,d" "got 4"
expect_refused "five values are refused" "a,b,c,d,e" "got 5"
expect_refused "an empty value is refused" "" "no value"
expect_refused "only separators are refused" ",," "no value"
expect_refused "a single separator is refused" "," "no value"

expect_usage "no argument is a usage error" "--value is required"
expect_usage "an unknown flag is a usage error" "unknown argument: --values" --values a
expect_usage "a flag without a value is a usage error" "--value needs a value" --value
expect_usage "a bare argument is a usage error" "unexpected argument: sonnet" sonnet
expect_usage "an extra bare argument is a usage error" "unexpected argument: extra" --value a,b,c extra

if ! positions_hold "$helper"; then
  printf 'FAIL position check rejects the real helper\n' >&2
  exit 1
fi
pass=$((pass + 1))

mutant="$tmp/split_model_flag.js"
cp "$root/split_model_flag.js" "$mutant"
cp "$root/gate_util.js" "$tmp/gate_util.js"
node -e '
const fs = require("fs");
const file = process.argv[1];
const source = fs.readFileSync(file, "utf8");
const swapped = source
  .replace("ultra: orNull(slots[0]),", "ultra: orNull(slots[2]),")
  .replace("basic: orNull(slots[2]),", "basic: orNull(slots[0]),");
if (swapped === source) { process.stderr.write("mutation did not apply\n"); process.exit(2); }
fs.writeFileSync(file, swapped);
' "$mutant"
run "$(native "$mutant")" --value "a,b,c"
if [[ $status -ne 0 ]]; then
  printf 'FAIL the swapped helper no longer runs: exit %s: %s\n' "$status" "$err" >&2
  exit 1
fi
if positions_hold "$(native "$mutant")"; then
  printf 'FAIL control: the position check accepted a helper that swaps ultra and basic\n' >&2
  exit 1
fi
pass=$((pass + 1))

printf 'split_model_flag_test: %s cases passed\n' "$pass"
