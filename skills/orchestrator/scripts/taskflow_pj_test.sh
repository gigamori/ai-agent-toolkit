#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export MSYS2_ARG_CONV_EXCL='*'

if command -v cygpath >/dev/null 2>&1; then
  native() { cygpath -m "$1"; }
else
  native() { printf '%s' "$1"; }
fi

script=$(native "$root/scripts/taskflow_pj.js")
base=$(native "$tmp")
proj=_projects
pass=0

mkroot() {
  mkdir -p "$1/$proj/_state"
}

mkpj() {
  local rootdir=$1 name=$2 rules=$3
  mkdir -p "$rootdir/$proj/$name"
  : > "$rootdir/$proj/$name/index.md"
  if [[ $rules == rules ]]; then
    : > "$rootdir/$proj/$name/rules.md"
  fi
}

entry() {
  local rootdir=$1 name=$2 rules=$3 dir rules_json
  dir="$rootdir/$proj/$name"
  if [[ $rules == rules ]]; then
    rules_json="\"$dir/rules.md\""
  else
    rules_json=null
  fi
  printf '{"name":"%s","dir":"%s","index":"%s/index.md","rules":%s}' "$name" "$dir" "$dir" "$rules_json"
}

run_script() {
  local dir=$1; shift
  set +e
    (cd "$dir" && node "$script" "$@" > "$tmp/out" 2> "$tmp/err")
    status=$?
  set -e
}

same_bytes() {
  printf '%s' "$2" > "$tmp/want"
  [[ -s "$tmp/want" ]] && printf '\n' >> "$tmp/want"
  cmp -s "$1" "$tmp/want"
}

expect_ok() {
  local label=$1 expected=$2; shift 2
  run_script "$tmp" "$@"
  if [[ $status -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s; stderr: %s\n' "$label" "$status" "$(cat "$tmp/err")" >&2
    exit 1
  fi
  if ! same_bytes "$tmp/out" "$expected"; then
    printf 'FAIL %s: stdout differs.\nwanted: %s\ngot:    %s\n' "$label" "$expected" "$(cat "$tmp/out")" >&2
    exit 1
  fi
  if [[ -s "$tmp/err" ]]; then
    printf 'FAIL %s: a success prints nothing on stderr: %s\n' "$label" "$(cat "$tmp/err")" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_refused() {
  local label=$1 expected=$2; shift 2
  run_script "$tmp" "$@"
  if [[ $status -ne 1 ]]; then
    printf 'FAIL %s: expected exit 1, got %s; stdout: %s; stderr: %s\n' "$label" "$status" "$(cat "$tmp/out")" "$(cat "$tmp/err")" >&2
    exit 1
  fi
  if [[ -s "$tmp/out" ]]; then
    printf 'FAIL %s: a refusal prints nothing on stdout: %s\n' "$label" "$(cat "$tmp/out")" >&2
    exit 1
  fi
  if ! same_bytes "$tmp/err" "$expected"; then
    printf 'FAIL %s: stderr differs.\nwanted: %s\ngot:    %s\n' "$label" "$expected" "$(cat "$tmp/err")" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_usage() {
  local label=$1; shift
  run_script "$tmp" "$@"
  if [[ $status -ne 2 ]]; then
    printf 'FAIL %s: expected exit 2, got %s; stdout: %s; stderr: %s\n' "$label" "$status" "$(cat "$tmp/out")" "$(cat "$tmp/err")" >&2
    exit 1
  fi
  if [[ -s "$tmp/out" ]]; then
    printf 'FAIL %s: a usage error prints nothing on stdout: %s\n' "$label" "$(cat "$tmp/out")" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

assert_no_state_above() {
  local d=$1 parent
  while true; do
    if [[ -d "$d/$proj/_state" ]]; then
      printf 'FAIL no-root cases need a temporary base with no taskflow state directory in any ancestor: found under %s\n' "$d" >&2
      exit 1
    fi
    parent=$(dirname "$d")
    [[ "$parent" == "$d" ]] && break
    d=$parent
  done
}

r1="$base/r1"
mkroot "$r1"
mkpj "$r1" pa rules
mkdir -p "$r1/$proj/a/b"
: > "$r1/$proj/a/b/index.md"

expect_ok "root is the workspace itself" "$(entry "$r1" pa rules)" --ws "$r1" pa

expect_refused "a name with a slash is invalid even when that path holds an index.md" "taskflow_pj: invalid-name a/b" --ws "$r1" a/b

assert_no_state_above "$base"
mkdir -p "$base/noroot/sub"
expect_refused "no ancestor holding the state directory is no-root" "taskflow_pj: no-root pa" --ws "$base/noroot/sub" pa

expect_usage "a missing --ws is a usage error" pa

sid=0123456789ab
other_sid=ffffffffffff

sha_of() {
  printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

mkfile() {
  mkdir -p "$(dirname "$1")"
  cat > "$1"
}

mkhead() {
  mkdir -p "$(dirname "$1")"
  {
    printf '%s\n' '---' 'priority: HIGH' 'created: 2026-11-01' 'updated: 2026-11-01' '---' '' '# Task' '' '## Next Steps' '' '- do it' ''
    cat
  } > "$1"
}

mklinked() {
  local path=$1; shift
  {
    printf '%s\n' '<!-- @log:begin -->'
    if [[ $# -gt 0 ]]; then printf '%s\n' "$@"; fi
    printf '%s\n' '<!-- @log:end -->'
  } | mkhead "$path"
}

newpj() {
  mkpj "$1" "$2" norules
  mkdir -p "$1/$proj/$2/tasks/0_todo" "$1/$proj/$2/tasks/1_in_progress" "$1/$proj/$2/tasks/2_done"
}

task_at() {
  printf '%s/%s/%s/tasks/%s/%s' "$1" "$proj" "$2" "$3" "$4"
}

want_next() {
  printf '{"name":"%s","task":"%s","linked_at":"%s","sha256":"%s","items":%s}' "$1" "$2" "$3" "$4" "$5"
}

body_simple=$'\n- do it\n\n'
sha_simple=$(sha_of "$body_simple")
items_simple='["do it"]'

want_simple() {
  want_next "$1" "$2" "$3" "$sha_simple" "$items_simple"
}

r4="$base/r4"
mkroot "$r4"

newpj "$r4" l1
f=$(task_at "$r4" l1 1_in_progress 2026-11-10_one.md)
mklinked "$f" "- 2026-11-10T10:00:00+09:00 [s:$sid]: second" "- 2026-11-10T09:00:00+09:00 [s:$sid]: first" "- 2026-11-10T12:00:00+09:00 [s:$other_sid]: other session" "- 2026-11-10T13:00:00+09:00: started"
expect_ok "next-steps: a single linked task is returned with the newest of its link times; other sessions and untagged lines are ignored" "$(want_simple l1 "$f" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" l1

newpj "$r4" l2
fa=$(task_at "$r4" l2 1_in_progress 2026-11-10_old.md)
fb=$(task_at "$r4" l2 1_in_progress 2026-11-10_new.md)
mklinked "$fa" "- 2026-11-10T10:00:00+09:00 [s:$sid]: offset form"
mklinked "$fb" "- 2026-11-10T02:00:00Z [s:$sid]: utc form"
expect_ok "next-steps: of two linked tasks the later instant wins although it sorts earlier as text" "$(want_simple l2 "$fb" 2026-11-10T02:00:00Z)" --ws "$r4" --next-steps "$sid" l2

body_shape=$'\nIntro text before the first item is not used.\n\n- (effort: pro) first\n  continuation line\n    - nested bullet\n- second\n\n### Sub heading\ndetail\n1. numbered one\n2) numbered two\n* star item\n+ plus item\n\n'
sha_shape=$(sha_of "$body_shape")
items_shape='["(effort: pro) first\n  continuation line\n    - nested bullet","second\n\n### Sub heading\ndetail","numbered one","numbered two","star item","plus item"]'

newpj "$r4" l4
f=$(task_at "$r4" l4 1_in_progress 2026-11-10_shape.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# Shape

## Goal

before the section

## Next Steps

Intro text before the first item is not used.

- (effort: pro) first
  continuation line
    - nested bullet
- second

### Sub heading
detail
1. numbered one
2) numbered two
* star item
+ plus item

<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: linked
<!-- @log:end -->
EOF
expect_ok "next-steps: top-level items of every marker kind, indented lines and a sub-heading as continuations, text before the first item unused, the section ending at the log marker" "$(want_next l4 "$f" 2026-11-10T10:00:00+09:00 "$sha_shape" "$items_shape")" --ws "$r4" --next-steps "$sid" l4

newpj "$r4" nl
mklinked "$(task_at "$r4" nl 1_in_progress 2026-11-10_none.md)"
expect_refused "next-steps: a project whose tasks carry no link line for the session is no-linked-task" "taskflow_pj: no-linked-task nl" --ws "$r4" --next-steps "$sid" nl

newpj "$r4" nd
mklinked "$(task_at "$r4" nd 1_in_progress 2026-11-10_old.md)" "- 2026-11-10T09:00:00+09:00 [s:$sid]: older"
fdone=$(task_at "$r4" nd 2_done 2026-11-10_done.md)
mklinked "$fdone" "- 2026-11-10T11:00:00+09:00 [s:$sid]: newer"
expect_refused "next-steps: a newest link in 2_done stops the run although an older link sits in 1_in_progress" "taskflow_pj: linked-task-not-in-progress nd"$'\n'"  $fdone is in 2_done" --ws "$r4" --next-steps "$sid" nd

newpj "$r4" nx
fa=$(task_at "$r4" nx 1_in_progress 2026-11-10_a.md)
fb=$(task_at "$r4" nx 1_in_progress 2026-11-10_b.md)
mklinked "$fa" "- 2026-11-10T10:00:00+09:00 [s:$sid]: offset form"
mklinked "$fb" "- 2026-11-10T01:00:00Z [s:$sid]: utc form of the same instant"
mklinked "$(task_at "$r4" nx 1_in_progress 2026-11-10_c.md)" "- 2026-11-10T00:00:00Z [s:$sid]: earlier"
expect_refused "next-steps: tasks whose newest links are the same instant are tied, and only the tied ones are listed" "taskflow_pj: tied-linked-tasks nx"$'\n'"  $fa"$'\n'"  $fb" --ws "$r4" --next-steps "$sid" nx

newpj "$r4" ne
f=$(task_at "$r4" ne 1_in_progress 2026-11-10_noitems.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# No items

## Next Steps

Nothing is planned.

<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: linked
<!-- @log:end -->
EOF
expect_refused "next-steps: a Next Steps section with no list item is empty-next-steps" "taskflow_pj: empty-next-steps ne" --ws "$r4" --next-steps "$sid" ne

newpj "$r4" sx
f=$(task_at "$r4" sx 1_in_progress 2026-11-10_later.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# Later section

## Next Steps

- first step

## Notes

- not a step

<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: linked
<!-- @log:end -->
EOF
expect_ok "next-steps: a list item in a later level-two section is not a step: the section ends at the next level-two heading" "$(want_next sx "$f" 2026-11-10T10:00:00+09:00 "$(sha_of $'\n- first step\n\n')" '["first step"]')" --ws "$r4" --next-steps "$sid" sx


expect_usage "next-steps: a sid with letters outside a to f is a usage error" --ws "$r4" --next-steps xyzxyzxyzxyz l1

r5="$base/r5"
mkroot "$r5"
newpj "$r5" sy
fl=$(task_at "$r5" sy 1_in_progress 2026-11-12_linked.md)
mklinked "$fl" "- 2026-11-12T10:00:00+09:00 [s:$sid]: linked"
ft=$(task_at "$r5" sy 0_todo 2026-11-12_todo.md)
mklinked "$ft" "- 2026-11-12T10:00:00+09:00 [s:$other_sid]: linked"

linked_json() {
  MO_SCRIPT=$script MO_WS=$1 MO_SID=$2 MO_NAME=$3 node - <<'NODE'
const { linkedTask } = require(process.env.MO_SCRIPT);
process.stdout.write(JSON.stringify(linkedTask(process.env.MO_WS, process.env.MO_SID, process.env.MO_NAME)));
NODE
}

expect_linked() {
  local label=$1 expected=$2; shift 2
  local got
  got=$(linked_json "$@")
  if [[ "$got" != "$expected" ]]; then
    printf 'FAIL %s.\nwanted: %s\ngot:    %s\n' "$label" "$expected" "$got" >&2
    exit 1
  fi
  pass=$((pass + 1))
}

expect_linked "linkedTask returns what --next-steps prints for the linked task" "{\"found\":$(want_simple sy "$fl" 2026-11-12T10:00:00+09:00)}" "$r5" "$sid" sy
expect_linked "linkedTask names no-linked-task for a sid no task holds" '{"refusal":["taskflow_pj: no-linked-task sy"]}' "$r5" aaaaaaaaaaaa sy
expect_linked "linkedTask names the folder of a linked task that is not in progress" "{\"refusal\":[\"taskflow_pj: linked-task-not-in-progress sy\",\"  $ft is in 0_todo\"]}" "$r5" "$other_sid" sy
expect_linked "linkedTask refuses an unknown project the way the name check does" '{"refusal":["taskflow_pj: no-project nope"]}' "$r5" "$sid" nope
expect_linked "linkedTask refuses a sid that is not 12 hex digits" '{"refusal":["taskflow_pj: <sid> must be 12 lowercase hex digits"]}' "$r5" XYZ sy

printf 'taskflow_pj_test: %s cases passed\n' "$pass"
