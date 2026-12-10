#!/usr/bin/env bash
# Prints the repo host's side of the STATUS block (LOOP.md: Starting a run)
# from live data, and exits 0 when that side is done.
#
# Done here means: no open PR on a loop branch, and the main branch's latest
# commit has no failed or running checks. The tracker's side (every task
# merged or cancelled by a decision, no decision open, none in flight) and
# the goal's "Done when" checks stay with the agent, which adds them to the
# STATUS block.
#
# Usage: loop-status.sh [repo-dir]. Exit 0 when done, 1 when not, 2 on error.
# Needs: gh, signed in; jq.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

DIR=${1:-$PWD}
for tool in gh jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "loop-status: $tool is not installed" >&2; exit 2; }
done
cd "$DIR" || exit 2
al_find_run_dir "$DIR" || true
prefix=$(al_setting branch-prefix "loop/")
main=$(al_setting main-branch "")
if [ -z "$main" ]; then
  main=$(gh repo view --json defaultBranchRef --jq '.defaultBranchRef.name' 2>/dev/null)
  [ -n "$main" ] || main=main
fi

done=1

echo "STATUS $(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo
echo "\$ main branch ($main) checks"
if runs=$(gh api "repos/{owner}/{repo}/commits/$main/check-runs?per_page=100" --jq '.check_runs[] | "\(.name)\t\(.status)\t\(.conclusion // "-")"' 2>&1); then
  if [ -z "$runs" ]; then
    echo "  (no checks)"
  else
    printf '%s\n' "$runs" | sed 's/^/  /'
    if printf '%s\n' "$runs" | awk -F'\t' '$2 != "completed" || ($3 != "success" && $3 != "neutral" && $3 != "skipped") { bad = 1 } END { exit !bad }'; then
      done=0
    fi
  fi
else
  echo "  error: $runs"
  exit 2
fi

echo
echo "\$ open PRs on $prefix branches"
if prs=$(gh pr list --state open --limit 100 --json number,headRefName,isDraft,title --jq ".[] | select(.headRefName | startswith(\"$prefix\")) | \"#\(.number)\t\(.headRefName)\t\(if .isDraft then \"draft\" else \"ready\" end)\t\(.title)\"" 2>&1); then
  if [ -z "$prs" ]; then
    echo "  (none)"
  else
    printf '%s\n' "$prs" | sed 's/^/  /'
    done=0
  fi
else
  echo "  error: $prs"
  exit 2
fi

echo
echo "\$ PRs merged from $prefix branches (latest 20)"
gh pr list --state merged --limit 100 --json number,headRefName,mergedAt,title \
  --jq "[.[] | select(.headRefName | startswith(\"$prefix\"))][:20][] | \"#\(.number)\t\(.mergedAt)\t\(.title)\"" 2>/dev/null | sed 's/^/  /'

echo
if [ "$done" = 1 ]; then
  echo "Repo host: done. Check the tracker and the Done when list before calling the goal done."
  exit 0
fi
echo "Repo host: not done."
exit 1
