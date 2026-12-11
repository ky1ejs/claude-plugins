#!/usr/bin/env bash
# Checks that every GitHub Actions step and reusable workflow is pinned to a
# full commit SHA. Rule: "Pin it to an exact version or revision" (any-tech.md,
# Dependencies). A tag such as v4 can be moved to other code; a commit SHA
# can't.
#
# Usage: check-actions-pinned.sh [repo dir]   (default: the current folder)
# Local actions (./path) and docker:// images are skipped. Exits 0 when every
# reference is pinned, 1 when any isn't.

set -u

DIR=${1:-.}
cd "$DIR" || { echo "check-actions-pinned: can't open $DIR" >&2; exit 2; }

FAILED=0
COUNT=0
files=$(git ls-files -- '.github/workflows/*.yml' '.github/workflows/*.yaml' 'action.yml' 'action.yaml' '*/action.yml' '*/action.yaml' 2>/dev/null)

while IFS= read -r f; do
  [ -n "$f" ] || continue
  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    line=${hit%%:*}
    ref=$(printf '%s\n' "${hit#*:}" | sed -E 's/^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*//; s/[[:space:]]+#.*$//; s/^["'\'']//; s/["'\'']$//')
    case "$ref" in
      ./*|docker://*) continue ;;
    esac
    COUNT=$((COUNT + 1))
    if ! printf '%s\n' "$ref" | grep -Eq '@[0-9a-f]{40}$'; then
      echo "FAIL: $f:$line: $ref isn't pinned to a full commit SHA"
      FAILED=1
    fi
  done <<EOF_HITS
$(grep -nE '^[[:space:]]*-?[[:space:]]*uses:' "$f")
EOF_HITS
done <<EOF_FILES
$files
EOF_FILES

[ "$FAILED" = 0 ] && echo "ok: $COUNT action references, all pinned to a commit SHA"
exit "$FAILED"
