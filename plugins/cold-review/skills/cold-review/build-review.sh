#!/usr/bin/env bash
set -euo pipefail

# build-review.sh: builds the JSON for one comment-only PR review, ready to post.
# It never posts. Posting is a separate `gh api ... --input <file>` call, so a
# hook can read the review's event before it goes out.
#
# Usage:
#   bash build-review.sh <PR_URL> <FINDINGS_JSON> <SUMMARY_FILE> <OUT_FILE> [HEAD_SHA]
#
#   FINDINGS_JSON : a JSON array of findings, each:
#       { "path": "src/foo.ts", "line": 42, "side": "RIGHT",
#         "body": "...", "start_line": 40, "start_side": "RIGHT" }
#     - side defaults to RIGHT (the new version of the code).
#     - start_line and start_side are optional, for a multi-line range.
#       start_side defaults to side. A range whose start is not commentable
#       on that side, or not above the end, becomes a one-line comment.
#     - other fields (category, confidence, label) are ignored.
#   SUMMARY_FILE  : its contents become the review's body.
#   OUT_FILE      : where the review JSON is written.
#   HEAD_SHA      : the head commit you reviewed (fetch-pr.sh's pr.headSha). If
#                   the PR's head has moved since, the script stops, so the
#                   review isn't pinned to commits you never read.
#
# Env:
#   ALLOW_NO_COMMENTS=1 : build a summary-only review even when anchor
#                         validation dropped every finding.
#
# The review's event is always COMMENT. A cold review records findings; it
# never approves or requests changes.
#
# Why validate anchors: GitHub's create-review API is all-or-nothing. One
# comment on a line outside the diff rejects the whole review (422). So the
# script drops any finding whose (path, side, line) isn't commentable, and
# reports each drop on stderr.
#
# Works against github.com and GitHub Enterprise Server (host from the URL).
# Prints a one-line summary to stderr and the command that posts it to stdout.
# Requires: gh (authenticated), jq, awk.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AWK_LIB="$SCRIPT_DIR/lib/diff-lines.awk"

die() { echo "Error: $1" >&2; exit 1; }

[[ $# -ge 4 ]] || die "Usage: bash build-review.sh <PR_URL> <FINDINGS_JSON> <SUMMARY_FILE> <OUT_FILE> [HEAD_SHA]"
PR_URL="$1"
FINDINGS_FILE="$2"
SUMMARY_FILE="$3"
OUT_FILE="$4"
EXPECTED_SHA="${5:-}"

[[ -f "$FINDINGS_FILE" ]] || die "findings file not found: $FINDINGS_FILE"
[[ -f "$SUMMARY_FILE" ]]  || die "summary file not found: $SUMMARY_FILE"
[[ -f "$AWK_LIB" ]]       || die "missing helper: $AWK_LIB"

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
command -v awk >/dev/null 2>&1 || die "awk is not installed"

api() { gh api --hostname "$HOST" "$@"; }

# Normalize findings: default side to RIGHT, line to a number.
findings=$(jq -e '[.[] | .side = (.side // "RIGHT") | .line = (.line|tonumber)]' "$FINDINGS_FILE") \
  || die "could not parse findings JSON (expected an array of {path,line,side?,body})"

# Read the head before and after the diff, so the anchors and the pinned commit
# come from the same version of the PR.
# No `gh auth status` check: it can report "not signed in" where a token in
# the environment works. The first call's failure says enough.
head_sha=$(api "repos/$OWNER/$REPO/pulls/$NUM" --jq '.head.sha') \
  || die "could not read PR #$NUM on $HOST. If gh isn't signed in there, run 'gh auth login --hostname $HOST'."
if [[ -n "$EXPECTED_SHA" && "$head_sha" != "$EXPECTED_SHA" ]]; then
  die "the PR's head is now $head_sha, not the $EXPECTED_SHA you reviewed. Review the new commits, then build again."
fi
diff_text=$(api "repos/$OWNER/$REPO/pulls/$NUM" -H "Accept: application/vnd.github.v3.diff") \
  || die "could not fetch diff for PR #$NUM"
head_after=$(api "repos/$OWNER/$REPO/pulls/$NUM" --jq '.head.sha') \
  || die "could not read PR #$NUM"
[[ "$head_after" == "$head_sha" ]] || die "the PR changed while the review was being built. Run again."

commentable=$(printf '%s\n' "$diff_text" \
  | awk -v MODE=commentable -f "$AWK_LIB" \
  | jq -R 'split("\t") | {path: .[0], side: .[1], line: (.[2]|tonumber)}' \
  | jq -s '.')

# Split findings into valid (anchor is in the diff) and dropped.
valid=$(jq -n --argjson c "$findings" --argjson set "$commentable" \
  '[ $c[] | . as $x | select(any($set[]; .path==$x.path and .side==$x.side and .line==$x.line)) ]')
dropped=$(jq -n --argjson c "$findings" --argjson set "$commentable" \
  '[ $c[] | . as $x | select(any($set[]; .path==$x.path and .side==$x.side and .line==$x.line) | not) ]')

# A range's start must be commentable too, on the same side, and above the
# end; otherwise GitHub rejects the whole review. Keep the finding as a
# single-line comment on its end line instead.
valid=$(jq --argjson set "$commentable" '[ .[] | . as $x |
  if .start_line then
    (.start_line|tonumber) as $s | (.start_side // .side) as $ss |
    if $ss == .side and $s < .line and any($set[]; .path==$x.path and .side==$ss and .line==$s) then
      .start_line = $s | .start_side = $ss
    else . + {range_dropped: true} | del(.start_line, .start_side) end
  else . end ]' <<<"$valid")
range_dropped=$(jq '[.[] | select(.range_dropped)]' <<<"$valid")
if [[ "$(jq 'length' <<<"$range_dropped")" -gt 0 ]]; then
  echo "Warning: kept these as single-line comments, since their range start isn't commentable:" >&2
  jq -r '.[] | "  - \(.path):\(.line) [\(.side)]: \(.body[0:80])"' <<<"$range_dropped" >&2
fi

dropped_count=$(jq 'length' <<<"$dropped")
valid_count=$(jq 'length' <<<"$valid")

if [[ "$dropped_count" -gt 0 ]]; then
  echo "Warning: dropped $dropped_count finding(s) whose line is not part of the diff:" >&2
  jq -r '.[] | "  - \(.path):\(.line) [\(.side)]: \(.body[0:80])"' <<<"$dropped" >&2
fi

# If validation ate every finding, the review would be summary-only and its
# findings lost. Stop instead, so the caller re-anchors them.
if [[ "$valid_count" -eq 0 && "$dropped_count" -gt 0 && "${ALLOW_NO_COMMENTS:-0}" != "1" ]]; then
  die "all $dropped_count finding(s) failed anchor validation; nothing built.
  Re-anchor them to line numbers from the annotatedDiff and run again, or set
  ALLOW_NO_COMMENTS=1 to build the summary with no inline comments."
fi

# Only the fields the API accepts.
comments_payload=$(jq '[.[] | {path, line, side, body}
  + (if .start_line then {start_line, start_side} else {} end)]' <<<"$valid")

jq -n \
  --arg commit "$head_sha" \
  --rawfile body "$SUMMARY_FILE" \
  --argjson comments "$comments_payload" \
  '{commit_id: $commit, body: $body, event: "COMMENT", comments: $comments}' >"$OUT_FILE" \
  || die "could not write $OUT_FILE"

# An absolute path, so the posting command works from any folder.
OUT_ABS="$(cd "$(dirname "$OUT_FILE")" && pwd)/$(basename "$OUT_FILE")"
echo "Built a COMMENT review for $OWNER/$REPO#$NUM on $HOST at $head_sha: $valid_count inline comment(s) in $OUT_ABS." >&2
printf 'gh api --hostname %q -X POST repos/%q/%q/pulls/%q/reviews --input %q\n' "$HOST" "$OWNER" "$REPO" "$NUM" "$OUT_ABS"
