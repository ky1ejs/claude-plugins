#!/usr/bin/env bash
set -euo pipefail

# review-threads.sh — Lists the threads one review opened on a PR, with every
# reply and whether each thread is resolved, so whoever actions the review
# (ACTION.md) can work through all of them.
#
# Usage: bash review-threads.sh <PR_URL> [REVIEW_ID]
#
# Without REVIEW_ID it takes the newest review whose body has a loop-review
# line, which is the newest cold review.
#
# Works against github.com and GitHub Enterprise Server: the host comes from
# the URL. Comments and replies come from the REST API. Whether a thread is
# resolved needs GraphQL; where the host or a proxy refuses GraphQL, each
# thread's "resolved" is null and "resolvedKnown" is false.
#
# Outputs one JSON object:
#   {
#     "pr":     { host, owner, repo, number },
#     "review": { id, url, commit, body },
#     "resolvedKnown": true | false,
#     "threads": [ { commentId, path, line, side, label, body, url,
#                    resolved, replies: [ { id, author, body } ] } ]
#   }
# "label" is "blocking", "non-blocking" or null, read from the comment's
# opening "**blocking**" or "**non-blocking**". "commentId" is the comment
# to reply to and the one resolve-thread.sh takes.
#
# Requires: gh (authenticated), jq

die() { echo "Error: $1" >&2; exit 1; }

[[ $# -eq 1 || $# -eq 2 ]] || { echo "Usage: bash review-threads.sh <PR_URL> [REVIEW_ID]" >&2; exit 1; }
PR_URL="$1"
REVIEW_ID="${2:-}"
[[ -z "$REVIEW_ID" || "$REVIEW_ID" =~ ^[0-9]+$ ]] || die "REVIEW_ID must be a number, got '$REVIEW_ID'"

url_no_scheme="${PR_URL#*://}"
if [[ ! "$url_no_scheme" =~ ^([^/]+)/([^/]+)/([^/]+)/pull/([0-9]+) ]]; then
  die "Invalid PR URL: $PR_URL (expected https://<host>/owner/repo/pull/123)"
fi
HOST="${BASH_REMATCH[1]}"
OWNER="${BASH_REMATCH[2]}"
REPO="${BASH_REMATCH[3]}"
NUM="${BASH_REMATCH[4]}"

command -v gh >/dev/null 2>&1 || die "gh CLI is not installed"
command -v jq >/dev/null 2>&1 || die "jq is not installed"

api() { gh api --hostname "$HOST" "$@"; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# pages <endpoint> <out>: every page of a list endpoint, as one JSON array.
# Pages by number rather than --paginate, which some proxies cut short.
pages() {
  local page=1 got
  echo '[]' >"$2"
  while :; do
    api "$1?per_page=100&page=$page" >"$TMP/page" \
      || die "could not read $1 on $HOST. If gh isn't signed in there, run 'gh auth login --hostname $HOST'."
    got=$(jq 'length' "$TMP/page")
    jq -s '.[0] + .[1]' "$2" "$TMP/page" >"$TMP/merged" && mv "$TMP/merged" "$2"
    [[ "$got" -lt 100 ]] && break
    page=$((page + 1))
  done
}

# --- The review ---
pages "repos/$OWNER/$REPO/pulls/$NUM/reviews" "$TMP/reviews.json"
if [[ -n "$REVIEW_ID" ]]; then
  jq --argjson id "$REVIEW_ID" '[.[] | select(.id == $id)] | .[0] // empty' "$TMP/reviews.json" >"$TMP/review.json"
  [[ -s "$TMP/review.json" ]] || die "no review $REVIEW_ID on PR #$NUM"
else
  jq '[.[] | select((.body // "") | test("<!-- loop-review: "))] | sort_by(.submitted_at // "") | last // empty' \
    "$TMP/reviews.json" >"$TMP/review.json"
  [[ -s "$TMP/review.json" ]] || die "no review with a loop-review line on PR #$NUM; pass the review's ID"
  REVIEW_ID=$(jq -r '.id' "$TMP/review.json")
fi

# --- Its comments, and every reply on the PR ---
pages "repos/$OWNER/$REPO/pulls/$NUM/reviews/$REVIEW_ID/comments" "$TMP/review-comments.json"
pages "repos/$OWNER/$REPO/pulls/$NUM/comments" "$TMP/all-comments.json"

# --- Resolved state, where GraphQL is allowed ---
# Maps each thread's first comment ID to whether the thread is resolved.
echo '{}' >"$TMP/resolved.json"
resolved_known=true
# shellcheck disable=SC2016 # GraphQL variables, not shell ones
QUERY='query($owner: String!, $name: String!, $number: Int!, $after: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $after) {
        pageInfo { hasNextPage endCursor }
        nodes { isResolved comments(first: 1) { nodes { databaseId } } }
      }
    }
  }
}'
after=""
while :; do
  args=(graphql -f "query=$QUERY" -f "owner=$OWNER" -f "name=$REPO" -F "number=$NUM")
  [[ -n "$after" ]] && args+=(-f "after=$after")
  if ! api "${args[@]}" >"$TMP/threads.json" 2>"$TMP/graphql.err" \
    || ! jq -e '.data.repository.pullRequest.reviewThreads' "$TMP/threads.json" >/dev/null 2>&1; then
    resolved_known=false
    echo "Note: GraphQL was refused or failed, so resolved states are unknown:" >&2
    sed 's/^/  /' "$TMP/graphql.err" >&2
    break
  fi
  jq -s '.[0] + ([.[1].data.repository.pullRequest.reviewThreads.nodes[]
      | {key: ((.comments.nodes[0].databaseId // 0) | tostring), value: .isResolved}] | from_entries)' \
    "$TMP/resolved.json" "$TMP/threads.json" >"$TMP/merged" && mv "$TMP/merged" "$TMP/resolved.json"
  [[ $(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage' "$TMP/threads.json") == true ]] || break
  after=$(jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor' "$TMP/threads.json")
done

jq -n \
  --arg host "$HOST" --arg owner "$OWNER" --arg repo "$REPO" --argjson number "$NUM" \
  --argjson known "$resolved_known" \
  --slurpfile review "$TMP/review.json" \
  --slurpfile mine "$TMP/review-comments.json" \
  --slurpfile all "$TMP/all-comments.json" \
  --slurpfile resolved "$TMP/resolved.json" '
  def finding_label: if test("^\\s*\\*\\*blocking\\*\\*") then "blocking"
             elif test("^\\s*\\*\\*non-blocking\\*\\*") then "non-blocking"
             else null end;
  {
    pr: {host: $host, owner: $owner, repo: $repo, number: $number},
    review: ($review[0] | {id, url: .html_url, commit: .commit_id, body: (.body // "")}),
    resolvedKnown: $known,
    threads: [
      $mine[0][] | select(.in_reply_to_id == null) | . as $c | {
        commentId: .id,
        path, line: (.line // .original_line), side: (.side // "RIGHT"),
        label: ((.body // "") | finding_label),
        body: (.body // ""),
        url: .html_url,
        resolved: (if $known then ($resolved[0][(.id | tostring)] // false) else null end),
        replies: [$all[0][] | select(.in_reply_to_id == $c.id)
                  | {id, author: .user.login, body: (.body // "")}]
      }
    ]
  }'
