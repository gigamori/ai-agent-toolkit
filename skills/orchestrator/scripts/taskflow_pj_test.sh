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

expect_ok_in() {
  local label=$1 dir=$2 expected=$3; shift 3
  run_script "$dir" "$@"
  if [[ $status -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s; stderr: %s\n' "$label" "$status" "$(cat "$tmp/err")" >&2
    exit 1
  fi
  if ! same_bytes "$tmp/out" "$expected"; then
    printf 'FAIL %s: stdout differs.\nwanted: %s\ngot:    %s\n' "$label" "$expected" "$(cat "$tmp/out")" >&2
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
mkdir -p "$r1/sub/deep"
mkpj "$r1" pa rules
mkpj "$r1" pb rules
mkpj "$r1" pc norules
mkpj "$r1" "日本語-pj" rules
mkpj "$r1" "a b" rules
mkpj "$r1" "a.b" rules
mkpj "$r1" none rules
mkdir -p "$r1/$proj/a/b"
: > "$r1/$proj/a/b/index.md"
: > "$r1/index.md"
mkdir -p "$r1/$proj/nofile"
mkdir -p "$r1/$proj/idxdir/index.md"

expect_ok "root is the workspace itself" "$(entry "$r1" pa rules)" --ws "$r1" pa
expect_ok "root is an ancestor of the workspace" "$(entry "$r1" pa rules)" --ws "$r1/sub/deep" pa
expect_ok "an index.md without rules.md gives rules null" "$(entry "$r1" pc norules)" --ws "$r1" pc
expect_ok "several names print one line each in argument order" "$(entry "$r1" pb rules)"$'\n'"$(entry "$r1" pc norules)"$'\n'"$(entry "$r1" pa rules)" --ws "$r1" pb pc pa
expect_ok "a name with Japanese letters is a valid name" "$(entry "$r1" "日本語-pj" rules)" --ws "$r1" "日本語-pj"
expect_ok "a workspace path that does not exist is walked lexically to its root" "$(entry "$r1" pa rules)" --ws "$r1/sub/missing/deeper" pa
expect_ok "dot-dot segments in the workspace are collapsed before the walk" "$(entry "$r1" pa rules)" --ws "$r1/sub/deep/../../sub" pa
expect_ok_in "a relative workspace resolves against the working directory" "$r1" "$(entry "$r1" pa rules)" --ws sub/deep pa

r2="$base/r2"
mkroot "$r2"
mkpj "$r2" pa rules
mkdir -p "$r2/a/b" "$r2/f" "$r2/a/$proj/pa"
: > "$r2/a/$proj/_state"
: > "$r2/a/$proj/pa/index.md"
: > "$r2/f/_projects"
expect_ok "a regular file named _state does not make a root; the real root above does" "$(entry "$r2" pa rules)" --ws "$r2/a/b" pa
expect_ok "a regular file named _projects does not make a root and does not abort the walk" "$(entry "$r2" pa rules)" --ws "$r2/f" pa

r3="$base/r3"
mkroot "$r3"
mkroot "$r3/inner"
mkdir -p "$r3/inner/x"
mkpj "$r3" pa rules
mkpj "$r3/inner" pa norules
expect_ok "the nearest root wins over an outer one" "$(entry "$r3/inner" pa norules)" --ws "$r3/inner/x" pa

expect_refused "a name with a slash is invalid even when that path holds an index.md" "taskflow_pj: invalid-name a/b" --ws "$r1" a/b
expect_refused "dot-dot is an invalid name even when it would reach an index.md" "taskflow_pj: invalid-name .." --ws "$r1" ..
expect_refused "a name with a space is invalid even when that project exists" "taskflow_pj: invalid-name a b" --ws "$r1" "a b"
expect_refused "a name with a dot is invalid even when that project exists" "taskflow_pj: invalid-name a.b" --ws "$r1" a.b
expect_refused "an empty name is invalid" "taskflow_pj: invalid-name " --ws "$r1" ""
expect_refused "none is reserved, so it is invalid even though it matches the character class and that project exists" "taskflow_pj: invalid-name none" --ws "$r1" none
expect_refused "a project directory without index.md is no-project" "taskflow_pj: no-project nofile" --ws "$r1" nofile
expect_refused "an index.md that is a directory is no-project" "taskflow_pj: no-project idxdir" --ws "$r1" idxdir
expect_refused "a missing project directory is no-project" "taskflow_pj: no-project nosuch" --ws "$r1" nosuch
expect_refused "every name is checked and a failing run prints no success line" "taskflow_pj: invalid-name bad/name"$'\n'"taskflow_pj: no-project nosuch" --ws "$r1" bad/name pa nosuch

assert_no_state_above "$base"
mkdir -p "$base/noroot/sub"
expect_refused "no ancestor holding the state directory is no-root" "taskflow_pj: no-root pa" --ws "$base/noroot/sub" pa
expect_refused "no-root is reported for every name" "taskflow_pj: no-root pa"$'\n'"taskflow_pj: no-root pb" --ws "$base/noroot/sub" pa pb

expect_usage "no arguments is a usage error"
expect_usage "a missing --ws is a usage error" pa
expect_usage "a --ws without a value is a usage error" --ws
expect_usage "an empty --ws value is a usage error" --ws "" pa
expect_usage "a --ws with no names is a usage error" --ws "$r1"
expect_usage "a repeated --ws is a usage error" --ws "$r1" --ws "$r1" pa

sid=0123456789ab
other_sid=ffffffffffff
runs_rel=tmp/runs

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
  printf '{"name":"%s","task":"%s","linked_at":"%s","sha256":"%s","items":%s,"prior_runs":%s}' "$1" "$2" "$3" "$4" "$5" "$6"
}

crlf_of() {
  local line
  while IFS= read -r line || [[ -n $line ]]; do
    printf '%s\r\n' "$line"
  done < "$1"
}

body_simple=$'\n- do it\n\n'
sha_simple=$(sha_of "$body_simple")
items_simple='["do it"]'

want_simple() {
  want_next "$1" "$2" "$3" "$sha_simple" "$items_simple" "${4:-[]}"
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

newpj "$r4" l3
fa=$(task_at "$r4" l3 1_in_progress 2026-11-10_mine.md)
fb=$(task_at "$r4" l3 1_in_progress 2026-11-10_other.md)
mklinked "$fa" "- 2026-11-10T10:00:00+09:00 [s:$sid]: mine"
mklinked "$fb" "- 2026-11-10T12:00:00+09:00 [s:$other_sid]: other session" "- 2026-11-10T13:00:00+09:00: started"
expect_ok "next-steps: newer lines of another session and untagged transition lines do not link a task" "$(want_simple l3 "$fa" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" l3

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
expect_ok "next-steps: top-level items of every marker kind, indented lines and a sub-heading as continuations, text before the first item unused, the section ending at the log marker" "$(want_next l4 "$f" 2026-11-10T10:00:00+09:00 "$sha_shape" "$items_shape" '[]')" --ws "$r4" --next-steps "$sid" l4

newpj "$r4" l6
f6=$(task_at "$r4" l6 1_in_progress 2026-11-10_shape.md)
mkdir -p "$(dirname "$f6")"
crlf_of "$f" > "$f6"
expect_ok "next-steps: a CRLF task file gives the same items and sha256 as the same text with LF" "$(want_next l6 "$f6" 2026-11-10T10:00:00+09:00 "$sha_shape" "$items_shape" '[]')" --ws "$r4" --next-steps "$sid" l6

newpj "$r4" l5
f=$(task_at "$r4" l5 1_in_progress 2026-11-10_heading.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# Heading

##  Next Steps
- x
<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: linked
<!-- @log:end -->
EOF
expect_ok "next-steps: the section heading may carry extra spaces after the hashes and an item may follow it directly" "$(want_next l5 "$f" 2026-11-10T10:00:00+09:00 "$(sha_of $'\n- x\n')" '["x"]' '[]')" --ws "$r4" --next-steps "$sid" l5

newpj "$r4" rg1
f=$(task_at "$r4" rg1 1_in_progress 2026-11-10_outside.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# Outside

## Next Steps

- do it

## Context

- 2026-11-10T10:00:00+09:00 [s:$sid]: a tagged line in the body

<!-- @log:begin -->
- 2026-11-10T09:00:00+09:00 [s:$other_sid]: another session
<!-- @log:end -->
- 2026-11-10T11:00:00+09:00 [s:$sid]: a tagged line after the log
EOF
expect_refused "next-steps: tagged lines outside the log region do not link a task" "taskflow_pj: no-linked-task rg1" --ws "$r4" --next-steps "$sid" rg1

newpj "$r4" rg2
f=$(task_at "$r4" rg2 1_in_progress 2026-11-10_notes.md)
mkhead "$f" <<EOF
<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: before the marker
<!-- @notes:begin -->
- 2026-11-12T10:00:00+09:00 [s:$sid]: after the marker
<!-- @notes:end -->
EOF
expect_ok "next-steps: a log region without an end marker is closed by the notes marker" "$(want_simple rg2 "$f" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" rg2

newpj "$r4" rg3
f=$(task_at "$r4" rg3 1_in_progress 2026-11-10_spaced.md)
mkhead "$f" <<EOF
<!--  @log:begin  -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: spaced markers
<!--@log:end-->
EOF
expect_ok "next-steps: log markers may carry or lack spaces inside the comment" "$(want_simple rg3 "$f" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" rg3

newpj "$r4" rg4
f=$(task_at "$r4" rg4 1_in_progress 2026-11-10_open.md)
mkhead "$f" <<EOF
<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: no end marker
EOF
expect_ok "next-steps: a log region without an end marker runs to the end of the file" "$(want_simple rg4 "$f" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" rg4

newpj "$r4" q1
f=$(task_at "$r4" q1 1_in_progress 2026-11-10_quoted-end.md)
mklinked "$f" "- 2026-11-10T10:00:00+09:00 [s:$sid]: said <!-- @log:end --> inline" "- 2026-11-10T11:00:00+09:00 [s:$sid]: later entry"
expect_ok "next-steps: an end marker quoted inside a log entry does not close the region, so a later entry still links" "$(want_simple q1 "$f" 2026-11-10T11:00:00+09:00)" --ws "$r4" --next-steps "$sid" q1

newpj "$r4" q2
f=$(task_at "$r4" q2 1_in_progress 2026-11-10_quoted-begin.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# Quoted begin

## Next Steps

- do it

## Context

The region opens at <!-- @log:begin --> in this sentence.
- 2026-11-10T10:00:00+09:00 [s:$sid]: a tagged line in the body

  <!-- @log:begin -->
- 2026-11-10T10:30:00+09:00 [s:$sid]: after an indented marker

<!-- @log:begin -->
- 2026-11-10T09:00:00+09:00 [s:$other_sid]: another session
<!-- @log:end -->
EOF
expect_refused "next-steps: a begin marker quoted in a sentence or indented is not a marker, so tagged lines before the real block do not link" "taskflow_pj: no-linked-task q2" --ws "$r4" --next-steps "$sid" q2

newpj "$r4" q3
f=$(task_at "$r4" q3 1_in_progress 2026-11-10_two-blocks.md)
mkhead "$f" <<EOF
<!-- @log:begin -->
- 2026-11-10T09:00:00+09:00 [s:$other_sid]: another session
<!-- @log:end -->

<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: second block
<!-- @log:end -->
EOF
expect_ok "next-steps: with two begin..end pairs every pair is read, so an entry in the second one links" "$(want_simple q3 "$f" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" q3

newpj "$r4" q4
f=$(task_at "$r4" q4 1_in_progress 2026-11-10_quoted-in-steps.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# Quoted in steps

## Next Steps

- do it
<!-- @log:begin --> is the begin marker
- then this

<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: linked
<!-- @log:end -->
EOF
expect_ok "next-steps: a line that only starts with the begin marker text does not end the Next Steps section" "$(want_next q4 "$f" 2026-11-10T10:00:00+09:00 "$(sha_of $'\n- do it\n<!-- @log:begin --> is the begin marker\n- then this\n\n')" '["do it\n<!-- @log:begin --> is the begin marker","then this"]' '[]')" --ws "$r4" --next-steps "$sid" q4

r5="$base/r5"
mkroot "$r5"
newpj "$r5" pr
f=$(task_at "$r5" pr 1_in_progress 2026-11-10_pr.md)
mklinked "$f" "- 2026-11-10T10:00:00+09:00 [s:$sid]: linked"
runs="$r5/$runs_rel"
mkdir -p "$runs/2026-11-03_gamma" "$runs/2026-11-02_beta" "$runs/2026-11-01_alpha" "$runs/2026-11-04_delta" "$runs/2026-11-05_eps" "$runs/2026-11-06_zeta" "$runs/2026-11-07_eta"
backslashed=${f//\//\\}
printf '%s\n' 'prose' "- taskflow-task: pr; file: $f; section: Next Steps; items: 1; sha256: $sha_simple" > "$runs/2026-11-01_alpha/index.md"
printf '%s\n' "taskflow-task: pr; file: $f; section: Next Steps; items: 1; sha256: $sha_simple" > "$runs/2026-11-02_beta/index.md"
printf '%s\n' "taskflow-task: pr; file: ${backslashed^^}; section: Next Steps; items: 1; sha256: $sha_simple" > "$runs/2026-11-03_gamma/index.md"
printf '%s\n' "taskflow-task: pr; file: $f; section: Next Steps; items: 1; sha256: $(sha_of different)" > "$runs/2026-11-04_delta/index.md"
printf '%s\n' "taskflow-task: pr; file: $r5/other.md; section: Next Steps; items: 1; sha256: $sha_simple" > "$runs/2026-11-05_eps/index.md"
printf '%s\n' "note: taskflow-task: pr; file: $f; section: Next Steps; items: 1; sha256: $sha_simple" > "$runs/2026-11-06_zeta/index.md"
prior=$(printf '["%s","%s","%s","%s"]' "$runs/2026-11-01_alpha" "$runs/2026-11-02_beta" "$runs/2026-11-03_gamma" "$runs/2026-11-04_delta")
expect_ok "next-steps: prior runs are the run directories whose index records this file, whatever sha256 its Next Steps had, with or without a list marker, any slash style and letter case, in ascending order" "$(want_simple pr "$f" 2026-11-10T10:00:00+09:00 "$prior")" --ws "$r5" --next-steps "$sid" pr

r6="$base/r6"
mkroot "$r6"
newpj "$r6" pr
fq=$(task_at "$r6" pr 1_in_progress 2026-11-10_pr.md)
mklinked "$fq" "- 2026-11-10T10:00:00+09:00 [s:$sid]: linked"
mkdir -p "$r6/$runs_rel/2026-11-01_star" "$r6/sub/$runs_rel/2026-11-02_sub"
printf '%s\n' "* taskflow-task: pr; file: $fq; section: Next Steps; items: 1; sha256: $sha_simple" > "$r6/$runs_rel/2026-11-01_star/index.md"
printf '%s\n' "taskflow-task: pr; file: $fq; section: Next Steps; items: 1; sha256: $sha_simple" > "$r6/sub/$runs_rel/2026-11-02_sub/index.md"
expect_ok "next-steps: a star list marker before taskflow-task is accepted in a run index" "$(want_simple pr "$fq" 2026-11-10T10:00:00+09:00 "$(printf '["%s"]' "$r6/$runs_rel/2026-11-01_star")")" --ws "$r6" --next-steps "$sid" pr
expect_ok "next-steps: prior runs are read from the workspace's own tmp/runs, not from the root above it" "$(want_simple pr "$fq" 2026-11-10T10:00:00+09:00 "$(printf '["%s"]' "$r6/sub/$runs_rel/2026-11-02_sub")")" --ws "$r6/sub" --next-steps "$sid" pr

newpj "$r4" nl
mklinked "$(task_at "$r4" nl 1_in_progress 2026-11-10_none.md)"
expect_refused "next-steps: a project whose tasks carry no link line for the session is no-linked-task" "taskflow_pj: no-linked-task nl" --ws "$r4" --next-steps "$sid" nl

newpj "$r4" nd
mklinked "$(task_at "$r4" nd 1_in_progress 2026-11-10_old.md)" "- 2026-11-10T09:00:00+09:00 [s:$sid]: older"
fdone=$(task_at "$r4" nd 2_done 2026-11-10_done.md)
mklinked "$fdone" "- 2026-11-10T11:00:00+09:00 [s:$sid]: newer"
expect_refused "next-steps: a newest link in 2_done stops the run although an older link sits in 1_in_progress" "taskflow_pj: linked-task-not-in-progress nd"$'\n'"  $fdone is in 2_done" --ws "$r4" --next-steps "$sid" nd

newpj "$r4" nt
mklinked "$(task_at "$r4" nt 1_in_progress 2026-11-10_old.md)" "- 2026-11-10T09:00:00+09:00 [s:$sid]: older"
ftodo=$(task_at "$r4" nt 0_todo 2026-11-10_todo.md)
mklinked "$ftodo" "- 2026-11-10T11:00:00+09:00 [s:$sid]: newer"
expect_refused "next-steps: a newest link in 0_todo stops the run" "taskflow_pj: linked-task-not-in-progress nt"$'\n'"  $ftodo is in 0_todo" --ws "$r4" --next-steps "$sid" nt

newpj "$r4" nx
fa=$(task_at "$r4" nx 1_in_progress 2026-11-10_a.md)
fb=$(task_at "$r4" nx 1_in_progress 2026-11-10_b.md)
mklinked "$fa" "- 2026-11-10T10:00:00+09:00 [s:$sid]: offset form"
mklinked "$fb" "- 2026-11-10T01:00:00Z [s:$sid]: utc form of the same instant"
mklinked "$(task_at "$r4" nx 1_in_progress 2026-11-10_c.md)" "- 2026-11-10T00:00:00Z [s:$sid]: earlier"
expect_refused "next-steps: tasks whose newest links are the same instant are tied, and only the tied ones are listed" "taskflow_pj: tied-linked-tasks nx"$'\n'"  $fa"$'\n'"  $fb" --ws "$r4" --next-steps "$sid" nx

newpj "$r4" nu
fa=$(task_at "$r4" nu 1_in_progress 2026-11-10_a.md)
fb=$(task_at "$r4" nu 1_in_progress 2026-11-10_b.md)
mklinked "$fa" "- 2026-11-10 [s:$sid]: date only"
mklinked "$fb" "- 2026-11-11 [s:$sid]: date only"
expect_refused "next-steps: tasks whose only links carry no usable time are tied" "taskflow_pj: tied-linked-tasks nu"$'\n'"  $fa"$'\n'"  $fb" --ws "$r4" --next-steps "$sid" nu

newpj "$r4" nu1
f=$(task_at "$r4" nu1 1_in_progress 2026-11-10_only.md)
mklinked "$f" "- 2026-11-10 [s:$sid]: date only"
expect_ok "next-steps: a single task with only an untimed link is chosen and its link time is reported as written" "$(want_simple nu1 "$f" 2026-11-10)" --ws "$r4" --next-steps "$sid" nu1

newpj "$r4" nu2
mklinked "$(task_at "$r4" nu2 1_in_progress 2026-11-10_a.md)" "- 2030-01-01T00:00:00 [s:$sid]: no offset"
f=$(task_at "$r4" nu2 1_in_progress 2026-11-10_b.md)
mklinked "$f" "- 2026-11-10T10:00:00+09:00 [s:$sid]: with offset"
expect_ok "next-steps: a link time without an offset is untimed and loses to a timed link whatever its value" "$(want_simple nu2 "$f" 2026-11-10T10:00:00+09:00)" --ws "$r4" --next-steps "$sid" nu2

newpj "$r4" nn
f=$(task_at "$r4" nn 1_in_progress 2026-11-10_nosection.md)
mkfile "$f" <<EOF
---
priority: HIGH
created: 2026-11-01
updated: 2026-11-01
---

# No section

## Goal

nothing here

<!-- @log:begin -->
- 2026-11-10T10:00:00+09:00 [s:$sid]: linked
<!-- @log:end -->
EOF
expect_refused "next-steps: a task file without a Next Steps section is no-next-steps" "taskflow_pj: no-next-steps nn" --ws "$r4" --next-steps "$sid" nn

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
expect_ok "next-steps: a list item in a later level-two section is not a step: the section ends at the next level-two heading" "$(want_next sx "$f" 2026-11-10T10:00:00+09:00 "$(sha_of $'\n- first step\n\n')" '["first step"]' '[]')" --ws "$r4" --next-steps "$sid" sx

expect_refused "next-steps: a project that does not exist is no-project" "taskflow_pj: no-project nosuch" --ws "$r4" --next-steps "$sid" nosuch
expect_refused "next-steps: none is an invalid name" "taskflow_pj: invalid-name none" --ws "$r4" --next-steps "$sid" none
expect_refused "next-steps: a name with a slash is an invalid name" "taskflow_pj: invalid-name a/b" --ws "$r4" --next-steps "$sid" a/b
expect_refused "next-steps: no ancestor holding the state directory is no-root" "taskflow_pj: no-root pa" --ws "$base/noroot/sub" --next-steps "$sid" pa

expect_usage "next-steps: a sid with letters outside a to f is a usage error" --ws "$r4" --next-steps xyzxyzxyzxyz l1
expect_usage "next-steps: an uppercase sid is a usage error" --ws "$r4" --next-steps 0123456789AB l1
expect_usage "next-steps: an eleven-digit sid is a usage error" --ws "$r4" --next-steps 0123456789a l1
expect_usage "next-steps: a thirteen-digit sid is a usage error" --ws "$r4" --next-steps 0123456789abc l1
expect_usage "next-steps: a flag with no values is a usage error" --ws "$r4" --next-steps
expect_usage "next-steps: a flag with a sid and no name is a usage error" --ws "$r4" --next-steps "$sid"
expect_usage "next-steps: a second name after the flag is a usage error" --ws "$r4" --next-steps "$sid" l1 l2
expect_usage "next-steps: a name before the flag is a usage error" --ws "$r4" l1 --next-steps "$sid" l2
expect_usage "next-steps: a repeated flag is a usage error" --ws "$r4" --next-steps "$sid" l1 --next-steps "$sid" l1
expect_usage "next-steps: a missing workspace is a usage error" --next-steps "$sid" l1

printf 'taskflow_pj_test: %s cases passed\n' "$pass"
