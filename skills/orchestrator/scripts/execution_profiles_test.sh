#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
file="$root/references/execution-profiles.md"

fail() {
  printf 'FAIL %s\n' "$1" >&2
  exit 1
}

check_bare_token() {
  local cell=$1
  [[ -n "$cell" ]] || fail "each effort row's CC and Pi cells must be a single bare token"
  [[ "$cell" =~ [[:space:],] ]] && fail "each effort row's CC and Pi cells must be a single bare token"
  return 0
}

validate_profile() {
  local profile=$1 line lower index
  local -a lines=() table_rows=()
  local fallback_index=-1

  [[ -f "$profile" ]] || fail "profile is missing"
  mapfile -t lines < "$profile"
  for index in "${!lines[@]}"; do
    lines[$index]=${lines[$index]%$'\r'}
  done

  for index in "${!lines[@]}"; do
    line="${lines[$index]}"
    lower=${line,,}
    if [[ "$lower" == *provider* || "$lower" == *vendor* || "$lower" == *candidate* ]]; then
      fail "profile contains an unsupported field"
    fi
    if [[ "$lower" == *fallback* && "$line" != 'No cross-effort fallback.' ]]; then
      fail "profile contains a contradictory fallback rule"
    fi
    if [[ "$line" == 'No cross-effort fallback.' ]]; then
      fallback_index=$index
    fi
    if [[ "$line" == \|* ]]; then
      table_rows+=("$line")
    fi
  done

  (( ${#table_rows[@]} == 5 )) || fail "table must contain a header, divider, and exactly three effort rows"
  [[ "${lines[0]:-}" == '# Execution profiles' ]] || fail "profile title is invalid"
  [[ -z "${lines[1]:-}" && -z "${lines[7]:-}" ]] || fail "profile spacing is invalid"
  [[ "${lines[2]:-}" == '| effort | use | CC | Pi | Pi thinking |' ]] || fail "header must be exactly effort, use, CC, Pi, Pi thinking"
  [[ "${lines[3]:-}" == '|---|---|---|---|---|' ]] || fail "table divider is invalid"
  [[ "${lines[4]:-}" == '| basic |'* ]] || fail "effort rows must appear in order basic, pro, ultra"
  [[ "${lines[5]:-}" == '| pro |'* ]] || fail "effort rows must appear in order basic, pro, ultra"
  [[ "${lines[6]:-}" == '| ultra |'* ]] || fail "effort rows must appear in order basic, pro, ultra"

  local idx nf cc pi thinking
  for idx in 4 5 6; do
    nf=$(awk -F'|' '{print NF}' <<< "${lines[$idx]}")
    (( nf == 7 )) && [[ "${lines[$idx]}" == *'|' ]] || fail "each effort row must have exactly five columns"
    cc=$(awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/, "", $4); print $4}' <<< "${lines[$idx]}")
    pi=$(awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/, "", $5); print $5}' <<< "${lines[$idx]}")
    check_bare_token "$cc"
    check_bare_token "$pi"
    thinking=$(awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/, "", $6); print $6}' <<< "${lines[$idx]}")
    [[ -n "$thinking" ]] || fail "Pi thinking cell must not be empty"
    [[ "$thinking" =~ ^(off|minimal|low|medium|high|xhigh|max|-)$ ]] || fail "Pi thinking cell must be a supported level or -"
  done

  (( fallback_index >= 0 )) || fail "profile must contain the required no-fallback rule"
  (( fallback_index == ${#lines[@]} - 1 )) || fail "no-fallback rule must be the final line"
}

validate_profile "$file"

printf '%s\n' "passed execution profile gate"
