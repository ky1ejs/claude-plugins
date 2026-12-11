#!/usr/bin/env bash
# Tests for build-review.sh, review-threads.sh and resolve-thread.sh, against
# the evals' stub gh and notifier fixture.
# Run from anywhere: plugins/cold-review/tests/run.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
SKILL="$HERE/../skills/cold-review"
BUILD="$SKILL/build-review.sh"
HEAD_SHA=9f2c1ab77e4d0b3c5a61e8f0d42b9c73aa15e6d8
URL=https://github.acme-corp.com/acme/relay/pull/482

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export PATH="$SKILL/evals/fixtures/bin:$PATH"
export GH_FIXTURE_DIR="$SKILL/evals/fixtures/notifier"
export GH_CALL_LOG="$T/calls.log"
export GH_REVIEW_LOG="$T/posted.json"
export GH_EXPECT_HOST=github.acme-corp.com

pass=0
fail=0
# expect <name> <actual> <wanted>
expect() {
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1)); echo "ok   $1"
  else
    fail=$((fail + 1)); echo "FAIL $1: got '$2', wanted '$3'"
  fi
}
# build <findings> <out> [head-sha]: runs build-review.sh with the fixtures'
# head unless told otherwise, keeps stdout in $T/out and stderr in $T/err,
# and prints the exit code.
build() {
  bash "$BUILD" "$URL" "$1" "$T/summary.md" "$2" "${3:-$HEAD_SHA}" >"$T/out" 2>"$T/err"
  echo $?
}
has() { if grep -Eq -- "$1" "$2"; then echo yes; else echo no; fi; }
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

printf 'Summary.\n<!-- loop-review: {"verdict": "changes needed", "blocking": 1, "nonblocking": 0} -->\n' >"$T/summary.md"
cat >"$T/findings.json" <<'JSON'
[
  {"path": "src/notifier.ts", "line": 23, "body": "**blocking** · security: injection", "confidence": 90, "category": "security"},
  {"path": "src/notifier.ts", "line": 30, "start_line": 29, "body": "**blocking** · resource: release in finally"},
  {"path": "src/notifier.ts", "line": 999, "body": "not in the diff"}
]
JSON

# A good build: drops the bad anchor, keeps the rest, writes COMMENT, prints the post command.
expect "builds with a valid anchor" "$(build "$T/findings.json" "$T/review.json" "$HEAD_SHA")" 0
expect "event is COMMENT" "$(jq -r .event "$T/review.json")" COMMENT
expect "pinned to the head commit" "$(jq -r .commit_id "$T/review.json")" "$HEAD_SHA"
expect "keeps the two anchored findings" "$(jq '.comments | length' "$T/review.json")" 2
expect "keeps a range start" "$(jq '.comments[1].start_line' "$T/review.json")" 29
expect "drops fields the API doesn't take" "$(jq '.comments[0] | has("confidence")' "$T/review.json")" false
expect "reports the dropped anchor" "$(has 'src/notifier.ts:999' "$T/err")" yes
expect "body keeps the verdict line" "$(jq -r .body "$T/review.json" | grep -c '^<!-- loop-review: ')" 1
expect "posts nothing itself" "$(has '/reviews' "$T/calls.log")" no
expect "prints the post command" "$(has '^gh api --hostname github.acme-corp.com -X POST repos/acme/relay/pulls/482/reviews --input /' "$T/out")" yes

# Ranges: a start on the same side defaults its side; a start outside the diff
# or below the end becomes a one-line comment rather than sinking the review.
cat >"$T/ranges.json" <<'JSON'
[
  {"path": "src/notifier.ts", "line": 19, "start_line": 17, "side": "LEFT", "body": "left range"},
  {"path": "src/notifier.ts", "line": 23, "start_line": 2, "body": "start not in the diff"},
  {"path": "src/notifier.ts", "line": 23, "start_line": 30, "body": "start below the end"}
]
JSON
expect "builds with ranges" "$(build "$T/ranges.json" "$T/ranges-review.json")" 0
expect "a LEFT range's start side defaults to LEFT" "$(jq -r '.comments[0].start_side' "$T/ranges-review.json")" LEFT
expect "a start outside the diff is dropped" "$(jq '.comments[1] | has("start_line")' "$T/ranges-review.json")" false
expect "a start below the end is dropped" "$(jq '.comments[2] | has("start_line")' "$T/ranges-review.json")" false
expect "every finding is kept" "$(jq '.comments | length' "$T/ranges-review.json")" 3
expect "reports the one-line fallbacks" "$(has 'single-line comments' "$T/err")" yes
build "$T/findings.json" "$T/review.json" "$HEAD_SHA" >/dev/null

# The printed command posts the file as built.
eval "$(cat "$T/out")" >/dev/null 2>&1
expect "the printed command posts the review" "$(jq -r .event "$T/posted.json")" COMMENT

# A head that moved since the review.
echo '{"path": "src/notifier.ts", "line": 23, "body": "x"}' >"$T/obj.json"
expect "stops on findings that aren't an array" "$(build "$T/obj.json" "$T/obj-review.json")" 1
echo '[{"path": "src/notifier.ts", "line": 23}]' >"$T/nobody.json"
expect "stops on a finding with no body" "$(build "$T/nobody.json" "$T/nobody-review.json")" 1
echo '[{"path": "src/notifier.ts", "line": 23, "side": "right", "body": "**blocking** · x"}]' >"$T/lower.json"
expect "takes a lower-case side" "$(build "$T/lower.json" "$T/lower-review.json")" 0
echo '[{"path": "src/notifier.ts", "line": 30, "start_line": "abc", "body": "x"}]' >"$T/badstart.json"
expect "stops on a start_line that isn't a number" "$(build "$T/badstart.json" "$T/badstart-review.json")" 1
expect "says why a start_line stops it" "$(grep -c 'numeric line and start_line' "$T/err")" 1
: >"$T/empty.md"
expect "stops on an empty summary" "$(bash "$BUILD" "$URL" "$T/findings.json" "$T/empty.md" "$T/empty-review.json" "$HEAD_SHA" >/dev/null 2>&1; echo $?)" 1
expect "stops with no head commit" "$(bash "$BUILD" "$URL" "$T/findings.json" "$T/summary.md" "$T/nosha.json" >/dev/null 2>&1; echo $?)" 1
expect "stops when the head moved" "$(build "$T/findings.json" "$T/moved.json" deadbeef)" 1
expect "writes nothing when the head moved" "$(exists "$T/moved.json")" no
expect "says to review the new commits" "$(has 'Review the new commits' "$T/err")" yes

# Every anchor bad.
echo '[{"path": "nope.ts", "line": 1, "body": "x"}]' >"$T/allbad.json"
expect "refuses when every anchor fails" "$(build "$T/allbad.json" "$T/allbad-review.json")" 1
expect "writes nothing when every anchor fails" "$(exists "$T/allbad-review.json")" no
ALLOW_NO_COMMENTS=1 bash "$BUILD" "$URL" "$T/allbad.json" "$T/summary.md" "$T/allbad-review.json" "$HEAD_SHA" >/dev/null 2>&1
expect "ALLOW_NO_COMMENTS builds a summary-only review" "$(jq '.comments | length' "$T/allbad-review.json")" 0

# No findings at all is a clean review, not an error.
echo '[]' >"$T/none.json"
expect "builds a review with no findings" "$(build "$T/none.json" "$T/none-review.json")" 0
expect "a review with no findings is COMMENT" "$(jq -r .event "$T/none-review.json")" COMMENT

# Bad input.
echo 'not json' >"$T/broken.json"
expect "stops on findings that aren't JSON" "$(build "$T/broken.json" "$T/broken-review.json")" 1
expect "stops without an output file" "$(bash "$BUILD" "$URL" "$T/findings.json" "$T/summary.md" >/dev/null 2>&1; echo $?)" 1
expect "stops on a URL that isn't a PR" "$(bash "$BUILD" https://github.acme-corp.com/acme/relay/issues/1 "$T/findings.json" "$T/summary.md" "$T/x.json" >/dev/null 2>&1; echo $?)" 1

# A large PR: a diff and a set of commentable lines past Linux's 128 KB cap on
# one argument, with two hunks in one file for the same-hunk range rule.
BIG="$T/big"
mkdir -p "$BIG"
cp "$GH_FIXTURE_DIR/pr.json" "$BIG/pr.json"
{
  cat "$GH_FIXTURE_DIR/diff.patch"
  printf 'diff --git a/src/big.ts b/src/big.ts\nnew file mode 100644\n--- /dev/null\n+++ b/src/big.ts\n@@ -0,0 +1,6000 @@\n'
  for i in $(seq 1 6000); do printf '+export const value%04d = "%s";\n' "$i" "padding-padding-padding"; done
  printf 'diff --git a/src/two.ts b/src/two.ts\n--- a/src/two.ts\n+++ b/src/two.ts\n'
  printf '@@ -1,2 +1,3 @@\n a\n+b\n c\n@@ -20,2 +21,3 @@\n x\n+y\n z\n'
} >"$BIG/diff.patch"
cat >"$T/big.json" <<'JSON'
[
  {"path": "src/big.ts", "line": 5999, "start_line": 5990, "body": "range in one hunk"},
  {"path": "src/two.ts", "line": 22, "start_line": 2, "body": "range across two hunks"}
]
JSON
expect "the large diff is past the argument cap" "$([ "$(wc -c <"$BIG/diff.patch")" -gt 131072 ] && echo yes)" yes
expect "builds a review for a large PR" "$(GH_FIXTURE_DIR="$BIG" build "$T/big.json" "$T/big-review.json")" 0
expect "keeps a range inside one hunk" "$(jq '.comments[0].start_line' "$T/big-review.json")" 5990
expect "a range across two hunks becomes one line" "$(jq '.comments[1] | has("start_line")' "$T/big-review.json")" false
expect "fetch-pr.sh reads a large PR" "$(GH_FIXTURE_DIR="$BIG" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq '.diff | length > 131072')" true

# Unusual names and content from a real git diff: a path with a space (git
# puts a tab after it), a non-ASCII path (git C-quotes it), and a removed
# "-- " line and an added "++ " line, which are content, not file headers.
ODD="$T/odd"; G="$T/oddrepo"
mkdir -p "$ODD" "$G"
cp "$GH_FIXTURE_DIR/pr.json" "$ODD/pr.json"
# Run git with no global or system config, so a setting such as
# core.quotePath or diff.mnemonicPrefix can't change the fixture.
(
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
  cd "$G" && git init -q . && git config user.email t@t && git config user.name t
  printf 'one\ntwo\n' >"my file.txt"; printf 'a\n' >"café.txt"
  printf 'select 1;\n-- old note\nselect 2;\n' >q.sql; printf 'x\n' >z.txt
  git add -A && git commit -qm base
  printf 'one\ntwo\nthree\n' >"my file.txt"; printf 'a\nb\n' >"café.txt"
  printf 'select 1;\n+ new note\nselect 2;\n' >q.sql; printf 'x\ny\n' >z.txt
  git diff
) >"$ODD/diff.patch"
cat >"$T/odd.json" <<'JSON'
[
  {"path": "my file.txt", "line": 3, "body": "space in the path"},
  {"path": "café.txt", "line": 2, "body": "non-ASCII path"},
  {"path": "q.sql", "line": 2, "side": "LEFT", "body": "removed -- line"},
  {"path": "q.sql", "line": 2, "body": "added ++ line"},
  {"path": "z.txt", "line": 2, "body": "file after the -- and ++ lines"}
]
JSON
expect "the fixture has a quoted path and a tab after a path" "$(grep -c $'^+++ "b/caf\\\\303\\\\251.txt"$\\|^+++ b/my file.txt\t$' "$ODD/diff.patch")" 2
expect "builds a review with unusual file names" "$(GH_FIXTURE_DIR="$ODD" build "$T/odd.json" "$T/odd-review.json")" 0
expect "keeps every finding on unusual names and lines" "$(jq '.comments | length' "$T/odd-review.json")" 5
expect "anchors on the unquoted paths" "$(jq -r '[.comments[].path] | unique | join(",")' "$T/odd-review.json")" "café.txt,my file.txt,q.sql,z.txt"
expect "annotatedDiff names each file" "$(GH_FIXTURE_DIR="$ODD" bash "$SKILL/fetch-pr.sh" "$URL" 2>/dev/null | jq -r '.annotatedDiff' | grep -c '^diff --git')" 4

# Wrong host fails like an unauthenticated one.
expect "stops when gh can't reach the host" "$(bash "$BUILD" https://github.com/acme/relay/pull/482 "$T/findings.json" "$T/summary.md" "$T/gh.json" "$HEAD_SHA" 2>&1 >/dev/null | grep -c "gh auth login --hostname github.com")" 1

# review-threads.sh: every cold review's threads, their replies and state.
THREADS="$SKILL/review-threads.sh"
RESOLVE="$SKILL/resolve-thread.sh"
bash "$THREADS" "$URL" >"$T/threads.json" 2>"$T/threads.err"
expect "review-threads.sh exits 0" "$?" 0
expect "takes the newest review with a loop-review line" "$(jq '.review.id' "$T/threads.json")" 777001
expect "lists only cold reviews' threads" "$(jq -c '[.threads[].commentId]' "$T/threads.json")" "[5001,5002]"
expect "names the review that opened each thread" "$(jq -c '[.threads[].reviewId] | unique' "$T/threads.json")" "[777001]"
expect "reads each thread's label" "$(jq -c '[.threads[].label]' "$T/threads.json")" '["blocking","non-blocking"]'
expect "knows the resolved state" "$(jq -c '[.threads[].resolved]' "$T/threads.json")" "[false,true]"
expect "attaches replies to their thread" "$(jq -c '[.threads[] | .replies | length]' "$T/threads.json")" "[0,1]"
expect "takes a review ID" "$(bash "$THREADS" "$URL" 776900 2>/dev/null | jq -c '[.threads[].commentId]')" "[6001]"
expect "stops on a review that isn't there" "$(bash "$THREADS" "$URL" 1 >/dev/null 2>&1; echo $?)" 1
GH_GRAPHQL_REFUSE=1 bash "$THREADS" "$URL" >"$T/nogql.json" 2>"$T/nogql.err"
expect "still lists threads without GraphQL" "$(jq '.threads | length' "$T/nogql.json")" 2
expect "says the resolved state is unknown" "$(jq -c '[.resolvedKnown, .threads[0].resolved]' "$T/nogql.json")" "[false,null]"
expect "passes on GraphQL's refusal" "$(has 'not allowed' "$T/nogql.err")" yes
expect "stops on a URL that isn't a PR" "$(bash "$THREADS" https://github.acme-corp.com/acme/relay/issues/1 >/dev/null 2>&1; echo $?)" 1

# A re-review judges earlier findings on their own threads, so those stay listed.
RE="$T/rereview"
cp -R "$GH_FIXTURE_DIR" "$RE"
jq '. + [{"id": 777100, "user": {"login": "reviewer-bot"}, "body": "Verdict: changes needed\n\n<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->", "state": "COMMENTED", "commit_id": "2222222222222222222222222222222222222222", "submitted_at": "2026-04-11T12:00:00Z", "html_url": "https://github.acme-corp.com/acme/relay/pull/482#pullrequestreview-777100"}]' \
  "$GH_FIXTURE_DIR/reviews.json" >"$RE/reviews.json"
jq '. + [
  {"id": 5005, "pull_request_review_id": 777100, "in_reply_to_id": 5001, "body": "Dispute rejected: still stands.", "user": {"login": "reviewer-bot"}},
  {"id": 5004, "pull_request_review_id": 777060, "in_reply_to_id": 5001, "body": "Disputed: userId is a number.", "user": {"login": "author"}},
  {"id": 5101, "pull_request_review_id": 777100, "in_reply_to_id": null, "path": "src/notifier.ts", "line": 40, "body": "**blocking** · correctness: retries never stop.", "user": {"login": "reviewer-bot"}}
]' "$GH_FIXTURE_DIR/comments.json" >"$RE/comments.json"
GH_FIXTURE_DIR="$RE" bash "$THREADS" "$URL" >"$T/re.json" 2>/dev/null
expect "a re-review is the newest review" "$(jq '.review.id' "$T/re.json")" 777100
expect "keeps the earlier rounds' threads" "$(jq -c '[.threads[].commentId]' "$T/re.json")" "[5001,5002,5101]"
expect "lists replies oldest first" "$(jq -c '[.threads[0].replies[].id]' "$T/re.json")" "[5004,5005]"
expect "a review ID lists that review's threads only" "$(GH_FIXTURE_DIR="$RE" bash "$THREADS" "$URL" 777100 2>/dev/null | jq -c '[.threads[].commentId]')" "[5101]"

# resolve-thread.sh: resolves by the thread's first comment.
export GH_RESOLVE_LOG="$T/resolved.log"
: >"$GH_RESOLVE_LOG"
expect "resolves an open thread" "$(bash "$RESOLVE" "$URL" 5001 >/dev/null 2>&1; echo $?)" 0
expect "resolves the thread that comment starts" "$(cat "$GH_RESOLVE_LOG")" PRRT_5001
expect "an already resolved thread is fine" "$(bash "$RESOLVE" "$URL" 5002 2>/dev/null)" "Thread for comment 5002 was already resolved."
expect "sends no mutation for it" "$(wc -l <"$GH_RESOLVE_LOG" | tr -d ' ')" 1
expect "stops on a comment that starts no thread" "$(bash "$RESOLVE" "$URL" 5003 >/dev/null 2>&1; echo $?)" 1
expect "stops on a comment ID that isn't a number" "$(bash "$RESOLVE" "$URL" abc >/dev/null 2>&1; echo $?)" 1
expect "exits 3 when GraphQL is refused" "$(GH_GRAPHQL_REFUSE=1 bash "$RESOLVE" "$URL" 5001 >/dev/null 2>&1; echo $?)" 3
expect "resolves nothing when GraphQL is refused" "$(wc -l <"$GH_RESOLVE_LOG" | tr -d ' ')" 1

# The reply command ACTION.md gives posts the file's text on the thread.
export GH_REPLY_LOG="$T/replies.log"
printf 'Fixed in abc1234: the query takes userId as a parameter.\n' >"$T/reply.md"
gh api --hostname github.acme-corp.com -X POST repos/acme/relay/pulls/482/comments/5001/replies -F body=@"$T/reply.md" >/dev/null
expect "replies on the finding's thread" "$(jq -r '.in_reply_to' "$GH_REPLY_LOG")" 5001
expect "posts the reply file's text" "$(jq -r '.body' "$GH_REPLY_LOG")" "Fixed in abc1234: the query takes userId as a parameter."

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
