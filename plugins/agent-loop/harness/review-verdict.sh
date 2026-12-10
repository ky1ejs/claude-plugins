#!/usr/bin/env bash
# Prints the PR's latest loop-review verdict as JSON, from the repo host.
#
# The cold reviewer ends its review's body with
#   <!-- loop-review: {"verdict": "ok to merge", "blocking": 0, "nonblocking": 1} -->
# (cold-review plugin, REVIEW.md: Summary). This script reads the PR's reviews, never its
# plain comments, takes the newest review with a "loop-review:" marker, well
# formed or not (so a reviewer's badly formed line is still the latest
# review), and checks:
#   - its shape. A missing or malformed line is "no verdict": exit 1. For a
#     malformed line, the message names the review's review_id, so the parent
#     can still count it (LOOP.md: Limits).
#   - its author, when GOAL.md names one with "- reviewer-login: <login>".
#   - its scope: "full" for a full cold review, or "delta" for a delta check
#     that only confirmed fixes (REVIEW.md: Delta check). A line with no scope
#     is a full review. Only full reviews count toward the review-cycle limit.
#   - that it covers the PR as it is now: "current" is true when the review was
#     on the head commit, or on a commit whose changes against the base branch
#     are the same (a rebase that changed nothing in the PR).
#
# Output also carries review_id, the ID of the review the verdict came from,
# which the parent records as counted_review (LOOP.md: Limits).
#
# Usage: review-verdict.sh <pr|CURRENT> [repo-dir] [owner/repo]
# Needs: gh, signed in; jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

PR=${1:-}
DIR=${2:-$PWD}
REPO_ARG=${3:-}
if [ -z "$PR" ]; then
  echo "usage: review-verdict.sh <pr|CURRENT> [repo-dir] [owner/repo]" >&2
  exit 64
fi
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "review-verdict: $tool is not installed" >&2; exit 1; }
done
cd "$DIR" || exit 1
al_find_run_dir "$DIR" || true
REVIEWER=$(al_setting reviewer-login "")

args=()
[ "$PR" = CURRENT ] || args+=("$PR")
[ -z "$REPO_ARG" ] || args+=(--repo "$REPO_ARG")

if ! info=$(gh pr view ${args[@]+"${args[@]}"} --json number,url,headRefOid,baseRefName 2>&1); then
  echo "review-verdict: couldn't read PR $PR: $info" >&2
  exit 1
fi
number=$(printf '%s' "$info" | jq -r '.number')
url=$(printf '%s' "$info" | jq -r '.url')
head=$(printf '%s' "$info" | jq -r '.headRefOid')
base=$(printf '%s' "$info" | jq -r '.baseRefName')
host=$(printf '%s' "$url" | sed -E 's#^https?://([^/]+)/.*#\1#')
repo=$(printf '%s' "$url" | sed -E 's#^https?://[^/]+/([^/]+/[^/]+)/pull/.*#\1#')
api() { gh api --hostname "$host" "$@"; }

if ! reviews=$(api --paginate "repos/$repo/pulls/$number/reviews?per_page=100" 2>&1 | jq -s 'add // []' 2>/dev/null); then
  echo "review-verdict: couldn't read PR $number's reviews" >&2
  exit 1
fi

latest=$(printf '%s' "$reviews" | jq -c --arg who "$REVIEWER" '
  [ .[]
    | select($who == "" or .user.login == $who)
    | select((.body // "") | test("<!--\\s*loop-review\\s*:|(^|\\n)\\s*loop-review\\s*:"))
    | {t: (.submitted_at // ""), id: .id, commit: .commit_id, login: .user.login,
       line: (([(.body // "") | match("<!--\\s*loop-review:\\s*(\\{[^}]*\\})\\s*-->"; "g") | .captures[0].string] | last) // "")} ]
  | sort_by(.t) | last // empty')

if [ -z "$latest" ]; then
  if [ -n "$REVIEWER" ]; then
    echo "review-verdict: PR $number has no review by $REVIEWER with a loop-review line. Run the cold review again." >&2
  else
    echo "review-verdict: PR $number has no review with a loop-review line. Run the cold review again." >&2
  fi
  exit 1
fi

line=$(printf '%s' "$latest" | jq -r '.line')
if ! verdict=$(printf '%s' "$line" | jq -ce '
    select((.verdict == "ok to merge" or .verdict == "changes needed")
      and (.blocking | type == "number" and . >= 0)
      and (.nonblocking | type == "number" and . >= 0)
      and ((if has("scope") then .scope else "full" end) | . == "full" or . == "delta")
    ) | {verdict, blocking, nonblocking, scope: (if has("scope") then .scope else "full" end)}' 2>/dev/null) || [ -z "$verdict" ]; then
  echo "review-verdict: PR $number's latest loop-review line won't parse (review_id $(printf '%s' "$latest" | jq '.id')): $line" >&2
  exit 1
fi

# Does the review cover the PR's current changes?
reviewed=$(printf '%s' "$latest" | jq -r '.commit')
changes() {
  api "repos/$repo/compare/$base...$1" --jq '[.files[] | {filename, status, d: (.patch // .sha)}] | sort_by(.filename) | tojson' 2>/dev/null
}
current=false
if [ "$reviewed" = "$head" ]; then
  current=true
else
  a=$(changes "$reviewed")
  b=$(changes "$head")
  if [ -n "$a" ] && [ "$a" = "$b" ]; then current=true; fi
fi

printf '%s' "$verdict" | jq -c --arg c "$reviewed" --argjson cur "$current" --arg by "$(printf '%s' "$latest" | jq -r '.login')" \
  --argjson id "$(printf '%s' "$latest" | jq '.id')" \
  '. + {commit: $c, current: $cur, by: $by, review_id: $id}'
