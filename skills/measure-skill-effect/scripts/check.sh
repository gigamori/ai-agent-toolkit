#!/usr/bin/env bash
# Usage: check.sh <work-dir written by prep.sh>
# Confirms the tested copy, the baseline copy and the skill itself are unchanged since prep.sh,
# and reports any change in the repository's git status (other sessions can cause that too).
# Exit 0 unchanged, 1 changed, 2 usage error.
set -u

unix() { if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s\n' "$1"; fi; }
mixed() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }

[ $# -eq 1 ] || { echo "usage: check.sh <work-dir>" >&2; exit 2; }
d=$(unix "$1")
[ -f "$d/prep.env" ] && [ -f "$d/manifest.sha256" ] || { echo "not a prep.sh work dir: $1" >&2; exit 2; }
dm=$(mixed "$d")
src="" top=""
while IFS='=' read -r k v; do
  case $k in
    SOURCE) src=$(unix "$v") ;;
    TOP) top=$v ;;
  esac
done < <(tr -d '\r' < "$d/prep.env")
[ -n "$src" ] || { echo "prep.env has no SOURCE" >&2; exit 2; }

rc=0
( cd "$d" && find skill old-skill -type f -print0 2>/dev/null | LC_ALL=C sort -z | xargs -0 -r sha256sum ) > "$d/manifest-check.sha256"
if diff "$d/manifest.sha256" "$d/manifest-check.sha256" > "$d/check-copies.diff"; then
  echo "COPIES=unchanged"
else
  echo "COPIES=changed; see $dm/check-copies.diff"
  rc=1
fi
if diff -r "$src" "$d/skill" > "$d/check-source.diff" 2>&1; then
  echo "SOURCE=unchanged"
else
  echo "SOURCE=differs from the tested copy; see $dm/check-source.diff"
  rc=1
fi
if [ -n "$top" ] && [ -f "$d/status-before.txt" ]; then
  git -C "$top" status --porcelain > "$d/status-after.txt" 2>/dev/null
  if diff "$d/status-before.txt" "$d/status-after.txt" > "$d/check-status.diff"; then
    echo "REPO=git status unchanged"
  else
    echo "REPO=git status changed while the test ran (other sessions can cause this too); see $dm/check-status.diff"
  fi
fi
exit $rc
