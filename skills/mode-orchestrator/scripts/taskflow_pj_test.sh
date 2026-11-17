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

printf 'taskflow_pj_test: %s cases passed\n' "$pass"
