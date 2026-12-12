#!/usr/bin/env bash
# Checks that every GitHub Actions step and reusable workflow is pinned to a
# full commit SHA. Rule: "Pin it to an exact version or revision" (any-tech.md,
# Dependencies). A tag such as v4 can be moved to other code; a commit SHA
# can't.
#
# Usage: check-actions-pinned.sh [folder in the repo]   (default: the current
# folder). It checks the whole repo that folder is in, and fails outside a git
# checkout. Local actions (./path) are skipped; a docker:// image must be
# pinned to an @sha256: digest, since its tags move too. Exits 0
# when every reference is pinned, 1 when any isn't, 2 when it can't run.

set -u

DIR=${1:-.}
ROOT=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) \
  || { echo "check-actions-pinned: $DIR isn't in a git checkout" >&2; exit 2; }
cd "$ROOT" || exit 2

FAILED=0
COUNT=0
files=$(git ls-files -- '.github/workflows/*.yml' '.github/workflows/*.yaml' 'action.yml' 'action.yaml' '*/action.yml' '*/action.yaml')

while IFS= read -r f; do
  [ -n "$f" ] || continue
  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    line=${hit%%:*}
    ref=$(printf '%s\n' "${hit#*:}" | sed -E 's/^[[:space:]]*-?[[:space:]]*uses:[[:space:]]*//; s/[[:space:]]+#.*$//; s/[[:space:]]+$//; s/^["'\'']//; s/["'\'']$//')
    case "$ref" in
      ./*) continue ;;
    esac
    COUNT=$((COUNT + 1))
    case "$ref" in
      docker://*) pin='@sha256:[0-9a-f]{64}$'; want="an image digest (@sha256:...)" ;;
      *) pin='@[0-9a-f]{40}$'; want="a full commit SHA" ;;
    esac
    if ! printf '%s\n' "$ref" | grep -Eq "$pin"; then
      echo "FAIL: $f:$line: $ref isn't pinned to $want"
      FAILED=1
    fi
  done <<EOF_HITS
$(tr -d '\r' <"$f" | grep -nE '^[[:space:]]*-?[[:space:]]*uses:')
EOF_HITS
done <<EOF_FILES
$files
EOF_FILES

[ "$FAILED" = 0 ] && echo "ok: $COUNT action references, all pinned to a commit SHA"
exit "$FAILED"
