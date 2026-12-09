#!/usr/bin/env bash
# Tests for the harness scripts. Needs git and jq; gh is faked.
# Usage: harness/tests/run.sh

set -u
TESTS_DIR=$(cd "$(dirname "$0")" && pwd)
HARNESS=$(cd "$TESTS_DIR/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/    /'; }

# --- a repo with a loop run ----------------------------------------------------

git init -q -b main "$WORK/origin.git" --bare
git init -q -b main "$WORK/repo"
REPO=$WORK/repo
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
git -C "$REPO" remote add origin "$WORK/origin.git"
git -C "$REPO" push -q origin main 2>/dev/null
git -C "$REPO" remote set-head origin main
git -C "$REPO" checkout -q -b loop/goal/task-1

RUN=$REPO/.git/loop/runs/goal
mkdir -p "$RUN"
cat > "$RUN/GOAL.md" <<'GOAL'
# Goal: test

## Harness
- deny: `npm run deploy` [inferred: package.json scripts]
- deny: prisma migrate deploy
- deny: `terraform apply [a-z]+`
- merging-deploys: no [answered]
GOAL
echo "$RUN" > "$REPO/.git/loop/active"

# hook <expected-exit> <description> <json> [args]
hook() {
  local want=$1 desc=$2 json=$3 out code
  shift 3
  out=$(printf '%s' "$json" | "$HARNESS/hard-stops.sh" "$@" 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi
}

bash_in() {
  jq -cn --arg c "$1" --arg d "${2:-$REPO}" --arg a "${3:-}" \
    '{hook_event_name:"PreToolUse", tool_name:"Bash", cwd:$d, tool_input:{command:$c}} + (if $a != "" then {agent_type:$a} else {} end)'
}
file_in() {
  jq -cn --arg t "$1" --arg p "$2" --arg d "$REPO" --arg a "${3:-}" \
    '{hook_event_name:"PreToolUse", tool_name:$t, cwd:$d, tool_input:{file_path:$p}} + (if $a != "" then {agent_type:$a} else {} end)'
}

# --- inactive: everything passes -----------------------------------------------------

mkdir -p "$WORK/plain"
git init -q -b main "$WORK/plain"
hook 0 "no loop run: push to main allowed" "$(bash_in 'git push origin main' "$WORK/plain")"
hook 0 "no loop run: .env read allowed" "$(file_in Read "$WORK/plain/.env" | jq -c --arg d "$WORK/plain" '.cwd=$d')"

# --- pushes -----------------------------------------------------------------------------

hook 0 "push own loop branch" "$(bash_in 'git push -u origin loop/goal/task-1')"
hook 0 "push current loop branch, no refspec" "$(bash_in 'git push')"
hook 0 "force-with-lease on loop branch" "$(bash_in 'git push --force-with-lease origin loop/goal/task-1')"
hook 2 "push to main" "$(bash_in 'git push origin main')"
hook 2 "push HEAD:main" "$(bash_in 'git push origin HEAD:refs/heads/main')"
hook 2 "push via -C" "$(bash_in "git -C $REPO push origin main")"
hook 2 "chained push to main" "$(bash_in 'npm test && git push origin main')"
hook 2 "force-push" "$(bash_in 'git push -f origin loop/goal/task-1')"
hook 2 "force-push with +refspec" "$(bash_in 'git push origin +loop/goal/task-1')"
hook 2 "force-with-lease off the prefix" "$(bash_in 'git push --force-with-lease origin feature/x')"
hook 2 "delete a non-loop branch" "$(bash_in 'git push origin --delete feature/x')"
hook 2 "delete via :ref" "$(bash_in 'git push origin :feature/x')"
hook 0 "delete a loop branch" "$(bash_in 'git push origin --delete loop/goal/task-0')"
hook 2 "push --all" "$(bash_in 'git push --all origin')"
hook 0 "a word containing push" "$(bash_in 'echo pushing it')"

# --- credentials and protected paths ----------------------------------------------------------

hook 2 "read .env" "$(file_in Read "$REPO/.env")"
hook 2 "read .env.local" "$(file_in Read "$REPO/.env.local")"
hook 0 "read .env.example" "$(file_in Read "$REPO/.env.example")"
hook 0 "read environment.ts" "$(file_in Read "$REPO/src/environment.ts")"
hook 2 "cat ~/.ssh key" "$(bash_in 'cat ~/.ssh/id_ed25519')"
hook 2 "cat .env" "$(bash_in 'cat .env')"
hook 0 "cp .env.example" "$(bash_in 'cp .env.example /tmp/x')"
hook 2 "edit a workflow" "$(file_in Edit "$REPO/.github/workflows/ci.yml")"
hook 0 "read a workflow" "$(file_in Read "$REPO/.github/workflows/ci.yml")"
hook 2 "write GOAL.md" "$(file_in Write "$RUN/GOAL.md")"
hook 0 "create another run's GOAL.md" "$(file_in Write "$REPO/.git/loop/runs/other/GOAL.md")"
hook 2 "rm the active marker" "$(bash_in "rm $REPO/.git/loop/active")"
hook 2 "write agent settings" "$(file_in Write "$REPO/.claude/settings.json")"
hook 2 "sed -i a workflow" "$(bash_in 'sed -i s/a/b/ .github/workflows/ci.yml')"
hook 0 "cat a workflow" "$(bash_in 'cat .github/workflows/ci.yml')"

# --- deny patterns from GOAL.md ----------------------------------------------------------------

hook 2 "deny: npm run deploy" "$(bash_in 'npm run deploy -- --prod')"
hook 2 "deny: prisma migrate deploy" "$(bash_in 'npx prisma migrate deploy')"
hook 0 "prisma migrate dev" "$(bash_in 'npx prisma migrate dev')"
hook 2 "deny: backticked regex with brackets" "$(bash_in 'terraform apply prod')"

# --- worktrees ---------------------------------------------------------------------------------

hook 0 "remove a loop worktree" "$(bash_in 'git worktree remove ../loop-goal-task-1')"
hook 2 "remove another worktree" "$(bash_in 'git worktree remove ../feature-x')"

# --- cold reviewer -----------------------------------------------------------------------------

hook 2 "reviewer edits" "$(file_in Edit "$REPO/src/a.ts" cold-reviewer)"
hook 0 "reviewer reads" "$(file_in Read "$REPO/src/a.ts" cold-reviewer)"
hook 2 "reviewer approves" "$(bash_in 'gh pr review 3 --approve' "$REPO" cold-reviewer)"
hook 2 "reviewer pushes" "$(bash_in 'git push' "$REPO" cold-reviewer)"
hook 0 "reviewer comments" "$(bash_in 'gh pr review 3 --comment -b x' "$REPO" cold-reviewer)"
hook 0 "author edits" "$(file_in Edit "$REPO/src/a.ts" author)"

# --- other tools' input shapes -------------------------------------------------------------------

hook 2 "codex apply_patch to a workflow" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/ci.yml\n@@\n-a\n+b\n*** End Patch"}}')"
hook 0 "codex apply_patch to source" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: src/a.ts\n@@\n-a\n+b\n*** End Patch"}}')"
hook 2 "cursor shell push to main" "$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeShellExecution", command:"git push origin main", cwd:$d}')" --cursor
hook 2 "cursor read .env" "$(jq -cn --arg d "$REPO" --arg p "$REPO/.env" '{hook_event_name:"beforeReadFile", file_path:$p, cwd:$d}')" --cursor
hook 0 "cursor MCP call with string input" "$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeMCPExecution", tool_name:"search", tool_input:"{\"q\":\"x\"}", cwd:$d}')" --cursor

out=$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeShellExecution", command:"git push origin main", cwd:$d}' | "$HARNESS/hard-stops.sh" --cursor 2>/dev/null)
if [ "$(printf '%s' "$out" | jq -r .permission)" = deny ]; then ok; else bad "cursor deny JSON" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeShellExecution", command:"ls", cwd:$d}' | "$HARNESS/hard-stops.sh" --cursor 2>/dev/null)
if [ "$(printf '%s' "$out" | jq -r .permission)" = allow ]; then ok; else bad "cursor allow JSON" "$out"; fi

# --- the merge gate, with gh faked ---------------------------------------------------------------

FAKE=$WORK/fake
mkdir -p "$FAKE/bin"
cat > "$FAKE/bin/gh" <<'GH'
#!/usr/bin/env bash
# Answers from files in $FAKE_GH: pr.json, reviews.json, behind, main-runs.json,
# main-status, threads.
case "$*" in
  *"pr view"*"--json reviews,comments"*) cat "$FAKE_GH/reviews.json" ;;
  *"pr view"*) cat "$FAKE_GH/pr.json" ;;
  *compare*) cat "$FAKE_GH/behind" ;;
  *check-runs*) jq -r '[.check_runs[] | select(.status == "completed" and ((.conclusion | IN("success", "neutral", "skipped")) | not)) | .name] | join(", ")' "$FAKE_GH/main-runs.json" ;;
  *"/status"*) cat "$FAKE_GH/main-status" ;;
  *graphql*) cat "$FAKE_GH/threads" ;;
  *) echo "fake gh: unhandled: $*" >&2; exit 1 ;;
esac
GH
chmod +x "$FAKE/bin/gh"
export FAKE_GH=$FAKE

good_state() {
  cat > "$FAKE/pr.json" <<'J'
{"number":7,"url":"https://github.com/o/r/pull/7","isDraft":false,"state":"OPEN","baseRefName":"main","headRefOid":"abc",
 "statusCheckRollup":[{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"},
                      {"__typename":"StatusContext","context":"loop-review","state":"SUCCESS"}]}
J
  cat > "$FAKE/reviews.json" <<'J'
{"reviews":[{"submittedAt":"2026-12-01T10:00:00Z","body":"x\n<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->"},
            {"submittedAt":"2026-12-01T12:00:00Z","body":"Summary\n<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 1} -->"}],
 "comments":[{"createdAt":"2026-12-01T11:00:00Z","body":"author reply"}]}
J
  echo 0 > "$FAKE/behind"
  echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"success"}]}' > "$FAKE/main-runs.json"
  echo success > "$FAKE/main-status"
  echo 0 > "$FAKE/threads"
}

gate() {
  local want=$1 desc=$2 out code
  out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "merge gate: $desc (exit $code, want $want)" "$out"; fi
}

good_state; gate 0 "all green"
good_state; echo 3 > "$FAKE/behind"; gate 1 "behind main"
good_state; jq '.isDraft=true' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "draft"
good_state; jq '.statusCheckRollup[0].conclusion="FAILURE"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "failed check"
good_state; jq '.statusCheckRollup[0].status="IN_PROGRESS"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "running check"
good_state; jq '.statusCheckRollup=[]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "no checks"
good_state; echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; gate 1 "main red"
good_state; echo 2 > "$FAKE/threads"; gate 1 "unresolved threads"
good_state; echo '{"reviews":[],"comments":[]}' > "$FAKE/reviews.json"; gate 1 "no verdict"
good_state; echo '{"reviews":[{"submittedAt":"2026-12-02T00:00:00Z","body":"<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 1, \"nonblocking\": 0} -->"}],"comments":[]}' > "$FAKE/reviews.json"; gate 1 "blocking findings"
good_state; echo '{"reviews":[{"submittedAt":"2026-12-02T00:00:00Z","body":"<!-- loop-review: {\"verdict\": \"ok\", \"blocking\": 0} -->"}],"comments":[]}' > "$FAKE/reviews.json"; gate 1 "malformed verdict"
good_state; sed -i.bak 's/merging-deploys: no/merging-deploys: yes/' "$RUN/GOAL.md"; gate 1 "merge deploys"
sed -i.bak 's/merging-deploys: yes/merging-deploys: Yes, via the deploy job/' "$RUN/GOAL.md"; gate 1 "merge deploys, loose wording"
printf -- '- may-merge-deploys: yes [answered]\n' >> "$RUN/GOAL.md"; gate 0 "merge deploys, allowed"

# The hook runs the gate on a merge command.
good_state
out=$(bash_in 'gh pr merge 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 0 ]; then ok; else bad "hook: merge allowed when gate passes (exit $code)" "$out"; fi
echo 1 > "$FAKE/threads"
out=$(bash_in 'gh pr merge 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: merge refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"mcp__github__merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: MCP merge refused when gate fails (exit $code)" "$out"; fi

# --- no jq while a loop is active: fail closed -----------------------------------------------------

NOJQ=$WORK/nojq
mkdir -p "$NOJQ"
for tool in bash git cat head sed grep dirname mktemp; do
  src=$(command -v "$tool") && ln -s "$src" "$NOJQ/$tool"
done
out=$(printf '{"cwd":"%s","tool_name":"Bash","tool_input":{"command":"ls"}}' "$REPO" | PATH="$NOJQ" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "no jq: fail closed (exit $code)" "$out"; fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
