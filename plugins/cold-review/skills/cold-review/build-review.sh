#!/usr/bin/env bash
set -euo pipefail

# build-review.sh: builds the JSON for one comment-only PR review, ready to post.
# It never posts. Posting is a separate `gh api ... --input <file>` call, so a
# hook can read the review's event before it goes out.
#
# Usage:
#   bash build-review.sh <PR_URL> <FINDINGS_JSON> <SUMMARY_FILE> <OUT_FILE> <HEAD_SHA>
#
#   FINDINGS_JSON : a JSON array of findings, each:
#       { "path": "src/foo.ts", "line": 42, "side": "RIGHT",
#         "body": "...", "start_line": 40, "start_side": "RIGHT" }
#     - side defaults to RIGHT (the new version of the code).
#     - start_line and start_side are optional, for a multi-line range.
#       start_side defaults to side. A range whose start is not commentable
#       on that side, not above the end, or in another hunk, becomes a
#       one-line comment.
#     - other fields (category, confidence, label) are ignored.
#   SUMMARY_FILE  : its contents become the review's body.
#   OUT_FILE      : where the review JSON is written.
#   HEAD_SHA      : the head commit you reviewed (fetch-pr.sh's pr.headSha),
#                   required. If the PR's head has moved since, the script
#                   stops, so the review isn't pinned to commits you never read.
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

[[ $# -ge 5 && -n "${5:-}" ]] || die "Usage: bash build-review.sh <PR_URL> <FINDINGS_JSON> <SUMMARY_FILE> <OUT_FILE> <HEAD_SHA> (the head commit you reviewed)"
PR_URL="$1"
FINDINGS_FILE="$2"
SUMMARY_FILE="$3"
OUT_FILE="$4"
EXPECTED_SHA="$5"

[[ -f "$FINDINGS_FILE" ]] || die "findings file not found: $FINDINGS_FILE"
[[ -f "$SUMMARY_FILE" ]]  || die "summary file not found: $SUMMARY_FILE"
grep -q '[^[:space:]]' "$SUMMARY_FILE" || die "summary file is empty: GitHub needs a body for a COMMENT review"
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

# Check the findings' shape first, so GitHub never rejects the whole review
# for one bad finding: an array of objects, each with a path, a line, a
# non-empty body and a side (if given) of LEFT or RIGHT in any case. A
# multi-line comment's start_line is a number too (a range that doesn't fit
# the diff is dropped below), and its start_side is LEFT or RIGHT.
jq -e 'type == "array" and all(.[]; type == "object"
        and (.path | type == "string" and length > 0)
        and (.line | (type == "number") or (type == "string" and test("^[0-9]+$")))
        and (.body | type == "string" and length > 0)
        and ((.side // "RIGHT") | type == "string" and (ascii_upcase == "LEFT" or ascii_upcase == "RIGHT"))
        and (if has("start_line") and .start_line != null then
               (.start_line | (type == "number") or (type == "string" and test("^[0-9]+$")))
             else true end)
        and ((.start_side // "RIGHT") | type == "string" and (ascii_upcase == "LEFT" or ascii_upcase == "RIGHT")))' \
  "$FINDINGS_FILE" >/dev/null 2>&1 \
  || die "findings must be a JSON array of {path, line, body, side?, start_line?, start_side?} with a non-empty body, a numeric line and start_line, and a side of LEFT or RIGHT"
# Normalize findings: side upper case and RIGHT by default, line a number.
findings=$(jq -e '[.[] | .side = ((.side // "RIGHT") | ascii_upcase) | .line = (.line|tonumber)
                   | if .start_side then .start_side |= ascii_upcase else . end
                   | if .start_line != null then .start_line |= tonumber else del(.start_line) end]' "$FINDINGS_FILE") \
  || die "could not parse findings JSON (expected an array of {path,line,side?,body})"

# Read the head before and after the diff, so the anchors and the pinned commit
# come from the same version of the PR.
# No `gh auth status` check: it can report "not signed in" where a token in
# the environment works. The first call's failure says enough.
head_sha=$(api "repos/$OWNER/$REPO/pulls/$NUM" --jq '.head.sha') \
  || die "could not read PR #$NUM on $HOST. If gh isn't signed in there, run 'gh auth login --hostname $HOST'."
if [[ "$head_sha" != "$EXPECTED_SHA" ]]; then
  die "the PR's head is now $head_sha, not the $EXPECTED_SHA you reviewed. Review the new commits, then build again."
fi
diff_text=$(api "repos/$OWNER/$REPO/pulls/$NUM" -H "Accept: application/vnd.github.v3.diff") \
  || die "could not fetch diff for PR #$NUM"
head_after=$(api "repos/$OWNER/$REPO/pulls/$NUM" --jq '.head.sha') \
  || die "could not read PR #$NUM"
[[ "$head_after" == "$head_sha" ]] || die "the PR changed while the review was being built. Run again."

# Everything big goes to jq from a file, not as an argument: Linux caps one
# argument at 128 KB, and a large PR's set of commentable lines is bigger.
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
printf '%s\n' "$diff_text" \
  | LC_ALL=C awk -v MODE=commentable -f "$AWK_LIB" \
  | jq -R 'split("\t") | {path: (.[0:-3] | join("\t")), side: .[-3], line: (.[-2]|tonumber), hunk: (.[-1]|tonumber)}' \
  | jq -s '.' >"$TMP/set.json"
printf '%s' "$findings" >"$TMP/findings.json"

# Split findings into valid (anchor is in the diff) and dropped.
jq -n --slurpfile c "$TMP/findings.json" --slurpfile set "$TMP/set.json" '
  $set[0] as $s
  | [ $c[0][] | . as $x | (first($s[] | select(.path==$x.path and .side==$x.side and .line==$x.line)) // null) as $hit
      | if $hit then . + {_hunk: $hit.hunk} else . + {_dropped: true} end ]' >"$TMP/split.json"
jq '[ .[] | select(._dropped) | del(._dropped) ]' "$TMP/split.json" >"$TMP/dropped.json"

# A range's start must be commentable too, on the same side, above the end
# and in the same hunk; otherwise GitHub rejects the whole review. Keep the
# finding as a single-line comment on its end line instead.
jq --slurpfile set "$TMP/set.json" '$set[0] as $s | [ .[] | select(._dropped | not) | . as $x |
  if .start_line then
    (.start_line|tonumber) as $sl | (.start_side // .side) as $ss |
    if $ss == .side and $sl < .line
       and any($s[]; .path==$x.path and .side==$ss and .line==$sl and .hunk==$x._hunk) then
      .start_line = $sl | .start_side = $ss
    else . + {range_dropped: true} | del(.start_line, .start_side) end
  else . end | del(._hunk) ]' "$TMP/split.json" >"$TMP/valid.json"
dropped=$(cat "$TMP/dropped.json")
valid=$(cat "$TMP/valid.json")
range_dropped=$(jq '[.[] | select(.range_dropped)]' "$TMP/valid.json")
if [[ "$(jq 'length' <<<"$range_dropped")" -gt 0 ]]; then
  echo "Warning: kept these as single-line comments, since their range start isn't commentable in the same hunk:" >&2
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
jq '[.[] | {path, line, side, body}
  + (if .start_line then {start_line, start_side} else {} end)]' "$TMP/valid.json" >"$TMP/comments.json"

jq -n \
  --arg commit "$head_sha" \
  --rawfile body "$SUMMARY_FILE" \
  --slurpfile comments "$TMP/comments.json" \
  '{commit_id: $commit, body: $body, event: "COMMENT", comments: $comments[0]}' >"$OUT_FILE" \
  || die "could not write $OUT_FILE"

# An absolute path, so the posting command works from any folder.
OUT_ABS="$(cd "$(dirname "$OUT_FILE")" && pwd)/$(basename "$OUT_FILE")"
echo "Built a COMMENT review for $OWNER/$REPO#$NUM on $HOST at $head_sha: $valid_count inline comment(s) in $OUT_ABS." >&2
printf 'gh api --hostname %q -X POST repos/%q/%q/pulls/%q/reviews --input %q\n' "$HOST" "$OWNER" "$REPO" "$NUM" "$OUT_ABS"
