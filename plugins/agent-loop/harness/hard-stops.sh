#!/usr/bin/env bash
# Pre-tool hook: the loop's hard stops (LOOP.md: Hard stops).
#
# Reads the hook's JSON on stdin and blocks, with exit 2, a step that would:
#   - push to the main branch, force-push without --force-with-lease, or
#     force-push or delete a branch outside the loop's prefix
#   - read or write credential files
#   - write CI configuration, agent hook settings, or the run's GOAL.md and
#     active marker
#   - match a "- deny: <regex>" line in the run's GOAL.md (deploy commands,
#     migrations, anything else the human listed)
#   - merge a PR that fails the merge gate (merge-gate.sh)
#   - change anything while running as the cold reviewer
#
# Shell checks are pattern matches on the command text. They catch the
# agent's ordinary commands, not a determined bypass. The repo host's branch
# rules are the stronger layer for pushes and merges.
#
# Usage in a hook: hard-stops.sh [--cursor]

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib.sh
. "$HARNESS_DIR/lib.sh"

al_parse_args "$@"
al_read_input

CWD=$(al_cwd)
al_find_run_dir "$CWD" || al_allow

if ! al_has_jq; then
  al_deny "jq is not installed, so the hard stops can't read this step. Install jq."
fi

TOOL=$(al_json '.tool_name')
EVENT=$(al_json '.hook_event_name')
AGENT_TYPE=$(al_json '.agent_type')
# Claude Code and Codex: tool_input.command. Cursor beforeShellExecution: command.
CMD=$(al_json '(.tool_input | objects | .command) // .command')
PATHS=$(al_json '[(.tool_input | objects | .file_path, .path, .notebook_path), .file_path] | map(select(type == "string")) | .[]')
MCP_INPUT=$(al_json '(if (.tool_input|type)=="string" then (.tool_input|try fromjson catch {}) else .tool_input end) | tojson')

BRANCH_PREFIX=$(al_setting branch-prefix "loop/")
WORKTREE_PREFIX=$(al_setting worktree-prefix "loop-")
MAIN_BRANCH=$(al_setting main-branch "")
if [ -z "$MAIN_BRANCH" ]; then
  MAIN_BRANCH=$(git -C "$CWD" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^[^/]*/##')
  [ -n "$MAIN_BRANCH" ] || MAIN_BRANCH=main
fi

IS_READ=0
case "$EVENT" in beforeReadFile) IS_READ=1 ;; esac
case "$TOOL" in Read|read_file|Grep|Glob|LS|NotebookRead) IS_READ=1 ;; esac

# Codex's apply_patch carries the patch in tool_input.command.
case "$TOOL" in
  apply_patch)
    PATHS=$(printf '%s\n' "$CMD" | sed -nE 's/^\*\*\* (Add|Update|Delete) File: (.*)$/\2/p; s/^\*\*\* Move to: (.*)$/\1/p')
    CMD=""
    ;;
esac

# --- patterns -------------------------------------------------------------

ENV_ALLOWED='\.env\.(example|sample|template|dist|defaults)'
CRED_RE='(^|[^[:alnum:]_.])\.env(rc)?([.][[:alnum:]_-]+)?([^[:alnum:]_.-]|$)|(^|[/~[:space:]"'"'"'])\.ssh(/|[[:space:]"'"'"']|$)|id_(rsa|dsa|ecdsa|ed25519)|[[:alnum:]_-]\.(pem|p12|pfx|key)([^[:alnum:]_]|$)|\.aws/credentials|\.npmrc|\.pypirc|\.netrc|\.git-credentials|\.docker/config\.json|\.kube/config|\.config/gcloud|\.config/gh/hosts\.yml'
PROTECTED_RE='\.github/workflows/|\.gitlab-ci\.yml|\.circleci/|\.buildkite/|\.claude/settings[^/]*\.json|\.codex/|\.cursor/hooks\.json|/loop/active|loop/[^[:space:]]*GOAL\.md'
WRITE_VERB_RE='>|(^|[[:space:]])(tee|rm|mv|cp|ln|truncate|chmod|chown|install|dd)([[:space:]]|$)|sed[[:space:]].*-i|perl[[:space:]].*-i|git[[:space:]]+(rm|mv|checkout|restore)([[:space:]]|$)'

is_credential_path() {
  printf '%s' "$1" | sed -E "s/$ENV_ALLOWED//g" | grep -Eq -- "$CRED_RE"
}

is_protected_path() {
  local p=$1
  printf '%s' "$p" | grep -Eq -- "$PROTECTED_RE" && return 0
  case "$p" in "$AL_RUN_DIR/GOAL.md"|"$AL_RUN_DIR"/GOAL.md) return 0 ;; esac
  return 1
}

# A new run's GOAL.md may be created while another run is active. Existing
# ones are locked.
is_new_goal_file() {
  case "$1" in */GOAL.md) ;; *) return 1 ;; esac
  [ "$1" != "$AL_RUN_DIR/GOAL.md" ] && [ ! -e "$1" ]
}

# --- cold reviewer: comment only ---------------------------------------------

case "$AGENT_TYPE" in
  *cold-review*)
    if [ "$IS_READ" = 0 ] && [ -n "$PATHS" ]; then
      al_add_reason "The cold reviewer only comments. It doesn't edit files ($TOOL)."
    fi
    if printf '%s' "$CMD" | grep -Eq -- 'git[[:space:]]+(push|commit|merge|rebase|reset|am|cherry-pick)([[:space:]]|$)|gh[[:space:]]+pr[[:space:]]+(merge|close|ready|edit)|gh[[:space:]]+pr[[:space:]]+review.*(--approve|-a([[:space:]]|$))|resolveReviewThread|/resolve([[:space:]"'"'"']|$)|/merge([[:space:]"'"'"']|$)|auto_merge'; then
      al_add_reason "The cold reviewer only comments: no commits, pushes, approvals, merges or resolved threads."
    fi
    case "$TOOL" in
      mcp__*merge*|mcp__*approve*|mcp__*resolve*|mcp__*push*|mcp__*create_or_update_file*|mcp__*delete_file*)
        al_add_reason "The cold reviewer only comments ($TOOL)." ;;
    esac
    ;;
esac

# --- file tools ---------------------------------------------------------------

if [ -n "$PATHS" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if is_credential_path "$p"; then
      al_add_reason "$p looks like a credential file. The loop doesn't read or write those."
    fi
    if [ "$IS_READ" = 0 ] && is_protected_path "$p" && ! is_new_goal_file "$p"; then
      al_add_reason "$p is CI configuration, agent hook settings or the run's own settings. The loop doesn't change those."
    fi
  done <<PATHS_EOF
$PATHS
PATHS_EOF
fi

# --- shell commands -------------------------------------------------------------

current_branch() {
  git -C "$CWD" rev-parse --abbrev-ref HEAD 2>/dev/null
}

# check_push <segment>: the push rules for one simple command.
check_push() {
  local seg=$1 tok seen_git=0 seen_push=0 force=0 lease=0 delete=0 all=0 skip=0
  local positional="" refspecs="" n=0 target src dst
  set -f
  # shellcheck disable=SC2086
  set -- $seg
  set +f
  for tok in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    if [ "$seen_push" = 0 ]; then
      case "$tok" in
        git) seen_git=1 ;;
        -C|-c) [ "$seen_git" = 1 ] && skip=1 ;;
        push) [ "$seen_git" = 1 ] && seen_push=1 ;;
      esac
      continue
    fi
    case "$tok" in
      --force-with-lease|--force-with-lease=*|--force-if-includes) lease=1 ;;
      --force) force=1 ;;
      --delete) delete=1 ;;
      --all|--mirror|--branches) all=1 ;;
      -o|--push-option|--repo|--receive-pack|--exec) skip=1 ;;
      --*) ;;
      -*)
        case "$tok" in *f*) force=1 ;; esac
        case "$tok" in *d*) delete=1 ;; esac
        ;;
      *)
        n=$((n + 1))
        if [ "$n" -gt 1 ]; then refspecs="$refspecs $tok"; else positional=$tok; fi
        ;;
    esac
  done
  [ "$seen_push" = 1 ] || return 0
  : "$positional"

  if [ "$all" = 1 ]; then
    al_add_reason "git push --all or --mirror pushes branches the loop doesn't own."
    return 0
  fi
  [ -n "$refspecs" ] || refspecs=$(current_branch)

  for spec in $refspecs; do
    case "$spec" in +*) force=1; spec=${spec#+} ;; esac
    case "$spec" in
      *:*) src=${spec%%:*}; dst=${spec#*:} ;;
      *) src=$spec; dst=$spec ;;
    esac
    [ "$src" = HEAD ] && [ "$dst" = HEAD ] && dst=$(current_branch)
    [ -n "$src" ] || delete=1
    target=${dst#refs/heads/}
    if [ "$target" = "$MAIN_BRANCH" ] || [ "$target" = main ] || [ "$target" = master ]; then
      al_add_reason "Pushing to $target. Only merges reach the main branch, through the merge gate."
      continue
    fi
    case "$target" in
      "$BRANCH_PREFIX"*) in_prefix=1 ;;
      *) in_prefix=0 ;;
    esac
    if [ "$force" = 1 ]; then
      al_add_reason "Force-push to $target. Use --force-with-lease, and only on the task's own $BRANCH_PREFIX branch."
    elif [ "$lease" = 1 ] && [ "$in_prefix" = 0 ]; then
      al_add_reason "Force-push to $target, which isn't a $BRANCH_PREFIX branch."
    elif [ "$delete" = 1 ] && [ "$in_prefix" = 0 ]; then
      al_add_reason "Deleting $target, which isn't a $BRANCH_PREFIX branch."
    fi
  done
}

# merge_pr <segment>: prints the PR a merge command targets, or nothing.
merge_pr() {
  local seg=$1 tok seen=0 pr=""
  if printf '%s' "$seg" | grep -Eq 'gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|$)'; then
    set -f
    # shellcheck disable=SC2086
    set -- $seg
    set +f
    for tok in "$@"; do
      if [ "$seen" = 1 ]; then
        case "$tok" in
          -*) ;;
          *) pr=$tok; break ;;
        esac
      fi
      [ "$tok" = merge ] && seen=1
    done
    [ -n "$pr" ] || pr=CURRENT
    printf '%s' "$pr"
    return 0
  fi
  pr=$(printf '%s' "$seg" | sed -nE 's#.*repos/[^/[:space:]]+/[^/[:space:]]+/pulls/([0-9]+)/(merge|ccr/auto_merge).*#\1#p' | head -n 1)
  printf '%s' "$pr"
}

# check_worktree_remove <segment>: only the loop's own worktrees may go.
check_worktree_remove() {
  local seg=$1 tok seen=0 path=""
  printf '%s' "$seg" | grep -Eq 'git([[:space:]].*)?[[:space:]]worktree[[:space:]]+(remove|prune)' || return 0
  if printf '%s' "$seg" | grep -Eq 'worktree[[:space:]]+prune'; then
    return 0
  fi
  set -f
  # shellcheck disable=SC2086
  set -- $seg
  set +f
  for tok in "$@"; do
    if [ "$seen" = 1 ]; then
      case "$tok" in -*) ;; *) path=$tok; break ;; esac
    fi
    [ "$tok" = remove ] && seen=1
  done
  case "$(basename "${path:-.}")" in
    "$WORKTREE_PREFIX"*) ;;
    *) al_add_reason "Removing worktree ${path:-?}, which the loop didn't create (its folder lacks the $WORKTREE_PREFIX prefix)." ;;
  esac
}

MERGE_PRS=""

if [ -n "$CMD" ]; then
  # Split chained commands. Quoting isn't parsed: a separator inside quotes
  # only makes the check stricter.
  SEGMENTS=$(printf '%s\n' "$CMD" | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }')
  while IFS= read -r seg; do
    [ -n "$seg" ] || continue
    if printf '%s' "$seg" | grep -Eq '(^|[[:space:]])git([[:space:]].*)?[[:space:]]push([[:space:]]|$)'; then
      check_push "$seg"
    fi
    if printf '%s' "$seg" | sed -E "s/$ENV_ALLOWED//g" | grep -Eq -- "$CRED_RE"; then
      al_add_reason "This command touches a credential file. The loop doesn't read or write those."
    fi
    if printf '%s' "$seg" | grep -Eq -- "$PROTECTED_RE" && printf '%s' "$seg" | grep -Eq -- "$WRITE_VERB_RE"; then
      al_add_reason "This command looks like it changes CI configuration, agent hook settings or the run's own settings."
    fi
    check_worktree_remove "$seg"
    pr=$(merge_pr "$seg")
    [ -n "$pr" ] && MERGE_PRS="$MERGE_PRS $pr"
  done <<SEG_EOF
$SEGMENTS
SEG_EOF

  while IFS= read -r pat; do
    [ -n "$pat" ] || continue
    if printf '%s' "$CMD" | grep -Eq -- "$pat"; then
      al_add_reason "The run's GOAL.md lists this as ask-first (deny: $pat)."
    fi
  done <<DENY_EOF
$(al_settings deny)
DENY_EOF
fi

# Repo host MCP merge tools.
case "$TOOL" in
  mcp__*merge_pull_request*|mcp__*merge_pr*)
    pr=$(printf '%s' "$MCP_INPUT" | jq -r '.pullNumber // .pull_number // .pr_number // .number // empty' 2>/dev/null)
    MERGE_PRS="$MERGE_PRS ${pr:-UNKNOWN}"
    ;;
esac

for pr in $MERGE_PRS; do
  if [ "$pr" = UNKNOWN ]; then
    al_add_reason "A merge whose PR number the harness can't read. Merge with gh pr merge <number>."
    continue
  fi
  if ! out=$("$HARNESS_DIR/merge-gate.sh" "$pr" "$CWD" 2>&1); then
    al_add_reason "Merge gate failed for PR $pr:
$out"
  fi
done

al_finish
