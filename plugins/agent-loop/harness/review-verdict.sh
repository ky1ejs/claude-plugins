#!/usr/bin/env bash
# Prints the PR's latest loop-review verdict as JSON, from the repo host.
#
# The cold reviewer ends its summary with
#   <!-- loop-review: {"verdict": "ok to merge", "blocking": 0, "nonblocking": 1} -->
# (REVIEW.md: Summary comment). This script reads every review and PR comment,
# takes the newest such line, and checks its shape. A missing or malformed line
# is "no verdict": exit 1, and the review should run again.
#
# Usage: review-verdict.sh <pr> [repo-dir]
# Needs: gh, signed in; jq.

set -u
PR=${1:-}
DIR=${2:-$PWD}
if [ -z "$PR" ]; then
  echo "usage: review-verdict.sh <pr> [repo-dir]" >&2
  exit 64
fi
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "review-verdict: $tool is not installed" >&2; exit 1; }
done
cd "$DIR" || exit 1

pr_args=()
[ "$PR" = CURRENT ] || pr_args=("$PR")

if ! raw=$(gh pr view ${pr_args[@]+"${pr_args[@]}"} --json reviews,comments 2>&1); then
  echo "review-verdict: couldn't read PR $PR: $raw" >&2
  exit 1
fi

line=$(printf '%s' "$raw" | jq -r '
  [ ((.reviews // [])[] | {t: (.submittedAt // ""), b: (.body // "")}),
    ((.comments // [])[] | {t: (.createdAt // ""), b: (.body // "")}) ]
  | sort_by(.t)
  | map([.b | match("<!--\\s*loop-review:\\s*(\\{[^}]*\\})\\s*-->"; "g") | .captures[0].string] | last)
  | map(select(. != null))
  | last // empty')

if [ -z "$line" ]; then
  echo "review-verdict: PR $PR has no loop-review line. Run the cold review again." >&2
  exit 1
fi

if ! verdict=$(printf '%s' "$line" | jq -ce '
    select((.verdict == "ok to merge" or .verdict == "changes needed")
      and (.blocking | type == "number" and . >= 0)
      and (.nonblocking | type == "number" and . >= 0))
    | {verdict, blocking, nonblocking}' 2>/dev/null) || [ -z "$verdict" ]; then
  echo "review-verdict: PR $PR's latest loop-review line won't parse: $line" >&2
  exit 1
fi

printf '%s\n' "$verdict"
