#!/usr/bin/env bash

set -u
unset CLAUDE_CODE_SESSION_ID

HERE="$(cd "$(dirname "$0")" && pwd)"
GATE="$HERE/judge_gate.js"

[ -f "$GATE" ] || { echo "judge_gate.js not found next to this script" >&2; exit 2; }
command -v node >/dev/null 2>&1 || { echo "node not on PATH (the gate runs on it)" >&2; exit 2; }

WORK="$(mktemp -d)" && [ -d "$WORK" ] || { echo "mktemp -d failed (no temp dir to work in)" >&2; exit 2; }
WORK="$(cd "$WORK" && { pwd -W 2>/dev/null || pwd; })"
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
SKIP=0
N=0

OUT=""
ERR=""
RC=0

run_gate() {
  local errfile
  errfile="$(mktemp)"
  OUT="$(node "$GATE" "$@" 2>"$errfile")"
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
    printf '        rc=%s\n        stdout=%s\n        stderr=%s\n' "$RC" "${OUT:0:300}" "${ERR:0:400}"
  fi
}

has() { case "$2" in *"$1"*) echo 1 ;; *) echo 0 ;; esac; }

has_all() {
  local hay="$1" needle
  shift
  [ -n "$hay" ] || { echo 0; return; }
  for needle in "$@"; do
    [ -n "$needle" ] || { echo 0; return; }
    [ "$(has "$needle" "$hay")" = "1" ] || { echo 0; return; }
  done
  echo 1
}

json_of() {
  node -e 'let v=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));for(const k of process.argv[2].split(".")){v=v==null?v:v[k]}process.stdout.write(v==null?"":typeof v==="object"?JSON.stringify(v):String(v))' "$1" "$2"
}

refused() {
  check "$1" "$([ "$RC" = "1" ] && { [ -z "$OUT" ] || [ "$OUT" = "REFUSED" ]; } && [ "${ERR%%:*}" = "judge_gate" ] && echo 1 || echo 0)"
}

allowed() {
  check "$1" "$([ "$RC" = "0" ] && [ "${OUT%% *}" = "ALLOW" ] && [ "$(printf '%s' "$OUT" | cut -d' ' -f2)" = "$2" ] && echo 1 || echo 0)"
}

T0='2026-10-02T00:00:00.000Z'
T1='2026-10-02T00:01:00.000Z'
T2='2026-10-02T00:11:40.000Z'

mk_transcript() {
  {
    printf '{"type":"user","timestamp":"%s","message":{"content":"task"}}\n' "$T0"
    printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"text","text":"writing the file whole"}]}}\n' "$T1"
    printf '{"type":"assistant","timestamp":"%s","message":{"content":[{"type":"text","text":"a late line"}]}}\n' "$T2"
  } > "$1"
}

mk_stop() {
  printf '{"facet":"%s","cause":"%s","deadline":600,"verdict":"%s","reasons":[],"transcripts":%s}\n' "$2" "$3" "$4" "$5" > "$1-stop.json"
}

new_attempt() {
  CASE="$WORK/$1"
  mkdir -p "$CASE"
  STEM="$CASE/05-1"
  TRANS="$CASE/agent-aaa.jsonl"
  DELIV="$CASE/05-execute.md"
  RECORD="$STEM-judge.md"
  mk_transcript "$TRANS"
  printf 'change report\nsecond line\n' > "$DELIV"
  mk_stop "$STEM" cc "${2:-ended}" "${3:-CONFIRMED}" "[\"$TRANS\"]"
}

issue_case() {
  new_attempt "$@"
  run_gate issue --stem "$STEM" --deliv "$DELIV"
  SENTINEL="$(json_of "$STEM-evidence.json" judge.sentinel)"
}

mk_record() {
  cat > "$RECORD"
  printf '%s\n' "$SENTINEL" >> "$RECORD"
}

allow_record() {
  mk_record <<EOF
verdict: allow
method: restart
evidence:
- $TRANS#L2-L2: it was writing one file whole
limits: none
EOF
}

ask() {
  local reply="allow $RECORD"
  [ $# -ge 1 ] && reply="$1"
  run_gate check --stem "$STEM" --reply "$reply"
}

issue_case i1
check "the line names the model class, the tools, the record, the timeout and the description" "$(has_all "$OUT" '(judge, model=ultra, tools=Read,Grep,Write, record=' 'timeout=900' 'description=orch-judge ')"

new_attempt i4 deadline
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "an attempt stopped at its deadline gets no judge"

new_attempt i5
rm -f "$STEM-stop.json"
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "no stop record: no judge"

new_attempt i6 ended UNCONFIRMED
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "an unconfirmed stop: no judge"

issue_case i7
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "a second issue for the same attempt is refused"

new_attempt i8
mk_stop "$STEM" cc ended CONFIRMED '[]'
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "a stop record that lists no transcript: no judge"

new_attempt i9
mk_stop "$STEM" cc ended CONFIRMED "[\"$CASE/no-such.jsonl\"]"
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "a listed transcript that does not exist: no judge"

new_attempt i13
mk_stop "$STEM" somewhere ended CONFIRMED "[\"$TRANS\"]"
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "a stop record of an unknown facet: no judge"

new_attempt i14
STEM="$CASE/05-2"
mk_stop "$STEM" cc ended CONFIRMED "[\"$TRANS\"]"
run_gate issue --stem "$STEM" --deliv "$DELIV"
refused "a stem that is not an attempt's first run: no judge"

issue_case c1
allow_record
ask
allowed "a record that allows a restart, within the evidence, is accepted: the next attempt keeps its deadline" 600

issue_case c2
allow_record
ask "deny $RECORD"
refused "a deny reply is refused"

issue_case c3
allow_record
ask "allow $CASE/another.md"
refused "a reply that names another record is refused"

issue_case c5
allow_record
ask ""
refused "an empty reply is refused"

issue_case c6
allow_record
ask "approve $RECORD"
refused "a verb other than allow or deny is refused"

new_attempt c7
ask "allow $RECORD"
refused "no judge was issued: nothing to check"

issue_case c8
ask
refused "the judge wrote no record: refused"

issue_case c9
allow_record
touch -d "@$(node -e 'const m=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));process.stdout.write(String(Math.floor(m.judge.issued_at+m.judge.timeout)+60))' "$STEM-evidence.json")" "$RECORD"
ask
refused "a record written after the judge's deadline is refused"

issue_case c10
cat > "$RECORD" <<EOF
verdict: allow
method: restart
evidence:
- $TRANS#L2-L2: it was writing one file whole
limits: none
EOF
ask
refused "a record without the judge's end marker is refused"

issue_case c13b
mk_record <<EOF
verdict: deny
method: restart
evidence:
- $TRANS#L2-L2: it was writing one file whole
limits: none
EOF
ask
refused "a record that says verdict deny is refused even when its method says restart"

issue_case c15
mk_record <<EOF
verdict: allow
method: resume
evidence:
- $TRANS#L2-L2: it was writing one file whole
limits: none
EOF
ask
refused "a method other than restart is refused: only a run from the start can be carried out"

issue_case c16
mk_record <<EOF
verdict: allow
method: restart
evidence:
- $TRANS#L2-L2: it was writing one file whole
EOF
ask
refused "a record that does not state its limits is refused"

issue_case c17
mk_record <<EOF
verdict: allow
method: restart
evidence:
limits: none
EOF
ask
refused "a record that cites nothing is refused"

issue_case c18
mk_record <<EOF
verdict: allow
method: restart
evidence:
- $CASE/elsewhere.txt#L1-L1: not listed
limits: none
EOF
printf 'x\n' > "$CASE/elsewhere.txt"
ask
refused "a citation of a file outside the manifest is refused"

issue_case c19
mk_record <<EOF
verdict: allow
method: restart
evidence:
- $TRANS#L2-L9: past the end
limits: none
EOF
ask
refused "a citation past the last line is refused"

issue_case c20
mk_record <<EOF
verdict: allow
method: restart
evidence:
- $TRANS#L3-L2: reversed
limits: none
EOF
ask
refused "a reversed range is refused"

issue_case c21
mk_record <<EOF
verdict: allow
method: restart
evidence:
- $TRANS#L0-L1: before the first line
limits: none
EOF
ask
refused "line 0 is refused"

issue_case c22
mk_record <<EOF
verdict: allow
method: restart
evidence:
- just some words
limits: none
EOF
ask
refused "an evidence line that is not a citation is refused"

issue_case c23
allow_record
printf '{"type":"assistant","timestamp":"%s","message":{"content":[]}}\n' "$T1" >> "$TRANS"
ask
refused "a listed file that changed after it was listed voids the record"

echo
echo "passed $PASS / $((N - SKIP)) (skipped $SKIP)"
[ "$FAIL" -eq 0 ]
