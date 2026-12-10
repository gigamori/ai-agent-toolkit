#!/usr/bin/env bash
# Usage: prep.sh <skill-dir> [<baseline>]
#   <baseline>: empty (picked automatically), a git ref, a directory holding SKILL.md, or none.
# Creates <cwd>/tmp/skill-eval/<name>[-N]/ holding a copy of the skill, the baseline copy,
# a hash manifest of both, and the two child requests filled in except {DECISION}.
# Prints KEY=value lines, also written to prep.env there.
# Exit 0 ready, 1 stopped with a reason on stdout, 2 usage error.
set -u

here=$(cd "$(dirname "$0")/.." && pwd -P)

usage() { echo "usage: prep.sh <skill-dir> [<git-ref>|<dir>|none]" >&2; exit 2; }
stop() { echo "STOP: $*"; exit 1; }
mixed() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }

[ $# -ge 1 ] && [ $# -le 2 ] || usage
src_in=$1
baseline_in=${2:-}
[ -f "$src_in/SKILL.md" ] || { echo "no SKILL.md in: $src_in" >&2; exit 2; }
src=$(cd "$src_in" && pwd -P)
name=$(basename "$src")

for tool in diff sha256sum find sort xargs tar uv; do
  command -v "$tool" >/dev/null 2>&1 || stop "required command not found: $tool"
done

skill_roots=("$HOME/.pi/agent/skills" "$HOME/.claude/skills" "$HOME/.agents/skills" "$PWD/.pi/skills" "$PWD/.agents/skills" "$PWD/.claude/skills")

# Prints each directory under the skill roots whose SKILL.md frontmatter has name: $1, one real path per line.
find_skill() {
  local want=$1 root f dir
  local -A seen=()
  for root in "${skill_roots[@]}"; do
    [ -d "$root" ] || continue
    while IFS= read -r -d '' f; do
      awk 'NR == 1 { if ($0 !~ /^---/) exit; next } /^---/ { exit } { print }' "$f" | tr -d '\r' \
        | grep -qE "^name:[[:space:]]*[\"']?${want}[\"']?[[:space:]]*$" || continue
      dir=$(cd "$(dirname "$f")" && pwd -P)
      [ -n "${seen[$dir]:-}" ] && continue
      seen[$dir]=1
      printf '%s\n' "$dir"
    done < <(find -L "$root" -maxdepth 4 \( -name '.*' -o -name node_modules \) -prune \
               -o -name SKILL.md -type f -print0 2>/dev/null)
  done
}

sc=$(find_skill skill-creator | head -n 1)
[ -n "$sc" ] || stop "skill-creator not found under: ${skill_roots[*]}"
missing=()
grep -q '^## Running and evaluating test cases' "$sc/SKILL.md" || missing+=("SKILL.md heading 'Running and evaluating test cases'")
grep -q '^### Step 4: Grade, aggregate' "$sc/SKILL.md" || missing+=("SKILL.md heading 'Step 4: Grade, aggregate ...'")
grep -q '^## Test cases' "$sc/references/schemas.md" 2>/dev/null || missing+=("references/schemas.md heading 'Test cases'")
[ -f "$sc/agents/grader.md" ] || missing+=("agents/grader.md")
[ -f "$sc/scripts/aggregate_benchmark.py" ] || missing+=("scripts/aggregate_benchmark.py")
grep -q -- '"--static"' "$sc/eval-viewer/generate_review.py" 2>/dev/null || missing+=("eval-viewer/generate_review.py option --static")
[ ${#missing[@]} -eq 0 ] || stop "skill-creator at $(mixed "$sc") no longer has what the test request relies on: ${missing[*]}"

cs=$(find_skill create-skill | head -n 1)
[ -n "$cs" ] || stop "create-skill not found under: ${skill_roots[*]}"
grep -q '^| \*\*Fix\*\*' "$cs/SKILL.md" || stop "create-skill at $(mixed "$cs") has no Fix mode row in its Mode table"

top=$(git -C "$src" rev-parse --show-toplevel 2>/dev/null || true)
mode="" ref="" bdir="" bsource="" prefix="" r=""
case "$baseline_in" in
  none) mode=without_skill; bsource="--baseline none" ;;
  "") ;;
  *)
    if [ -d "$baseline_in" ]; then
      [ -f "$baseline_in/SKILL.md" ] || stop "baseline directory has no SKILL.md: $baseline_in"
      bdir=$(cd "$baseline_in" && pwd -P)
      [ "$bdir" != "$src" ] || stop "the baseline directory is the skill under test itself"
      mode=old_skill; bsource="directory $(mixed "$bdir")"
    else
      ref=$baseline_in
    fi ;;
esac
if [ -z "$mode" ]; then
  [ -n "$top" ] || stop "$(mixed "$src") is not in a git work tree; pass --baseline <dir> or --baseline none"
  prefix=$(git -C "$src" rev-parse --show-prefix)
  prefix=${prefix%/}
  if [ -z "$ref" ] && git -C "$src" check-ignore -q SKILL.md; then
    stop "$prefix is gitignored, so git holds no earlier version; pass --baseline <dir> or --baseline none"
  fi
  r=${ref:-HEAD}
  if git -C "$top" cat-file -e "$r:$prefix" 2>/dev/null; then
    changed=$(git -C "$top" diff --name-only "$r" -- "$prefix"; git -C "$top" ls-files --others --exclude-standard -- "$prefix")
    [ -n "$changed" ] || stop "$prefix is identical to $r; pass --baseline <earlier git-ref>, <dir> or none"
    mode=old_skill; bsource="git $r:$prefix"
  else
    [ -z "$ref" ] || stop "$prefix does not exist at $ref"
    mode=without_skill; bsource="$prefix is not tracked at HEAD (new skill)"
  fi
fi

base="$PWD/tmp/skill-eval"
d="$base/$name"
n=2
while [ -e "$d" ]; do d="$base/$name-$n"; n=$((n + 1)); done
mkdir -p "$d/evals" "$d/workspace" || stop "cannot create $d"
cp -RL "$src" "$d/skill" || stop "copy of the skill failed: $(mixed "$src") -> $(mixed "$d")/skill"
if [ "$mode" = old_skill ]; then
  mkdir -p "$d/old-skill"
  if [ -n "$bdir" ]; then
    cp -RL "$bdir/." "$d/old-skill/" || stop "copy of the baseline failed: $(mixed "$bdir")"
  else
    git -C "$top" archive "$r:$prefix" | tar -x -C "$d/old-skill"
  fi
  [ -f "$d/old-skill/SKILL.md" ] || stop "the baseline copy in $(mixed "$d")/old-skill has no SKILL.md"
fi

( cd "$d" && find skill old-skill -type f -print0 2>/dev/null | LC_ALL=C sort -z | xargs -0 -r sha256sum ) > "$d/manifest.sha256"
[ -n "$top" ] && git -C "$top" status --porcelain > "$d/status-before.txt" 2>/dev/null

installed=""
while IFS= read -r p; do
  [ -n "$p" ] || continue
  installed+="${installed:+, }$(mixed "$p")"
done < <(find_skill "$name")

dm=$(mixed "$d")
srcm=$(mixed "$src")
scm=$(mixed "$sc")
csm=$(mixed "$cs")
if [ "$mode" = old_skill ]; then
  baseline_line="$dm/old-skill, run as configuration old_skill (source: $bsource)"
else
  baseline_line="none; the baseline configuration is without_skill ($bsource)"
fi
if [ -n "$installed" ]; then
  installed_line="A skill named $name is installed at $installed, so a baseline run may find it."
else
  installed_line="No skill named $name is installed in the usual skill locations."
fi

fill() {
  local t
  t=$(tr -d '\r' < "$1") || return 1
  t=${t//'{DIR}'/"$dm"}
  t=${t//'{NAME}'/"$name"}
  t=${t//'{SOURCE}'/"$srcm"}
  t=${t//'{SKILL_CREATOR}'/"$scm"}
  t=${t//'{CREATE_SKILL}'/"$csm"}
  t=${t//'{BASELINE_LINE}'/"$baseline_line"}
  t=${t//'{INSTALLED_LINE}'/"$installed_line"}
  printf '%s\n' "$t" > "$2"
}
fill "$here/templates/test-request.txt" "$d/test-request.txt" || stop "cannot write $dm/test-request.txt"
fill "$here/templates/fix-request.txt" "$d/fix-request.txt" || stop "cannot write $dm/fix-request.txt"
left=$(grep -ho '{[A-Z_]*}' "$d/test-request.txt" "$d/fix-request.txt" | grep -v '^{DECISION}$' | sort -u | tr '\n' ' ')
[ -z "$left" ] || stop "unfilled placeholders in the child requests: $left"

{
  echo "DIR=$dm"
  echo "NAME=$name"
  echo "SOURCE=$srcm"
  echo "TOP=$top"
  echo "BASELINE=$mode"
  echo "BASELINE_SOURCE=$bsource"
  echo "SKILL_CREATOR=$scm"
  echo "CREATE_SKILL=$csm"
  echo "INSTALLED=${installed:-none}"
  echo "TEST_REQUEST=$dm/test-request.txt"
  echo "FIX_REQUEST=$dm/fix-request.txt"
} > "$d/prep.env"
cat "$d/prep.env"
