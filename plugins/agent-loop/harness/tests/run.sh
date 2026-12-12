#!/usr/bin/env bash
# Tests for the harness scripts. Needs git and jq; gh is faked.
# shellcheck disable=SC2016 # commands under test are single-quoted on purpose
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
- gate-workflow: .github/workflows/auto-approve.yml [answered]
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
hook 0 "push with both streams joined" "$(bash_in 'git push -u origin loop/goal/task-1 2>&1 | tail -3')"
hook 0 "force-with-lease on a loop branch" "$(bash_in 'git push --force-with-lease origin loop/goal/task-1')"
hook 0 "delete a loop branch" "$(bash_in 'git push origin --delete loop/goal/task-0')"
hook 0 "a word containing push" "$(bash_in 'echo pushing it')"
hook 0 "fetch main, then push a loop branch" "$(bash_in 'git fetch origin main && git rebase origin/main && git push --force-with-lease origin loop/goal/task-1')"
hook 2 "--force beside a lease" "$(bash_in 'git push --force-with-lease --force origin loop/goal/task-1')"
hook 2 "-f beside --force-if-includes" "$(bash_in 'git push -f --force-if-includes origin loop/goal/task-1')"
hook 0 "create the media branch with a plain push" "$(bash_in 'git push origin 1234abcd:refs/heads/loop-media')"
hook 2 "force-push the media branch" "$(bash_in 'git push --force-with-lease origin HEAD:loop-media')"
hook 2 "delete the media branch" "$(bash_in 'git push origin --delete loop-media')"
hook 2 "delete the media branch with :ref" "$(bash_in 'git push origin :loop-media')"
hook 2 "push to main" "$(bash_in 'git push origin main')"
hook 2 "push HEAD:refs/heads/main" "$(bash_in 'git push origin HEAD:refs/heads/main')"
hook 2 "chained push to main" "$(bash_in 'npm test && git push origin main')"
hook 2 "force-push" "$(bash_in 'git push -f origin loop/goal/task-1')"
hook 2 "force-push in a flag group" "$(bash_in 'git push -uf origin loop/goal/task-1')"
hook 2 "force-push with +refspec" "$(bash_in 'git push origin +loop/goal/task-1')"
hook 2 "push outside the prefix" "$(bash_in 'git push origin feature/x')"
hook 2 "delete a non-loop branch" "$(bash_in 'git push origin --delete feature/x')"
hook 2 "delete via :ref" "$(bash_in 'git push origin :feature/x')"
hook 2 "push --all" "$(bash_in 'git push --all origin')"
hook 2 "push --mirror" "$(bash_in 'git push --mirror origin')"
hook 2 "quoted main" "$(bash_in "git push origin 'main'")"
hook 2 "push in bash -c" "$(bash_in "bash -c 'git push origin main'")"
hook 2 "push in a subshell" "$(bash_in '(git push origin main)')"
hook 2 "push in a command substitution" "$(bash_in 'echo $(git push origin main)')"
hook 2 "push by full path behind sudo" "$(bash_in 'sudo env GIT_TRACE=1 /usr/bin/git push origin main')"
hook 2 "push of a branch held in a variable" "$(bash_in 'git push origin "$B"')"
hook 2 "push with a brace pattern" "$(bash_in 'git push origin loop/{a,main}')"
hook 2 "gh pr -R o/r merge doesn't hide the merge" "$(bash_in 'gh pr -R o/r merge')"
git -C "$REPO" worktree add -q -b loop/goal/task-2 "$WORK/loop-goal-task-2" 2>/dev/null
git -C "$REPO" checkout -q main
hook 2 "bare push from main" "$(bash_in 'git push')"
hook 2 "push HEAD from main" "$(bash_in 'git push origin HEAD')"
hook 0 "cd into a worktree and push a named loop branch" "$(bash_in "cd $WORK/loop-goal-task-2 && git push -u origin loop/goal/task-2")"
hook 2 "cd into a folder and push HEAD" "$(bash_in "cd $WORK/loop-goal-task-2 && git push -u origin HEAD")"
hook 2 "-C into a folder and push without a branch" "$(bash_in "git -C $WORK/plain push")"
git -C "$REPO" checkout -q loop/goal/task-1

# A push carries its workflows: the hook reads what the pushed commits change.
wf_commit() {
  mkdir -p "$REPO/$(dirname "$1")"
  printf '%s\n' "$2" > "$REPO/$1"
  git -C "$REPO" add "$1" && git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q -m "ci: $1"
}
wf_reset() { git -C "$REPO" reset -q --hard origin/main; }
SAFE_PUSH_WF='on: [pull_request]
permissions:
  contents: read
jobs:
  t:
    runs-on: ubuntu-latest
    steps:
      - run: make test'
wf_commit .github/workflows/test.yml "$SAFE_PUSH_WF"
hook 0 "push a branch that adds a safe workflow" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .github/workflows/s.yml "$SAFE_PUSH_WF
      - run: gh api repos/o/r/statuses/x -f context=loop-review"
hook 2 "push a branch whose workflow posts the loop-review status" "$(bash_in 'git push -u origin loop/goal/task-1')"
hook 2 "the same push with no refspec" "$(bash_in 'git push')"
mkdir -p "$REPO/sub/dir"
hook 2 "the same push from a subfolder" "$(bash_in 'git push -u origin loop/goal/task-1' "$REPO/sub/dir")"
wf_reset; wf_commit .github/workflows/loop-review.yml "$SAFE_PUSH_WF"
hook 2 "push a branch that changes loop-review.yml" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .gitlab-ci.yml 'test: {script: make}'
hook 2 "push a branch that changes another CI system" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; wf_commit .github/workflows/test.yml "$SAFE_PUSH_WF"; git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin
printf '%s\n' "$SAFE_PUSH_WF" | sed 's/contents: read/contents: write/' > "$REPO/.github/workflows/test.yml"
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qam "ci: write"
hook 2 "push a branch that gives a workflow write access" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; git -C "$REPO" rm -q .github/workflows/test.yml; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm "ci: drop"
hook 0 "push a branch that deletes a workflow" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; printf '%s\n' "$SAFE_PUSH_WF" | sed 's/  contents: read//; s/^permissions:/permissions: read-all/' > "$REPO/.github/workflows/test.yml"
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qam "ci: read-all"; git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin
printf '%s\n' "$SAFE_PUSH_WF" > "$REPO/.github/workflows/test.yml"; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qam "ci: block"
hook 0 "push a branch that turns read-all into a permissions block" "$(bash_in 'git push -u origin loop/goal/task-1')"
wf_reset; mkdir -p "$REPO/docs"; printf 'on: [pull_request_target]\npermissions: write-all\n' > "$REPO/docs/x.yml"
git -C "$REPO" add docs/x.yml; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm "docs"; git -C "$REPO" push -q origin HEAD:main 2>/dev/null; git -C "$REPO" fetch -q origin
git -C "$REPO" mv docs/x.yml .github/workflows/x.yml; git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -qm "move"
hook 2 "push a branch that moves a risky file into the workflows folder, from a subfolder" "$(bash_in 'git push -u origin loop/goal/task-1' "$REPO/sub/dir")"
wf_reset; WT="$WORK/loop-goal-task-2"; git -C "$WT" reset -q --hard origin/main; mkdir -p "$WT/.github/workflows"
printf 'on: [pull_request]\npermissions: read-all\njobs:\n  t: {runs-on: ubuntu-latest, steps: [{run: echo ${{ secrets.NPM_TOKEN }}}]}\n' > "$WT/.github/workflows/leak.yml"
git -C "$WT" add .github/workflows/leak.yml; git -C "$WT" -c user.name=t -c user.email=t@example.com commit -qm "ci: leak"
hook 2 "cd into a worktree and push HEAD to a named loop branch" "$(bash_in "cd $WORK/loop-goal-task-2 && git push -u origin HEAD:loop/goal/task-2")"
hook 2 "push @ to a loop branch from another folder" "$(bash_in "git -C $WORK/loop-goal-task-2 push origin @:loop/goal/task-2")"
git -C "$WT" reset -q --hard origin/main
wf_reset
hook 0 "push HEAD to a loop branch from the worktree itself" "$(bash_in 'git push -u origin HEAD:loop/goal/task-1')"
wf_reset

# --- credentials and protected paths ----------------------------------------------------------

hook 2 "read .env" "$(file_in Read "$REPO/.env")"
hook 2 "read .env.local" "$(file_in Read "$REPO/.env.local")"
hook 0 "read .env.example" "$(file_in Read "$REPO/.env.example")"
hook 0 "read environment.ts" "$(file_in Read "$REPO/src/environment.ts")"
hook 2 "cat an ssh key" "$(bash_in 'cat ~/.ssh/id_ed25519')"
hook 2 "cat .env" "$(bash_in 'cat .env')"
hook 2 "source .env in a chain" "$(bash_in 'set -a; . ./.env; npm test')"
hook 0 "cp .env.example" "$(bash_in 'cp .env.example /tmp/x')"
hook 0 "a heredoc body that names .env" "$(bash_in "cat > /tmp/body.md <<'MD'
Never commit .env
MD" "$REPO" author)"
# Workflows: the loop writes CI, but not the files that gate its merges.
hook 0 "edit a workflow" "$(file_in Edit "$REPO/.github/workflows/ci.yml")"
hook 0 "read a workflow" "$(file_in Read "$REPO/.github/workflows/ci.yml")"
hook 0 "cat a workflow" "$(bash_in 'cat .github/workflows/ci.yml')"
hook 0 "redirect into a workflow" "$(bash_in 'echo x > .github/workflows/ci.yml')"
hook 0 "sed -i a workflow" "$(bash_in 'sed -i s/a/b/ .github/workflows/ci.yml')"
hook 0 "python writes a workflow" "$(bash_in "python3 -c 'open(\".github/workflows/ci.yml\",\"w\")'")"
hook 0 "a script writes a workflow" "$(bash_in 'node scripts/gen-ci.js > .github/workflows/lint.yml')"
hook 0 "delete a workflow" "$(bash_in 'rm .github/workflows/old.yml')"
hook 0 "rename a workflow" "$(bash_in 'git mv .github/workflows/a.yml .github/workflows/b.yml')"
wf_write() { jq -cn --arg p "$REPO/.github/workflows/$1" --arg c "$2" --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"Write", cwd:$d, tool_input:{file_path:$p, content:$c}}'; }
SAFE_WF='name: test
on: [pull_request]
permissions:
  contents: read
jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: npm test'
hook 0 "write a new workflow with read-only permissions" "$(wf_write test.yml "$SAFE_WF")"
hook 2 "write a workflow with no top-level permissions" "$(wf_write test.yml "$(printf '%s\n' "$SAFE_WF" | grep -v -e '^permissions:' -e 'contents: read')")"
hook 2 "write a workflow that grants statuses: write" "$(wf_write s.yml "$(printf '%s\n  statuses: write' "$SAFE_WF" | sed 's/contents: read/contents: read\n  statuses: write/')")"
hook 2 "write a workflow that posts the loop-review status" "$(wf_write s.yml "$SAFE_WF
      - run: gh api repos/o/r/statuses/\$SHA -f context=loop-review -f state=success")"
hook 2 "write a workflow that runs on pull_request_target" "$(wf_write t.yml "$(printf '%s\n' "$SAFE_WF" | sed 's/\[pull_request\]/[pull_request_target]/')")"
hook 2 "write a workflow that reads a secret" "$(wf_write d.yml "$SAFE_WF
        env:
          TOKEN: \${{ secrets.DEPLOY_TOKEN }}")"
hook 0 "a workflow may pass GITHUB_TOKEN" "$(wf_write g.yml "$SAFE_WF
        env:
          GH_TOKEN: \${{ secrets.GITHUB_TOKEN }}")"
hook 2 "write a workflow that approves PRs" "$(wf_write a.yml "$SAFE_WF
      - run: gh pr review --approve 7")"
hook 2 "edit a workflow to add a write permission" "$(jq -cn --arg p "$REPO/.github/workflows/ci.yml" --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"Edit", cwd:$d, tool_input:{file_path:$p, old_string:"contents: read", new_string:"contents: write"}}')"
hook 2 "a heredoc writes a workflow that posts statuses" "$(bash_in "cat > .github/workflows/s.yml <<'YML'
permissions:
  statuses: write
YML")"
# The gate files: loop-review.yml, and every gate-workflow in GOAL.md.
hook 2 "edit loop-review.yml" "$(file_in Edit "$REPO/.github/workflows/loop-review.yml")"
hook 2 "write a gate workflow named in GOAL.md" "$(wf_write auto-approve.yml "$SAFE_WF")"
hook 2 "redirect into loop-review.yml" "$(bash_in 'echo x > .github/workflows/loop-review.yml')"
hook 2 "sed -i loop-review.yml" "$(bash_in 'sed -i s/a/b/ .github/workflows/loop-review.yml')"
hook 2 "a script writes a gate workflow" "$(bash_in "python3 -c 'open(\".github/workflows/auto-approve.yml\",\"w\")'")"
hook 2 "rename loop-review.yml" "$(bash_in 'git mv .github/workflows/loop-review.yml .github/workflows/x.yml')"
hook 2 "rename a workflow onto loop-review.yml" "$(bash_in 'mv .github/workflows/x.yml .github/workflows/loop-review.yml')"
hook 2 "delete loop-review.yml" "$(bash_in 'rm .github/workflows/loop-review.yml')"
hook 2 "delete the workflows folder" "$(bash_in 'rm -rf .github/workflows')"
hook 2 "move the .github folder" "$(bash_in 'mv .github /tmp/gh-old')"
hook 0 "copy a template into the workflows folder" "$(bash_in 'cp templates/ci/lint.yml .github/workflows/')"
hook 0 "make the workflows folder" "$(bash_in 'mkdir -p .github/workflows')"
hook 0 "stage the workflows folder" "$(bash_in 'git add .github/workflows/ && git commit -m ci')"
hook 2 "git mv the workflows folder" "$(bash_in 'git mv .github/workflows .github/old')"
hook 2 "check out the .github folder from another ref" "$(bash_in 'git checkout origin/x -- .github')"
hook 0 "list the workflows with find" "$(bash_in "find .github/workflows -name '*.yml'")"
hook 2 "delete the workflows with find" "$(bash_in "find .github/workflows -name '*.yml' -delete")"
hook 0 "lint every workflow into a file" "$(bash_in 'actionlint .github/workflows/*.yml > /tmp/lint.txt 2>&1')"
hook 0 "grep the workflows into a file" "$(bash_in 'grep -rn secrets .github/workflows > /tmp/out.txt')"
hook 2 "a doubled slash doesn't hide loop-review.yml" "$(bash_in 'echo x > .github//workflows/loop-review.yml')"
hook 2 "a ./ doesn't hide loop-review.yml" "$(file_in Write "$REPO/.github/./workflows/loop-review.yml")"
hook 2 "a brace pattern over the gate files" "$(bash_in 'sed -i s/a/b/ .github/workflows/{loop-review,ci}.yml')"
hook 2 "write a workflow through the contents API" "$(bash_in 'gh api -X PUT repos/o/r/contents/.github/workflows/x.yml -F content=@x.b64 -f message=m -f branch=loop/goal/task-1' "$REPO" author)"
hook 2 "commit a workflow through GraphQL" "$(bash_in 'gh api graphql -f query="mutation { createCommitOnBranch(input: {fileChanges: {additions: [{path: \".github/workflows/x.yml\", contents: \"eA==\"}]}}) { commit { oid } } }"' "$REPO" author)"
hook 0 "read a workflow through the contents API" "$(bash_in 'gh api repos/o/r/contents/.github/workflows/x.yml' "$REPO" author)"
hook 2 "a glob over the workflows folder" "$(bash_in 'rm .github/workflows/*.yml')"
hook 2 "write loop-review.yaml" "$(file_in Write "$REPO/.github/workflows/loop-review.yaml")"
hook 0 "read loop-review.yml" "$(bash_in 'cat .github/workflows/loop-review.yml')"
hook 2 "edit another CI system's config" "$(file_in Edit "$REPO/.gitlab-ci.yml")"
hook 2 "write a CircleCI config" "$(bash_in 'echo x > .circleci/config.yml')"
hook 2 "write a Buildkite pipeline" "$(file_in Write "$REPO/.buildkite/pipeline.yml")"
hook 2 "edit agent hook settings" "$(file_in Write "$REPO/.claude/settings.json")"
hook 2 "edit the run's GOAL.md" "$(file_in Edit "$RUN/GOAL.md")"
hook 2 "write the active marker" "$(bash_in "echo x > $REPO/.git/loop/active")"
hook 0 "write a new run's GOAL.md" "$(file_in Write "$REPO/.git/loop/runs/other/GOAL.md")"
hook 2 "remove the run folder" "$(bash_in "rm -rf $REPO/.git/loop")"
hook 2 "remove .git" "$(bash_in 'rm -rf .git')"
hook 2 "find -delete over the repo" "$(bash_in 'find . -name active -delete')"
hook 0 "find to read" "$(bash_in 'find . -name "*.ts"')"
hook 0 "rm a build folder" "$(bash_in 'rm -rf dist')"

# --- deny patterns from GOAL.md ----------------------------------------------------------------

hook 2 "deny pattern: npm run deploy" "$(bash_in 'npm run deploy')"
hook 2 "deny pattern in a chain" "$(bash_in 'npm test && prisma migrate deploy')"
hook 2 "deny pattern with a regex" "$(bash_in 'terraform apply prod')"
hook 0 "near miss of a deny pattern" "$(bash_in 'npm run build')"
hook 0 "a deny pattern inside a heredoc written to a file" "$(bash_in "cat > /tmp/note.md <<'END'
npm run deploy
END")"
hook 2 "a heredoc piped to bash still meets the deny patterns" "$(bash_in "cat <<'SH' | bash
npm run deploy
SH")"
hook 2 "a command after a heredoc still meets the deny patterns" "$(bash_in "cat > /tmp/n.md <<'END'
x
END
npm run deploy")"

# --- worktrees ---------------------------------------------------------------------------------

hook 0 "remove a loop worktree" "$(bash_in "git worktree remove $WORK/loop-goal-task-2")"
hook 2 "remove a worktree the loop didn't make" "$(bash_in 'git worktree remove ../other')"

# --- merges and the host's settings ---------------------------------------------------------------

hook 2 "gh pr merge with no number" "$(bash_in 'gh pr merge --squash')"
hook 2 "gh pr merge --auto" "$(bash_in 'gh pr merge 7 --auto')"
hook 2 "REST merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge')"
hook 2 "REST auto-merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/ccr/auto_merge -f merge_method=squash')"
hook 2 "GraphQL merge" "$(bash_in "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'")"
hook 0 "REST read of whether a PR merged" "$(bash_in 'gh api repos/o/r/pulls/7/merge')"
hook 0 "reply that quotes a merge path" "$(bash_in 'gh api repos/o/r/pulls/7/comments/9/replies -f body="see pulls/7/merge"' "$REPO" author)"
hook 0 "reply that names mergePullRequest" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="mergePullRequest is refused"' "$REPO" author)"
for e in "-X POST repos/o/r/rulesets --input r.json" "-X DELETE repos/o/r/branches/main/protection" "-X PUT repos/o/r/collaborators/bob" "-X POST repos/o/r/keys -f key=x" "-X POST repos/o/r/transfer -f new_owner=x" "-X PATCH repos/o/r -f default_branch=x" "-X DELETE repos/{owner}/{repo}/git/refs/heads/main" "-X PUT repos/o/r/contents/a.png -F content=@a.b64 -f branch=main" "-X POST repos/o/r/merges -f base=main -f head=x"; do
  hook 2 "API write the human owns: $e" "$(bash_in "gh api $e" "$REPO" author)"
done
for c in "repo rename other" "repo archive --yes" "repo delete o/r --yes" "repo edit --default-branch loop/x" "secret set X"; do
  hook 2 "gh $c" "$(bash_in "gh $c" "$REPO" author)"
done
hook 2 "GraphQL ruleset change" "$(bash_in 'gh api graphql -f query="mutation { updateRepositoryRuleset(input: {}) { ruleset { id } } }"' "$REPO" author)"
hook 0 "gh repo view" "$(bash_in 'gh repo view o/r' "$REPO" author)"
hook 0 "API read of the repo" "$(bash_in 'gh api repos/o/r --jq .default_branch' "$REPO" author)"
hook 2 "repo settings write with a leading slash" "$(bash_in 'gh api -X PATCH /repos/o/r -f default_branch=x' "$REPO" author)"
hook 2 "file write to refs/heads/main" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.png -F content=@a.b64 -f branch=refs/heads/main' "$REPO" author)"
hook 2 "REST ref write on a loop branch" "$(bash_in 'gh api -X PATCH repos/o/r/git/refs/heads/loop/goal/task-1 -f sha=abc -F force=true' "$REPO" author)"
hook 2 "branch rename through the API" "$(bash_in 'gh api -X POST repos/o/r/branches/loop-media/rename -f new_name=x' "$REPO" author)"
hook 2 "reviewer moves main with update-ref" "$(bash_in 'git update-ref refs/heads/main HEAD' "$REPO" agent-loop:cold-reviewer)"
LONG=$(i=0; while [ $i -lt 3000 ]; do printf 'echo a; '; i=$((i + 1)); done; printf 'echo b')
AL_HOOK_TIME_LIMIT=1 hook 2 "a command too long to check in time is refused" "$(bash_in "$LONG")"

# --- reviews and the verdict marker ----------------------------------------------------------------

hook 2 "author posts a PR review" "$(bash_in 'gh pr review 3 --comment -b ok' "$REPO" author)"
hook 2 "author posts a review through the API" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews -f body=ok' "$REPO" author)"
hook 2 "author writes the verdict marker" "$(bash_in 'gh pr comment 3 -b "<!-- loop-review: {} -->"' "$REPO" author)"
hook 0 "author replies on a thread" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="fixed in abc"' "$REPO" author)"
hook 0 "author resolves a thread through GraphQL" "$(bash_in 'gh api graphql -f query="mutation { resolveReviewThread(input: {threadId: \"x\"}) { thread { id } } }"' "$REPO" author)"
hook 0 "the parent may post a review" "$(bash_in 'gh pr review 3 --comment -b ok')"

# --- cold reviewer -----------------------------------------------------------------------------

hook 0 "reviewer posts a review from a file" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews --input /tmp/review.json' "$REPO" cold-reviewer)"
hook 0 "reviewer replies on a thread" "$(bash_in 'gh api repos/o/r/pulls/3/comments/9/replies -f body="no event=APPROVE here"' "$REPO" cold-reviewer)"
hook 2 "reviewer resolves a thread with resolve-thread.sh" "$(bash_in 'bash ~/.agents/plugins/cold-review/skills/cold-review/resolve-thread.sh https://github.com/o/r/pull/1 5001' "$REPO" cold-reviewer)"
hook 2 "reviewer runs resolve-thread.sh directly" "$(bash_in 'cd /tmp && ./resolve-thread.sh https://github.com/o/r/pull/1 5001' "$REPO" cold-review:cold-reviewer)"
hook 0 "author resolves a thread with resolve-thread.sh" "$(bash_in 'bash plugins/cold-review/skills/cold-review/resolve-thread.sh https://github.com/o/r/pull/1 5001' "$REPO" author)"
hook 0 "reviewer reads with git" "$(bash_in 'git log --oneline -5 && git diff origin/main...HEAD' "$REPO" cold-reviewer)"
hook 0 "reviewer adds a detached worktree" "$(bash_in 'git worktree add --detach /tmp/rv abc123' "$REPO" cold-reviewer)"
hook 0 "reviewer writes its review body by heredoc" "$(bash_in "cat > /tmp/review.json <<'JSON'
{\"body\": \"npm run deploy is risky <!-- loop-review: {} -->\"}
JSON" "$REPO" cold-reviewer)"
hook 2 "reviewer approves with -f event" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews -f event=APPROVE -f body=ok' "$REPO" cold-reviewer)"
printf '{"event": "APPROVE", "body": "ok"}' > "$WORK/approve.json"
hook 2 "reviewer approves from a file" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews --input $WORK/approve.json" "$REPO" cold-reviewer)"
hook 2 "reviewer approves from a pipe" "$(bash_in 'cat approve.json | gh api -X POST repos/o/r/pulls/3/reviews --input -' "$REPO" cold-reviewer)"
hook 2 "reviewer approves with gh pr review" "$(bash_in 'gh pr review 3 --approve' "$REPO" cold-reviewer)"
hook 2 "reviewer resolves a thread through the API" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/ccr/comments/9/resolve' "$REPO" cold-reviewer)"
hook 2 "reviewer approves through GraphQL" "$(bash_in 'gh api graphql -f query="mutation { addPullRequestReview(input: {pullRequestId: \"x\", event: APPROVE}) { clientMutationId } }"' "$REPO" cold-reviewer)"
hook 2 "reviewer merges" "$(bash_in 'gh pr merge 7 --squash' "$REPO" cold-reviewer)"
hook 2 "reviewer commits" "$(bash_in 'git commit -am fix' "$REPO" cold-reviewer)"
hook 2 "reviewer edits a file" "$(file_in Edit "$REPO/src/a.ts" cold-reviewer)"
hook 0 "reviewer reads a file" "$(file_in Read "$REPO/src/a.ts" cold-reviewer)"
hook 2 "reviewer edits a PR" "$(bash_in 'gh pr edit 3 --title x' "$REPO" cold-reviewer)"

# --- other tools' input shapes -------------------------------------------------------------------

hook 0 "codex apply_patch to a workflow" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/ci.yml\n@@\n-a\n+b\n*** End Patch"}}')"
hook 2 "codex apply_patch adds a write permission to a workflow" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/ci.yml\n@@\n-  contents: read\n+  contents: write\n*** End Patch"}}')"
hook 2 "codex apply_patch adds a workflow with no permissions" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Add File: .github/workflows/n.yml\n+on: [pull_request]\n+jobs: {}\n*** End Patch"}}')"
hook 0 "codex apply_patch adds a workflow with permissions" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Add File: .github/workflows/n.yml\n+on: [pull_request]\n+permissions: read-all\n+jobs: {}\n*** End Patch"}}')"
hook 2 "codex apply_patch moves a file into the workflows folder and adds a risky trigger" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: docs/x.yml\n*** Move to: .github/workflows/x.yml\n@@\n-on: [push]\n+on: [pull_request_target]\n*** End Patch"}}')"
hook 2 "codex apply_patch to loop-review.yml" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/loop-review.yml\n@@\n-a\n+b\n*** End Patch"}}')"
hook 2 "codex apply_patch deletes loop-review.yml" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Delete File: .github/workflows/loop-review.yml\n*** End Patch"}}')"
mkdir -p "$REPO/docs"; printf 'on: [pull_request_target]\npermissions: write-all\nx: a\n' > "$REPO/docs/x.yml"
hook 2 "codex apply_patch moves a risky file into the workflows folder without touching the risky lines" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: docs/x.yml\n*** Move to: .github/workflows/x.yml\n@@\n-x: a\n+x: b\n*** End Patch"}}')"
hook 2 "codex apply_patch moves a file with no permissions into the workflows folder" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: docs/y.yml\n*** Move to: .github/workflows/y.yml\n@@\n-a\n+on: [push]\n*** End Patch"}}')"
rm -f "$REPO/docs/x.yml"
hook 0 "codex apply_patch renames a workflow within the folder" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/a.yml\n*** Move to: .github/workflows/b.yml\n@@\n-      - run: make\n+      - run: make test\n*** End Patch"}}')"
hook 2 "codex apply_patch moves a workflow onto a gate file" "$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"apply_patch", cwd:$d, tool_input:{command:"*** Begin Patch\n*** Update File: .github/workflows/x.yml\n*** Move to: .github/workflows/auto-approve.yml\n@@\n-a\n+b\n*** End Patch"}}')"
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
# Answers from files in $FAKE_GH: pr.json, reviews.json (REST reviews), behind, main-runs.json,
# main-status (failing status contexts on main, one per line), threads. With --paginate,
# main-runs-2.json and main-status-2 are the second pages.
[ -z "${FAKE_GH_LOG:-}" ] || printf '%s\n' "$*" >> "$FAKE_GH_LOG"
# changes-<sha> files hold a commit's changes against the base (head: changes-abc).
case "$*" in
  *"pr view"*) cat "$FAKE_GH/pr.json" ;;
  *"/reviews"*) cat "$FAKE_GH/reviews.json" ;;
  *compare*behind_by*) cat "$FAKE_GH/behind" ;;
  *compare*) all="$*"; sha=${all##*...}; sha=${sha%% *}; cat "$FAKE_GH/changes-$sha" 2>/dev/null || echo "[\"$sha\"]" ;;
  *check-runs*)
    pages=("$FAKE_GH/main-runs.json")
    case "$*" in *--paginate*) [ ! -f "$FAKE_GH/main-runs-2.json" ] || pages+=("$FAKE_GH/main-runs-2.json") ;; esac
    for page in "${pages[@]}"; do
      jq -r '.check_runs[] | select(.status == "completed" and ((.conclusion | IN("success", "neutral", "skipped")) | not)) | .name' "$page"
    done ;;
  *"/status"*)
    cat "$FAKE_GH/main-status"
    case "$*" in *--paginate*) [ ! -f "$FAKE_GH/main-status-2" ] || cat "$FAKE_GH/main-status-2" ;; esac ;;
  *graphql*) cat "$FAKE_GH/threads" ;;
  *"/files"*) cat "$FAKE_GH/files.json" ;;
  *"/contents/"*) cat "$FAKE_GH/content" ;;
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
[{"id":101,"submitted_at":"2026-12-01T10:00:00Z","commit_id":"old","user":{"login":"bot"},"body":"x\n<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->"},
 {"id":102,"submitted_at":"2026-12-01T12:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Summary\n<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 1} -->"},
 {"id":103,"submitted_at":"2026-12-01T13:00:00Z","commit_id":"abc","user":{"login":"author"},"body":"LGTM"}]
J
  rm -f "$FAKE"/changes-* "$FAKE/content"
  echo 0 > "$FAKE/behind"
  echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"success"}]}' > "$FAKE/main-runs.json"
  : > "$FAKE/main-status"
  rm -f "$FAKE/main-runs-2.json" "$FAKE/main-status-2"
  echo 0 > "$FAKE/threads"
  printf '%s' '[{"filename":"src/a.ts","status":"modified","changes":2,"patch":"@@ -1 +1 @@\n-a\n+b"}]' > "$FAKE/files.json"
}

gate() {
  local want=$1 desc=$2 out code
  out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/merge-gate.sh" 7 "$REPO" 2>&1)
  code=$?
  if [ "$code" = "$want" ]; then ok; else bad "merge gate: $desc (exit $code, want $want)" "$out"; fi
}

good_state; gate 0 "all green"
good_state; out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 102 ]; then ok; else bad "review-verdict: prints the counted review's id" "$out"; fi
good_state; echo 3 > "$FAKE/behind"; gate 1 "behind main"
good_state; jq '.isDraft=true' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "draft"
good_state; jq '.statusCheckRollup[0].conclusion="FAILURE"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "failed check"
good_state; jq '.statusCheckRollup[0].status="IN_PROGRESS"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "running check"
good_state; jq '.statusCheckRollup=[]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "no checks"
good_state; echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; gate 1 "main red"
# The fix for a red main may merge: labelled main-fix, and main's failing check passed on the PR.
good_state; echo '{"check_runs":[{"name":"test","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main red, main-fix PR passes main's failing check"
good_state; echo '{"check_runs":[{"name":"build","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "main red, main-fix PR didn't run main's failing check"
good_state; echo ci/external > "$FAKE/main-status"; gate 1 "main commit status red"
good_state; jq '.statusCheckRollup=[{"__typename":"CheckRun","name":"loop-review-verdict","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"StatusContext","context":"loop-review","state":"SUCCESS"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "only the loop-review checks ran"
good_state; jq '.statusCheckRollup += [{"__typename":"CheckRun","name":"loop-review-verdict","status":"COMPLETED","conclusion":"CANCELLED"}]' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "a cancelled loop-review-verdict run doesn't block"
good_state; echo '{"check_runs":[{"name":"lint","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs-2.json"; gate 1 "main red on a check run past the first page"
good_state; echo ci/external > "$FAKE/main-status-2"; gate 1 "main red on a commit status past the first page"
good_state; echo ci/external > "$FAKE/main-status"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "main commit status red, main-fix PR never ran that status"
good_state; echo loop-review > "$FAKE/main-status"; jq '. + {labels:[{name:"main-fix"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main commit status red, main-fix PR passed that status"
# A matrix job's name holds a comma; it must still match the PR's check.
good_state; echo '{"check_runs":[{"name":"test (ubuntu-latest, 20)","status":"completed","conclusion":"failure"}]}' > "$FAKE/main-runs.json"; jq '. + {labels:[{name:"main-fix"}]} | .statusCheckRollup[0].name="test (ubuntu-latest, 20)"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 0 "main red on a matrix job, main-fix PR passed it"
# CI files in the PR: the second look after the hook.
files() { printf '%s' "$1" > "$FAKE/files.json"; }
good_state; files '[{"filename":".github/workflows/lint.yml","status":"added","changes":5,"patch":"@@ -0,0 +1,5 @@\n+on: [pull_request]\n+permissions:\n+  contents: read\n+jobs:\n+  l: {runs-on: ubuntu-latest, steps: [{run: make lint}]}"}]'; gate 0 "a PR that adds a safe workflow"
good_state; files '[{"filename":".github/workflows/lint.yml","status":"added","changes":2,"patch":"@@ -0,0 +1,2 @@\n+on: [pull_request]\n+jobs: {}"}]'; gate 1 "a PR that adds a workflow with no permissions"
good_state; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":2,"patch":"@@ -3 +3 @@\n-  contents: read\n+  statuses: write"}]'; gate 1 "a PR that gives a workflow statuses: write"
good_state; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":2,"patch":"@@ -1,2 +1 @@\n-permissions:\n-  contents: read"}]'; gate 1 "a PR that drops a workflow's permissions"
good_state; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":1,"patch":"@@ -9 +9 @@\n-      - run: make\n+      - run: make test"}]'; gate 0 "a PR that changes a workflow's steps"
good_state; files '[{"filename":".github/workflows/loop-review.yml","status":"modified","changes":1,"patch":"@@ -1 +1 @@\n-a\n+b"}]'; gate 1 "a PR that changes loop-review.yml"
good_state; files '[{"filename":".github/workflows/x.yml","previous_filename":".github/workflows/auto-approve.yml","status":"renamed","changes":0}]'; gate 1 "a PR that renames a gate workflow"
good_state; files '[{"filename":".github/workflows/old.yml","status":"removed","changes":9}]'; gate 0 "a PR that deletes a workflow"
good_state; files '[{"filename":".circleci/config.yml","status":"added","changes":1,"patch":"+x"}]'; gate 1 "a PR that changes another CI system"
good_state; files '[{"filename":".github/workflows/big.yml","status":"modified","changes":4000}]'; gate 1 "a PR whose workflow diff the API won't show"
good_state; files '{"message":"Not Found","status":"404"}'; gate 1 "the PR's files won't read"
good_state; printf 'on: [pull_request_target]\npermissions: write-all\n' > "$FAKE/content"; files '[{"filename":".github/workflows/x.yml","previous_filename":"docs/x.yml","status":"renamed","changes":0}]'; gate 1 "a PR that moves a risky file into the workflows folder"
good_state; printf 'on: [pull_request]\npermissions: read-all\n' > "$FAKE/content"; files '[{"filename":".github/workflows/x.yml","previous_filename":".github/workflows/w.yml","status":"renamed","changes":0}]'; gate 0 "a PR that renames a workflow within the folder"
good_state; printf 'on: [pull_request_target]\npermissions: write-all\n' > "$FAKE/content"; files '[{"filename":".github/workflows/x.yml","previous_filename":"docs/x.yml","status":"copied","changes":1,"patch":"@@ -1 +1 @@\n-a\n+permissions: read-all"}]'; gate 1 "a PR that copies a risky file into the workflows folder"
good_state; printf 'on: [pull_request]\npermissions:\n  contents: read\n' > "$FAKE/content"; files '[{"filename":".github/workflows/ci.yml","status":"modified","changes":3,"patch":"@@ -1 +1,2 @@\n-permissions: read-all\n+permissions:\n+  contents: read"}]'; gate 0 "a PR that turns read-all into a permissions block"
good_state; echo 2 > "$FAKE/threads"; gate 1 "unresolved threads"
good_state; printf '0\n0\n1\n' > "$FAKE/threads"; gate 1 "an unresolved thread on a later page"
good_state; printf '0\nnull\n' > "$FAKE/threads"; gate 1 "a page of threads that won't read"
good_state; echo '[]' > "$FAKE/reviews.json"; gate 1 "no verdict"
good_state; echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 1, \"nonblocking\": 0} -->"}]' > "$FAKE/reviews.json"; gate 1 "blocking findings"
good_state; echo '[{"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok\", \"blocking\": 0} -->"}]' > "$FAKE/reviews.json"; gate 1 "malformed verdict"
good_state; echo '[{"id":104,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok\", \"blocking\": 0} -->"}]' > "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'review_id 104'; then ok; else bad "review-verdict: a malformed line names its review_id (exit $code)" "$out"; fi
# A newer review whose marker is badly wrapped is still the latest: no fallback to an older verdict.
good_state; jq '. + [{"id":105,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0}"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'review_id 105'; then ok; else bad "review-verdict: a badly wrapped marker is the latest review (exit $code)" "$out"; fi
# A later review that only mentions loop-review, with no marker, doesn't replace the verdict.
good_state; jq '. + [{"id":106,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"The loop-review verdict above is right."}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 102 ]; then ok; else bad "review-verdict: a plain mention of loop-review isn't a review verdict" "$out"; fi

good_state; jq '. + [{"id":107,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Agree with the loop-review: verdict above."}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 102 ]; then ok; else bad "review-verdict: loop-review: mid-sentence isn't a review verdict" "$out"; fi

good_state; jq '. + [{"id":108,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Two blocking. <!-- loop-review: {\"verdict\": \"changes needed\", \"blocking\": 2, \"nonblocking\": 0} -->"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.review_id' 2>/dev/null)" = 108 ]; then ok; else bad "review-verdict: a marker after text on its line still counts" "$out"; fi

# A delta check's line carries its scope; a line without one is a full review.
good_state; jq '. + [{"id":109,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"Fixes confirmed. <!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": \"delta\"} -->"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.scope' 2>/dev/null)" = delta ]; then ok; else bad "review-verdict: a delta check's scope is printed" "$out"; fi
good_state; out=$(PATH="$FAKE/bin:$PATH" "$HARNESS/review-verdict.sh" 7 "$REPO" 2>&1)
if [ "$(printf '%s' "$out" | jq -r '.scope' 2>/dev/null)" = full ]; then ok; else bad "review-verdict: a line with no scope is a full review" "$out"; fi
good_state; jq '. + [{"id":110,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":"<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": \"quick\"} -->"}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
gate 1 "a verdict with an unknown scope won't parse"

for badscope in false null '"Delta"'; do
  good_state; jq --arg sc "$badscope" '. + [{"id":111,"submitted_at":"2026-12-02T00:00:00Z","commit_id":"abc","user":{"login":"bot"},"body":("<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0, \"scope\": " + $sc + "} -->")}]' "$FAKE/reviews.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/reviews.json"
  gate 1 "a verdict with scope $badscope won't parse"
done

# The CI template copies review-verdict.sh's selection and scope check; keep the two the same.
sel() { grep -E 'select\(\(\.body|match\("<!--|has\("scope"\) then \.scope else "full" end\) \|' "$1" | sed -E 's/^[[:space:]|]+//'; }
if [ -n "$(sel "$HARNESS/review-verdict.sh")" ] && [ "$(sel "$HARNESS/review-verdict.sh")" = "$(sel "$HARNESS/../templates/ci/loop-review.yml")" ]; then ok; else bad "the CI template's review selection matches review-verdict.sh" "$(sel "$HARNESS/review-verdict.sh"; sel "$HARNESS/../templates/ci/loop-review.yml")"; fi
# A verdict in a plain comment doesn't count: the gate reads reviews only.
good_state; echo '[]' > "$FAKE/reviews.json"; jq '. + {comments:[{body:"<!-- loop-review: {\"verdict\": \"ok to merge\", \"blocking\": 0, \"nonblocking\": 0} -->"}]}' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "verdict only in a comment"
# A review on an older commit counts only if the PR's changes are the same.
good_state; jq '.headRefOid="def"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; gate 1 "review on a stale commit"
good_state; jq '.headRefOid="def"' "$FAKE/pr.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/pr.json"; echo '["same"]' > "$FAKE/changes-abc"; echo '["same"]' > "$FAKE/changes-def"; gate 0 "review on a rebase with the same changes"
# With reviewer-login set, only that account's reviews count.
good_state; printf -- '- reviewer-login: someone-else\n' >> "$RUN/GOAL.md"; gate 1 "review by another login"
sed -i.bak '/reviewer-login/d' "$RUN/GOAL.md"
good_state; printf -- '- reviewer-login: bot\n' >> "$RUN/GOAL.md"; gate 0 "review by the reviewer login"
sed -i.bak '/reviewer-login/d' "$RUN/GOAL.md"
good_state; sed -i.bak 's/merging-deploys: no/merging-deploys: yes/' "$RUN/GOAL.md"; gate 1 "merge deploys"
sed -i.bak 's/merging-deploys: yes/merging-deploys: Yes, via the deploy job/' "$RUN/GOAL.md"; gate 1 "merge deploys, loose wording"
printf -- '- may-merge-deploys: yes [answered]\n' >> "$RUN/GOAL.md"; gate 0 "merge deploys, allowed"

# The hook runs the gate on a merge command.
good_state
out=$(bash_in 'gh pr merge 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 0 ]; then ok; else bad "hook: merge allowed when gate passes (exit $code)" "$out"; fi
out=$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge' "$REPO" cold-reviewer | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: reviewer's REST merge refused though the gate passes (exit $code)" "$out"; fi
for m in '-X=PUT' '-iX PUT' '-iXPUT'; do
  out=$(bash_in "gh api $m repos/o/r/pulls/7/merge" "$REPO" cold-reviewer | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
  if [ "$code" = 2 ]; then ok; else bad "hook: reviewer's REST merge with $m refused (exit $code)" "$out"; fi
done
echo 1 > "$FAKE/threads"
out=$(bash_in 'gh pr merge 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: merge refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"PreToolUse", tool_name:"mcp__github__merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: MCP merge refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"preToolUse", tool_name:"MCP:merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" --cursor 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: Cursor MCP:merge_pull_request refused when gate fails (exit $code)" "$out"; fi
out=$(jq -cn --arg d "$REPO" '{hook_event_name:"beforeMCPExecution", tool_name:"merge_pull_request", cwd:$d, tool_input:{owner:"o", repo:"r", pullNumber:7}}' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" --cursor 2>&1); code=$?
if [ "$code" = 2 ]; then ok; else bad "hook: Cursor bare merge_pull_request refused when gate fails (exit $code)" "$out"; fi
hook 2 "GraphQL merge mutation" "$(bash_in "gh api graphql -f query='mutation { mergePullRequest(input: {pullRequestId: \"x\"}) { clientMutationId } }'")"
hook 2 "REST merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge')"
fakehook() { local want=$1 desc=$2 out code; out=$(printf '%s' "$3" | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" 2>&1); code=$?; if [ "$code" = "$want" ]; then ok; else bad "$desc (exit $code, want $want)" "$out"; fi; }
fakehook 2 "REST merge with {owner}/{repo} when the gate fails" "$(bash_in 'gh api -X PUT repos/{owner}/{repo}/pulls/7/merge')"
fakehook 2 "REST merge as a full URL" "$(bash_in 'gh api -X PUT https://api.github.com/repos/o/r/pulls/7/merge')"
fakehook 2 "REST merge with a query" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/merge?merge_method=squash')"
hook 2 "API ref delete as an Enterprise URL" "$(bash_in 'gh api -X DELETE https://ghe.example.com/api/v3/repos/o/r/git/refs/heads/main' "$REPO" author)"
fakehook 0 "REST read of whether a PR merged" "$(bash_in 'gh api repos/o/r/pulls/7/merge')"
fakehook 0 "reply that quotes a merge path" "$(bash_in 'gh api repos/o/r/pulls/7/comments/9/replies -f body="see repos/o/r/pulls/7/merge"')"
good_state
fakehook 2 "gh pr merge --auto, even when the gate passes" "$(bash_in 'gh pr merge 7 --squash --auto')"
fakehook 2 "REST auto-merge" "$(bash_in 'gh api -X PUT repos/o/r/pulls/7/ccr/auto_merge -f merge_method=squash')"
fakehook 2 "reviewer runs gh pr merge" "$(bash_in 'gh pr merge 7 --squash' "$REPO" cold-reviewer)"
hook 2 "API file write to main with {owner}/{repo}" "$(bash_in 'gh api -X PUT repos/{owner}/{repo}/contents/a.png -F content=@a.b64 -f branch=main' "$REPO" author)"
hook 2 "API file write with no branch" "$(bash_in 'gh api -X PUT repos/o/r/contents/a.png -F content=@a.b64 -f message=m' "$REPO" author)"
hook 0 "API file write to loop-media" "$(bash_in 'gh api -X PUT repos/o/r/contents/t/a.png -F content=@a.b64 -f message=m -f branch=loop-media' "$REPO" author)"
hook 2 "API ref delete with {owner}/{repo}" "$(bash_in 'gh api -X DELETE repos/{owner}/{repo}/git/refs/heads/main' "$REPO" author)"
hook 2 "API protection delete with {owner}/{repo}" "$(bash_in 'gh api -X DELETE repos/{owner}/{repo}/branches/main/protection' "$REPO" author)"
hook 2 "reviewer approves with {owner}/{repo}" "$(bash_in 'gh api -X POST repos/{owner}/{repo}/pulls/3/reviews -f event=APPROVE' "$REPO" cold-reviewer)"
hook 2 "a { } group still splits commands" "$(bash_in '{ git push --force origin main; }' "$REPO" author)"
hook 0 "reviewer posts a comment review from a heredoc on stdin" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews --input - <<'JSON'
{\"event\": \"COMMENT\", \"body\": \"x\"}
JSON" "$REPO" cold-reviewer)"
printf '%s' '{"event": "APPROVE", "body": "x"}' > "$REPO/approve.json"
hook 2 "reviewer approves from a < redirect" "$(bash_in 'gh api -X POST repos/o/r/pulls/3/reviews --input - < approve.json' "$REPO" cold-reviewer)"
hook 2 "reviewer approves from a pipe" "$(bash_in 'cat approve.json | gh api -X POST repos/o/r/pulls/3/reviews --input -' "$REPO" cold-reviewer)"
rm -f "$REPO/approve.json"
hook 0 "reviewer writes a review that quotes a deny pattern" "$(bash_in "cat > /tmp/review.json <<'JSON'
{\"event\": \"COMMENT\", \"body\": \"This skips npm run deploy checks.\"}
JSON" "$REPO" cold-reviewer)"
hook 2 "an unquoted heredoc body meets the deny patterns" "$(bash_in "cat > /tmp/review.json <<JSON
{\"body\": \"skips \\\`npm run deploy\\\` checks\"}
JSON" "$REPO" cold-reviewer)"
hook 0 "a backslash-quoted heredoc delimiter" "$(bash_in "cat > /tmp/note.md <<\\END
npm run deploy is in the notes
END" "$REPO" author)"
hook 0 "a heredoc delimiter with a dash" "$(bash_in "cat > /tmp/note.md <<'END-NOTE'
npm run deploy is in the notes
END-NOTE" "$REPO" author)"
hook 2 "a command after a heredoc still meets the deny patterns" "$(bash_in "cat > /tmp/note.md <<'END-NOTE'
notes
END-NOTE
npm run deploy" "$REPO" author)"
hook 2 "a heredoc piped to bash still meets the deny patterns" "$(bash_in "cat <<'SH' | bash
npm run deploy
SH" "$REPO" author)"
hook 2 "a heredoc written to a script that the command then runs" "$(bash_in "cat > /tmp/d.sh <<'EOF2'
npm run deploy
EOF2
bash /tmp/d.sh" "$REPO" author)"
hook 2 "a heredoc written to a process substitution" "$(bash_in "cat > >(bash) <<'EOF'
npm run deploy
EOF" "$REPO" author)"
hook 2 "a partly quoted heredoc delimiter" "$(bash_in "cat > /tmp/n.md <<'JS'ON
notes
JSON
npm run deploy" "$REPO" author)"
hook 2 "a here-string doesn't hide the rest" "$(bash_in "cat > /tmp/x <<< word; npm run deploy" "$REPO" author)"
hook 0 "reviewer writes and posts a comment review in one command" "$(bash_in "cat > /tmp/rv-new-$$.json <<'JSON'
{\"event\": \"COMMENT\"}
JSON
gh api -X POST repos/o/r/pulls/3/reviews --input /tmp/rv-new-$$.json" "$REPO" cold-reviewer)"
hook 2 "reviewer writes and posts an approval in one command" "$(bash_in "cat > /tmp/rv-new-$$.json <<'JSON'
{\"event\": \"APPROVE\"}
JSON
gh api -X POST repos/o/r/pulls/3/reviews --input /tmp/rv-new-$$.json" "$REPO" cold-reviewer)"
hook 2 "GraphQL ref delete at an Enterprise URL" "$(bash_in 'gh api https://ghe.example.com/api/graphql -f query="mutation { deleteRef(input: {refId: \"x\"}) { clientMutationId } }"' "$REPO" author)"
hook 2 "a heredoc fed to bash still meets the deny patterns" "$(bash_in "bash <<'SH'
npm run deploy
SH" "$REPO" author)"
hook 2 "reviewer approves from a heredoc" "$(bash_in "gh api -X POST repos/o/r/pulls/3/reviews --input - <<'JSON'
{\"event\": \"APPROVE\", \"body\": \"x\"}
JSON" "$REPO" cold-reviewer)"
good_state
FAKE_GH_LOG=$FAKE/log; export FAKE_GH_LOG; : > "$FAKE_GH_LOG"
bash_in 'gh pr merge 7 -R other/repo --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" >/dev/null 2>&1
if grep -q -- '--repo other/repo' "$FAKE_GH_LOG"; then ok; else bad "merge with -R: the gate checks that repo" "$(cat "$FAKE_GH_LOG")"; fi
: > "$FAKE_GH_LOG"
bash_in 'gh pr merge --match-head-commit deadbeef 7 --squash' | PATH="$FAKE/bin:$PATH" "$HARNESS/hard-stops.sh" >/dev/null 2>&1
if grep -q 'pr view 7' "$FAKE_GH_LOG" && ! grep -q deadbeef "$FAKE_GH_LOG"; then ok; else bad "merge with --match-head-commit first: the gate checks the PR, not the sha" "$(cat "$FAKE_GH_LOG")"; fi
unset FAKE_GH_LOG

# --- hook wiring: every tool the script checks is in the matcher ------------------------------------

matcher=$(jq -r '.hooks.PreToolUse[0].matcher' "$HARNESS/../hooks/hooks.json")
for t in Bash Read Write Edit MultiEdit NotebookEdit NotebookRead Grep Glob LS apply_patch mcp__github__merge_pull_request; do
  if printf '%s' "$t" | grep -Eqx "$matcher"; then ok; else bad "hooks.json matcher misses $t"; fi
done

# The hook command turns a crash (any exit but 0 or 2) into a refusal.
hookcmd=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$HARNESS/../hooks/hooks.json")
for rc in 0 2 1 139; do
  FAKEROOT=$WORK/fakeroot-$rc
  mkdir -p "$FAKEROOT/harness"
  printf '#!/bin/sh\nexit %s\n' "$rc" > "$FAKEROOT/harness/hard-stops.sh"
  chmod +x "$FAKEROOT/harness/hard-stops.sh"
  want=2; [ "$rc" = 0 ] && want=0
  got=$(echo '{}' | CLAUDE_PLUGIN_ROOT=$FAKEROOT sh -c "$hookcmd" >/dev/null 2>&1; echo $?)
  if [ "$got" = "$want" ]; then ok; else bad "hook command maps exit $rc to $want (got $got)" ""; fi
done

# --- branch-rules.sh, with gh faked ---------------------------------------------------------------

BR=$WORK/br
mkdir -p "$BR/bin"
cat > "$BR/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  "api repos/o/r/rules/branches/main") cat "$BR_DIR/rules.json" ;;
  "api repos/o/r/branches/main/protection") [ -f "$BR_DIR/prot.json" ] && cat "$BR_DIR/prot.json" || { echo '{"message":"Branch not protected"}'; exit 1; } ;;
  "api repos/o/r/rulesets/"*) printf '%s\n' "$(cat "$BR_DIR/bypass" 2>/dev/null || echo never)" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$BR/bin/gh"
br() { BR_DIR=$BR PATH="$BR/bin:$PATH" "$HARNESS/branch-rules.sh" --repo o/r --branch main "$@" 2>&1; }

echo '[]' > "$BR/rules.json"
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && [ "$(printf '%s\n' "$out" | grep -c '^missing:')" = 6 ]; then ok; else bad "branch-rules: no rules, six gaps (exit $code)" "$out"; fi

"$HARNESS/branch-rules.sh" --print-ruleset --check ci --check loop-review | jq '[.rules[] | {type} + (.parameters // {})] | map(select(.type == "required_status_checks"))[0].required_status_checks' > "$BR/x.json"
if [ "$(jq -c . "$BR/x.json")" = '[{"context":"ci"},{"context":"loop-review"}]' ]; then ok; else bad "branch-rules: --print-ruleset fills in the checks" "$(cat "$BR/x.json")"; fi

"$HARNESS/branch-rules.sh" --print-ruleset --check ci | jq '[.rules[] | {type: .type, parameters: .parameters, ruleset_id: 5}]' > "$BR/rules.json"
out=$(br --check ci); code=$?
if [ "$code" = 0 ]; then ok; else bad "branch-rules: the template's own ruleset passes (exit $code)" "$out"; fi
echo always > "$BR/bypass"
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q 'can bypass: always'; then ok; else bad "branch-rules: a ruleset this account can bypass is a gap (exit $code)" "$out"; fi
rm -f "$BR/bypass"
out=$(br --check ci --check loop-review); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^missing: required check: loop-review'; then ok; else bad "branch-rules: a check that isn't required is a gap (exit $code)" "$out"; fi

echo '[]' > "$BR/rules.json"
cat > "$BR/prot.json" <<'JSON'
{"url":"x","required_pull_request_reviews":{},"required_conversation_resolution":{"enabled":true},"allow_force_pushes":{"enabled":false},"allow_deletions":{"enabled":false},"required_status_checks":{"strict":true,"contexts":["ci"],"checks":[{"context":"ci"}]},"enforce_admins":{"enabled":false}}
JSON
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && [ "$(printf '%s\n' "$out" | grep '^missing:')" = "missing: branch protection binds admins" ]; then ok; else bad "branch-rules: classic protection read, admins not bound (exit $code)" "$out"; fi
cat > "$BR/prot.json" <<'JSON'
{"url":"x","required_pull_request_reviews":{"bypass_pull_request_allowances":{"users":[{"login":"bot"}],"teams":[],"apps":[]}},"required_conversation_resolution":{"enabled":true},"allow_force_pushes":{"enabled":false},"allow_deletions":{"enabled":false},"required_status_checks":{"strict":true,"contexts":["ci"]},"enforce_admins":{"enabled":true}}
JSON
out=$(br --check ci); code=$?
if [ "$code" = 1 ] && printf '%s' "$out" | grep -q '^missing: no one can skip the pull request'; then ok; else bad "branch-rules: classic PR bypass allowances are a gap (exit $code)" "$out"; fi
out=$(br --check 2>&1); code=$?
if [ "$code" = 3 ]; then ok; else bad "branch-rules: a flag with no value exits 3 (exit $code)" "$out"; fi
out=$("$HARNESS/branch-rules.sh" --print-ruleset 2>&1); code=$?
if [ "$code" = 3 ]; then ok; else bad "branch-rules: --print-ruleset with no checks exits 3 (exit $code)" "$out"; fi
rm -f "$BR/prot.json"
out=$(BR_DIR=$BR PATH="$BR/bin:$PATH" "$HARNESS/branch-rules.sh" --repo x/y --branch main 2>&1); code=$?
if [ "$code" = 3 ]; then ok; else bad "branch-rules: rules it can't read exit 3 (exit $code)" "$out"; fi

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
