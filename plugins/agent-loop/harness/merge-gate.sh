#!/usr/bin/env bash
# Checks that a PR may merge (LOOP.md step 9) and lists every check that fails.
#
#   - the PR isn't a draft
#   - its branch has every commit on the base branch (rebased on current main)
#   - every check on its head commit passed, and at least one ran besides the
#     loop-review status and its job, which only mirror the review
#     (unless GOAL.md says "- require-ci: no")
#   - the base branch's latest commit has no failed checks, unless the PR is
#     the fix for a red main: it carries the main-fix label and every check
#     failing on main has passed on the PR's head, matched by check name
#     (LOOP.md: Watching main)
#   - the latest review's loop-review line says "ok to merge" with 0 blocking,
#     and covers the PR's current changes (review-verdict.sh)
#   - no review thread is unresolved
#   - the PR changes no gate workflow or other CI system's config, and every
#     workflow it adds or changes passes lib.sh's workflow checks
#   - if GOAL.md says "- merging-deploys: yes", it also says "- may-merge-deploys: yes"
#
# What it can't see: follow-up tasks in the tracker, the task's acceptance
# checks, and whether the PR's head branch is the branch the parent recorded
# in the task's loop state. Those stay with the agent (LOOP.md step 9).
#
# Needs gh's GraphQL API (gh pr view and the review-threads query). Where
# GraphQL is refused, every merge is refused, and the human merges by hand.
#
# Usage: merge-gate.sh <pr|CURRENT> [repo-dir] [owner/repo]. Exit 0 to allow,
# 1 to refuse.
# Needs: gh, signed in; jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

PR=${1:-}
DIR=${2:-$PWD}
REPO_ARG=${3:-}
if [ -z "$PR" ]; then
  echo "usage: merge-gate.sh <pr|CURRENT> [repo-dir] [owner/repo]" >&2
  exit 64
fi
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "- $tool is not installed, so the merge gate can't run." >&2; exit 1; }
done
cd "$DIR" || exit 1
al_find_run_dir "$DIR" || true

FAILS=""
fail() {
  FAILS="$FAILS- $1
"
}

pr_args=()
[ "$PR" = CURRENT ] || pr_args+=("$PR")
[ -z "$REPO_ARG" ] || pr_args+=(--repo "$REPO_ARG")

if ! info=$(gh pr view ${pr_args[@]+"${pr_args[@]}"} --json number,url,isDraft,state,baseRefName,headRefOid,statusCheckRollup,labels 2>&1); then
  echo "- Couldn't read PR $PR: $info" >&2
  exit 1
fi

number=$(printf '%s' "$info" | jq -r '.number')
url=$(printf '%s' "$info" | jq -r '.url')
base=$(printf '%s' "$info" | jq -r '.baseRefName')
head=$(printf '%s' "$info" | jq -r '.headRefOid')
# https://<host>/<owner>/<repo>/pull/<n>
host=$(printf '%s' "$url" | sed -E 's#^https?://([^/]+)/.*#\1#')
repo=$(printf '%s' "$url" | sed -E 's#^https?://[^/]+/([^/]+/[^/]+)/pull/.*#\1#')
owner=${repo%%/*}
name=${repo#*/}
api() { gh api --hostname "$host" "$@"; }

[ "$(printf '%s' "$info" | jq -r '.state')" = OPEN ] || fail "PR $number isn't open."
[ "$(printf '%s' "$info" | jq -r '.isDraft')" = false ] || fail "PR $number is a draft."

# Rebased on current main.
if behind=$(api "repos/$repo/compare/$base...$head" --jq '.behind_by' 2>/dev/null); then
  [ "$behind" = 0 ] || fail "The branch is $behind commits behind $base. Rebase it and let CI run again."
else
  fail "Couldn't compare the branch with $base."
fi

# The PR's own checks.
require_ci=$(al_setting require-ci yes)
checks=$(printf '%s' "$info" | jq -r '
  (.statusCheckRollup // [])[]
  | if .__typename == "StatusContext"
    then "\(.context)\t\(.state)"
    else "\(.name)\t\(if .status == "COMPLETED" then .conclusion else .status end)"
    end')
# The loop-review status and the job that sets it (templates/ci/loop-review.yml)
# only mirror the review, so they don't count as CI having run.
ci_checks=$(printf '%s' "$checks" | awk -F'\t' 'NF && $1 != "loop-review" && $1 != "loop-review-verdict"')
if [ -z "$ci_checks" ] && [ "$require_ci" != no ]; then
  fail "No CI checks ran on the PR's head commit."
fi
if [ -z "$checks" ]; then
  :
else
  while IFS="$(printf '\t')" read -r check_name state; do
    # The job only sets the loop-review status, which is checked here, and
    # its runs are cancelled as new review events arrive.
    [ "$check_name" != loop-review-verdict ] || continue
    case "$state" in
      SUCCESS|NEUTRAL|SKIPPED) ;;
      *) fail "Check \"$check_name\" is $state on the PR." ;;
    esac
  done <<CHECKS_EOF
$checks
CHECKS_EOF
fi

# CI files. The PR changes no gate workflow (loop-review.yml and every
# gate-workflow in GOAL.md) and no other CI system's config, and every
# workflow it adds or changes passes the same content checks as the hook.
# A workflow runs from the PR's branch before review, so the hook is the first
# guard and this is the second; the human's ruleset is the one that holds.
# gh prints an error body on stdout, so a failed read must not pass as an
# empty list: every page has to be a list of files.
head_file() { api -H "Accept: application/vnd.github.raw" "repos/$repo/contents/$1?ref=$head" 2>/dev/null; }
if pages_raw=$(api --paginate "repos/$repo/pulls/$number/files?per_page=100" 2>/dev/null) \
  && files=$(printf '%s' "$pages_raw" | jq -se 'if length > 0 and all(.[]; type == "array") then add else error("not a file list") end' 2>/dev/null); then
  while IFS="$(printf '\t')" read -r st f prev; do
    [ -n "$f" ] || continue
    for p in "$f" "$prev"; do
      [ -n "$p" ] || continue
      if printf '%s' "$p" | grep -Eq -- "$AL_OTHER_CI_RE"; then
        fail "The PR changes $p, another CI system's config. Only the human changes it."
      elif al_is_gate_path "$p"; then
        fail "The PR changes $p, a gate workflow. Only the human changes it."
      fi
    done
    if ! al_is_workflow_path "$f" || al_is_gate_path "$f"; then continue; fi
    [ "$st" != removed ] || continue
    patch=$(printf '%s' "$files" | jq -r --arg f "$f" 'first(.[] | select(.filename == $f)) | if .patch == null and (.changes // 1) > 0 then "\u0001" else (.patch // "") end')
    if [ "$patch" = "$(printf '\001')" ]; then
      fail "The PR changes $f, a workflow the API won't show a diff for. Ask the human to check it."
      continue
    fi
    added=$(printf '%s\n' "$patch" | sed -n 's/^+//p')
    # A file renamed or copied from outside the workflows folder is new as a
    # workflow, so it is judged whole, as the hook's push check does.
    case "$st" in renamed|copied)
      if ! al_is_workflow_path "$prev"; then
        st=added
        added=$(head_file "$f") || { fail "Couldn't read $f at the PR's head."; continue; }
      fi ;;
    esac
    case "$st" in
      added|copied) risks=$(printf '%s\n' "$added" | al_workflow_file_risks) ;;
      *) risks=$( { printf '%s\n' "$added" | al_workflow_risks
                   if printf '%s\n' "$patch" | grep -Eq '^-permissions:'; then
                     whole=$(head_file "$f") || whole=""
                     printf '%s\n' "$whole" | grep -Eq '^permissions:' || echo "removes its top-level permissions:"
                   fi; } ) ;;
    esac
    # A changed file, or one renamed within the folder, is judged by its new
    # lines: the rest is already on the base branch.
    while IFS= read -r r; do
      [ -n "$r" ] && fail "The PR's workflow $f $r. Ask the human."
    done <<RISK_EOF
$risks
RISK_EOF
  done <<FILES_EOF
$(printf '%s' "$files" | jq -r '.[] | [.status, .filename, (.previous_filename // "")] | @tsv')
FILES_EOF
else
  fail "Couldn't read the PR's changed files."
fi

# Main itself is green, or this PR is the fix for it: labelled main-fix, with
# every check and status that fails on main passing on the PR's head. The
# gate can't see the tracker, so the parent checks the task has the label too
# (LOOP.md step 9): anyone with access can label a PR.
main_fix=$(printf '%s' "$info" | jq -r '[(.labels // [])[].name] | index("main-fix") != null')
passed_on_pr=$(printf '%s' "$checks" | awk -F'\t' '$2 == "SUCCESS" { print $1 }')
# One name per line: matrix jobs like "test (ubuntu-latest, 20)" hold commas.
main_bad=""
# Both lists page, so a failure past the first page still counts.
if runs=$(api --paginate "repos/$repo/commits/$base/check-runs?per_page=100" --jq '
    .check_runs[] | select(.status == "completed" and ((.conclusion | IN("success", "neutral", "skipped")) | not)) | .name' 2>/dev/null); then
  main_bad=$runs
else
  fail "Couldn't read $base's checks."
fi
if statuses=$(api --paginate "repos/$repo/commits/$base/status?per_page=100" --jq '.statuses[] | select(.state == "failure" or .state == "error") | .context' 2>/dev/null); then
  main_bad=$(printf '%s\n%s\n' "$main_bad" "$statuses" | awk 'NF')
else
  fail "Couldn't read $base's commit statuses."
fi
join_lines() { awk 'NF { printf "%s%s", (n++ ? ", " : ""), $0 }'; }
if [ -n "$main_bad" ]; then
  if [ "$main_fix" = true ]; then
    not_fixed=$(printf '%s\n' "$main_bad" | while IFS= read -r bad_check; do
      printf '%s\n' "$passed_on_pr" | grep -qxF -- "$bad_check" || printf '%s\n' "$bad_check"
    done | join_lines)
    [ -z "$not_fixed" ] || fail "$base is red, and this main-fix PR hasn't passed: $not_fixed."
  else
    fail "$base is red: $(printf '%s\n' "$main_bad" | join_lines). Fix main first (LOOP.md: Watching main)."
  fi
fi

# The cold review's verdict.
if verdict=$("$HARNESS_DIR/review-verdict.sh" "$number" "$DIR" "$repo" 2>&1); then
  v=$(printf '%s' "$verdict" | jq -r '.verdict')
  b=$(printf '%s' "$verdict" | jq -r '.blocking')
  if [ "$v" != "ok to merge" ] || [ "$b" != 0 ]; then
    fail "The latest review says \"$v\" with $b blocking findings."
  fi
  if [ "$(printf '%s' "$verdict" | jq -r '.current')" != true ]; then
    fail "The latest review was on $(printf '%s' "$verdict" | jq -r '.commit'), and the PR's changes are different now. Run the cold review again."
  fi
else
  fail "$verdict"
fi

# Every thread resolved, across every page of threads: one count per page,
# summed. A failed or odd page leaves the count empty, so the gate refuses.
# shellcheck disable=SC2016
pages=$(api graphql --paginate -F owner="$owner" -F name="$name" -F number="$number" -f query='
  query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
    repository(owner: $owner, name: $name) {
      pullRequest(number: $number) {
        reviewThreads(first: 100, after: $endCursor) {
          nodes { isResolved }
          pageInfo { hasNextPage endCursor }
        }
      }
    }
  }' --jq '[.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not)] | length' 2>/dev/null) || pages=""
open_threads=$(printf '%s\n' "$pages" | awk 'NF { if ($0 !~ /^[0-9]+$/) bad = 1; s += $0; n++ } END { if (!bad && n) print s }')
case "$open_threads" in
  0) ;;
  ''|*[!0-9]*) fail "Couldn't read the PR's review threads." ;;
  *) fail "$open_threads review threads are unresolved. Each needs a fix or a follow-up task, then resolving." ;;
esac

# A merge that deploys waits for the human.
# Anything but a plain "no" counts as deploying, so a typo fails safe.
deploys=$(al_setting merging-deploys no | tr '[:upper:]' '[:lower:]')
may=$(al_setting may-merge-deploys no | tr '[:upper:]' '[:lower:]')
if [ "$deploys" != no ] && [ "$may" != yes ]; then
  fail "Merging deploys (GOAL.md: merging-deploys). Ask the human before this merge."
fi

if [ -n "$FAILS" ]; then
  printf '%s' "$FAILS" >&2
  exit 1
fi
echo "Merge gate passed for PR $number."
