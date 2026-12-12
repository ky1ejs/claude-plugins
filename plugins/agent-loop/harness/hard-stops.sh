#!/usr/bin/env bash
# Pre-tool hook: the loop's hard stops (LOOP.md: Hard stops).
#
# Reads the hook's JSON on stdin and blocks, with exit 2, a step that would:
#   - push to the main branch, push a branch outside the loop's prefix,
#     force-push without --force-with-lease, or push --all, --mirror or --prune
#   - read or write credential files
#   - write a gate workflow (loop-review.yml and GOAL.md's "- gate-workflow:"
#     files), another CI system's config, agent hook settings, or the run's
#     GOAL.md and active marker, or remove a folder that holds them
#   - write or push workflow content that could pass the loop's own gate
#     (lib.sh: al_workflow_risks), or push a branch that changes a gate file
#   - match a "- deny: <regex>" line in the run's GOAL.md
#   - merge a PR that fails the merge gate (merge-gate.sh), or merge in a way
#     the gate can't check
#   - change the repo's settings, rules, keys or collaborators on the host
#   - post a loop-review verdict or a PR review from a named agent other than
#     the cold reviewer, or anything but reviews and replies from the reviewer
#
# This is a short deny list, not a sandbox. It reads the command as text:
# quotes and backslashes are dropped, the text is cut into segments at
# ; & | ( ) backticks and newlines, and each segment's words are matched.
# When it can't tell, it refuses. A determined bypass (a script that pushes, a
# variable that holds the branch) gets past it: the repo host's branch rules
# are the guard for pushes and merges, and harness/branch-rules.sh checks
# that they are set (LOOP.md step 1).
#
# Usage in a hook: hard-stops.sh [--cursor]

set -u
set -f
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
MCP_INPUT=$(al_json '(if (.tool_input | type) == "string" then (.tool_input | try fromjson catch {}) else .tool_input end) | tojson')

BRANCH_PREFIX=$(al_setting branch-prefix "loop/")
WORKTREE_PREFIX=$(al_setting worktree-prefix "loop-")
MEDIA_BRANCH=$(al_setting media-branch "loop-media")
MAIN_BRANCH=$(al_setting main-branch "")
if [ -z "$MAIN_BRANCH" ]; then
  MAIN_BRANCH=$(git -C "$CWD" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^[^/]*/##')
  [ -n "$MAIN_BRANCH" ] || MAIN_BRANCH=main
fi

IS_REVIEWER=0
case "$AGENT_TYPE" in *cold-review*) IS_REVIEWER=1 ;; esac

IS_READ=0
case "$EVENT" in beforeReadFile) IS_READ=1 ;; esac
case "$TOOL" in Read|read_file|Grep|Glob|LS|NotebookRead) IS_READ=1 ;; esac

# Codex's apply_patch carries the patch in tool_input.command.
case "$TOOL" in
  apply_patch)
    PATHS=$(printf '%s\n' "$CMD" | sed -nE 's/^\*\*\* (Add|Update|Delete) File: (.*)$/\2/p; s/^\*\*\* Move to: (.*)$/\1/p')
    PATCH=$CMD
    CMD=""
    ;;
esac

PATCH=${PATCH:-}
COMMON=$(al_common_dir "$CWD")
# The run's state: the marker, its folder and the run folder.
STATE_PATHS="$COMMON/loop/active
$COMMON/loop
$AL_RUN_DIR"

MERGE_PRS=""

# --- paths -------------------------------------------------------------------

ENV_ALLOWED='\.env\.(example|sample|template|dist|defaults)'
CRED_RE='(^|[^[:alnum:]_.])\.env(rc)?([.][[:alnum:]_-]+)?$|(^|/)\.env(rc)?([.][[:alnum:]_-]+)?/|(^|[/~])\.ssh(/|$)|(^|/)id_(rsa|dsa|ecdsa|ed25519)|\.aws/credentials|(^|/)\.npmrc$|(^|/)\.pypirc$|(^|/)\.netrc$|(^|/)\.git-credentials$|\.docker/config\.json|\.kube/config|\.config/gcloud|\.config/gh/hosts\.yml'
# Key files: only for words that don't start with a dot, so jq paths such as
# .data.key don't match.
KEYFILE_RE='^[^.].*[[:alnum:]_-]\.(pem|p12|pfx|key)$'
PROTECTED_RE='\.gitlab-ci\.yml|\.circleci(/|$)|\.buildkite(/|$)|\.claude/settings[^/]*\.json|\.codex(/|$)|\.cursor/hooks\.json|(^|/)loop/active$|(^|/)loop/.*GOAL\.md$'

is_credential_path() {
  local w
  w=$(printf '%s' "$1" | sed -E "s/$ENV_ALLOWED//g")
  printf '%s' "$w" | grep -Eq -- "$CRED_RE" && return 0
  printf '%s' "$1" | grep -Eq -- "$KEYFILE_RE"
}

# credential_words <words>: the words that name credential files.
credential_words() {
  local n
  for n in $(printf '%s\n' "$1" | sed -E "s/$ENV_ALLOWED//g" | grep -nE -- "$CRED_RE" | cut -d: -f1); do
    printf '%s\n' "$1" | sed -n "${n}p"
  done
  printf '%s\n' "$1" | grep -E -- "$KEYFILE_RE"
}

# abs_path <path>: an absolute path from CWD, with . and .. folded.
abs_path() {
  local p=$1
  case "$p" in
    "~") p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    /*) ;;
    *) p="$CWD/$p" ;;
  esac
  printf '%s\n' "$p" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n > 0) n--; continue }
      part[++n] = $i
    }
    out = ""
    for (i = 1; i <= n; i++) out = out "/" part[i]
    print (out == "" ? "/" : out)
  }'
}

# A new run's GOAL.md may be created while another run is active. Existing
# ones are locked.
is_new_goal_file() {
  local a
  case "$1" in */GOAL.md) ;; *) return 1 ;; esac
  a=$(abs_path "$1")
  [ "$a" != "$AL_RUN_DIR/GOAL.md" ] && [ ! -e "$a" ]
}

is_protected_path() {
  local a
  if printf '%s' "$1" | grep -Eq -- "$PROTECTED_RE"; then
    is_new_goal_file "$1" || return 0
  fi
  a=$(abs_path "$1")
  case "$a" in "$AL_RUN_DIR/GOAL.md"|"$COMMON/loop/active") return 0 ;; esac
  return 1
}

# holds_run_state <path>: the path is the run's state or a folder above it.
holds_run_state() {
  local a s
  a=$(abs_path "$1")
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    case "$s" in "$a"|"$a"/*) return 0 ;; esac
  done <<STATE_EOF
$STATE_PATHS
STATE_EOF
  return 1
}

WORKFLOW_WRITE=0
if [ -n "$PATHS" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if is_credential_path "$p"; then
      al_add_reason "Credential file: $p."
    elif [ "$IS_READ" = 0 ]; then
      if [ "$IS_REVIEWER" = 1 ]; then
        al_add_reason "The cold reviewer only comments: no file writes ($p)."
      elif is_protected_path "$p" || holds_run_state "$p"; then
        al_add_reason "Protected file: $p (another CI system's config, agent hooks, or the run's GOAL.md and marker)."
      elif al_is_gate_path "$(abs_path "$p")"; then
        al_add_reason "Gate workflow: $p. It approves or gates the loop's PRs, so only the human changes it."
      elif al_is_workflow_path "$p"; then
        WORKFLOW_WRITE=1
      fi
    fi
  done <<PATHS_EOF
$PATHS
PATHS_EOF
fi

# A workflow written through a file tool: check what it writes. A whole file
# (Write) must also set its permissions. A tool that shows no content passes
# here, and the push check below reads the file when the branch goes up.
add_workflow_reasons() {
  local r
  while IFS= read -r r; do
    [ -n "$r" ] && al_add_reason "A workflow the loop may not write: it $r. Ask the human."
  done <<RISK_EOF
$1
RISK_EOF
}
if [ "$WORKFLOW_WRITE" = 1 ]; then
  if [ -n "$PATCH" ]; then
    # Each file in the patch on its own: a file it adds is a whole workflow.
    while IFS="$(printf '\t')" read -r kind f; do
      [ -n "$f" ] || continue
      if ! al_is_workflow_path "$f" || al_is_gate_path "$f"; then continue; fi
      body=$(printf '%s\n' "$PATCH" | awk -v f="$f" '
        /^\*\*\* (Add|Update|Delete) File: / { on = (substr($0, index($0, ": ") + 2) == f); next }
        /^\*\*\* Move to: / { if (substr($0, index($0, ": ") + 2) == f) on = 1; next }
        /^\*\*\* End Patch/ { on = 0 }
        on && /^\+/ { print substr($0, 2) }')
      if [ "$kind" = Add ]; then
        add_workflow_reasons "$(printf '%s\n' "$body" | al_workflow_file_risks)"
      else
        add_workflow_reasons "$(printf '%s\n' "$body" | al_workflow_risks)"
      fi
    done <<PATCH_EOF
$(printf '%s\n' "$PATCH" | awk '/^\*\*\* (Add|Update) File: / { print $2 "\t" substr($0, index($0, ": ") + 2) }
  /^\*\*\* Move to: / { print "Update\t" substr($0, index($0, ": ") + 2) }')
PATCH_EOF
    # A file moved into the workflows folder from outside it becomes a new
    # workflow, but the patch shows only the lines it changes. Refuse the move,
    # so the workflow is written whole and all of it is checked.
    while IFS="$(printf '\t')" read -r from to; do
      [ -n "$to" ] || continue
      if al_is_workflow_path "$to" && ! al_is_workflow_path "$from"; then
        al_add_reason "A patch that moves $from into the workflows folder. Write the workflow whole, with Write or an Add File patch, so all of it is checked."
      fi
    done <<MOVE_EOF
$(printf '%s\n' "$PATCH" | awk '/^\*\*\* (Add|Update|Delete) File: / { from = substr($0, index($0, ": ") + 2) }
  /^\*\*\* Move to: / { print from "\t" substr($0, index($0, ": ") + 2) }')
MOVE_EOF
  else
    whole=$(al_json '.tool_input | objects | .content | strings')
    if [ -n "$whole" ]; then
      add_workflow_reasons "$(printf '%s\n' "$whole" | al_workflow_file_risks)"
    fi
    add_workflow_reasons "$(al_json '.tool_input | objects | (.new_string, (.edits // [] | .[]? | .new_string)) | strings' | al_workflow_risks)"
  fi
fi

# --- shell commands -----------------------------------------------------------

# A command that takes too long to check is refused, so the hook's own timeout
# never lets it through unchecked. AL_HOOK_TIME_LIMIT can lower the 40 seconds,
# never raise it.
TIME_LIMIT=40
case "${AL_HOOK_TIME_LIMIT:-}" in
  ''|*[!0-9]*) ;;
  *) [ "${#AL_HOOK_TIME_LIMIT}" -le 2 ] && [ "$AL_HOOK_TIME_LIMIT" -lt 40 ] && TIME_LIMIT=$AL_HOOK_TIME_LIMIT ;;
esac
check_time() {
  if [ "$SECONDS" -ge "$TIME_LIMIT" ]; then
    al_deny "This command took more than $TIME_LIMIT seconds to check. Split it into shorter commands."
  fi
}

# The text the checks read. The body of a heredoc that cat writes to a file is
# data such as a review, not a command, so it is skipped, but only in one plain
# shape: the first line is cat > <plain path> <<'X' or cat <<'X' > <plain path>
# (or <<"X" or <<\X), and nothing but blank lines follows the closing
# delimiter, since a later line could run the file. Any other heredoc is read
# whole.
data_free_text() {
  printf '%s\n' "$1" | awk '
    { full = full $0 "\n" }
    state == 1 { t = $0; if (dash) sub(/^\t+/, "", t); if (t == skip) state = 2; next }
    state == 2 { if ($0 ~ /[^ \t]/) late = 1; next }
    state == 0 && $0 !~ /[^ \t]/ { next }
    state == 0 {
      first = $0
      if (match($0, /^[ \t]*cat[ \t]*>[ \t]*[A-Za-z0-9_.\/~+-]+[ \t]*<<-?[ \t]*(\047[A-Za-z0-9_.-]+\047|"[A-Za-z0-9_.-]+"|\\[A-Za-z0-9_.-]+)[ \t]*$/)) {
        d = $0; sub(/^.*<<-?[ \t]*/, "", d); sub(/[ \t]*$/, "", d); gsub(/["\047\\]/, "", d)
        dash = ($0 ~ /<<-/); skip = d; state = 1; next
      }
      if (match($0, /^[ \t]*cat[ \t]*<<-?[ \t]*(\047[A-Za-z0-9_.-]+\047|"[A-Za-z0-9_.-]+"|\\[A-Za-z0-9_.-]+)[ \t]*>[ \t]*[A-Za-z0-9_.\/~+-]+[ \t]*$/)) {
        d = $0; sub(/^.*<<-?[ \t]*/, "", d); sub(/[ \t]*>.*$/, "", d); gsub(/["\047\\]/, "", d)
        dash = ($0 ~ /<<-/); skip = d; state = 1; next
      }
      state = 3
    }
    END { printf "%s", ((state == 2 && !late) ? first "\n" : full) }'
}

# segments <text>: one segment per line, quotes and backslashes dropped, cut
# at ; & | ( ) backticks and newlines.
segments() {
  # shellcheck disable=SC2020 # one character for one, on purpose
  printf '%s\n' "$1" | sed -E 's/[0-9]*>&[0-9-]*/ /g; s/&>/>/g; s/[0-9]+>/>/g' \
    | tr -d "\"'\\\\" | tr ';&|()`' '\n\n\n\n\n\n' \
    | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//' | grep -v '^$'
}

# words <segment>: one word per line, also cut at < and >.
words() {
  printf '%s\n' "$1" | tr '<>' '  ' | tr ' ' '\n' | grep -v '^$'
}

# has_word <regex> <words>: one of the words matches the whole regex.
has_word() { printf '%s\n' "$2" | grep -Eq -- "^($1)\$"; }

current_branch() { git -C "$CWD" rev-parse --abbrev-ref HEAD 2>/dev/null; }

in_prefix() { case "$1" in "$BRANCH_PREFIX"?*) return 0 ;; esac; return 1; }

# check_push <segment>: a segment with git and push in it.
check_push() {
  local seg=$1 w after=0 skip=0 force=0 lease=0 delete=0 remote="" refs="" r src dst branch moved=$MOVES
  case "$seg" in
    *'$'*|*'*'*|*'~'*|*'{'*)
      al_add_reason "A push whose branch the hard stops can't read (a variable or a pattern). Name the branch: git push origin ${BRANCH_PREFIX}<task>."
      return ;;
  esac
  for w in $(words "$seg"); do
    if [ "$after" = 0 ]; then
      case "$w" in -C|--git-dir|--git-dir=*|--work-tree|--work-tree=*) moved=1 ;; push) after=1 ;; esac
      continue
    fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      --force-with-lease*|--force-if-includes) lease=1 ;;
      --force) force=1 ;;
      --delete) delete=1 ;;
      --all|--mirror|--prune) al_add_reason "git push $w pushes more than the loop's branch." ;;
      -o|--push-option|--receive-pack|--exec|--repo) skip=1 ;;
      --*) ;;
      -*) case "$w" in *f*) force=1 ;; esac
          case "$w" in *d*) delete=1 ;; esac ;;
      *) if [ -z "$remote" ]; then remote=$w; else refs="$refs $w"; fi ;;
    esac
  done
  [ "$after" = 1 ] || return 0
  [ -n "$refs" ] || refs=HEAD
  for r in $refs; do
    case "$r" in +*) force=1; r=${r#+} ;; esac
    src=${r%%:*}
    if [ "$src" = "$r" ]; then dst=$r; else dst=${r#*:}; fi
    case "$dst" in
      HEAD)
        if [ "$moved" = 1 ]; then
          al_add_reason "A push from another folder must name its branch: git push origin ${BRANCH_PREFIX}<task>."
          continue
        fi
        dst=$(current_branch) ;;
    esac
    branch=${dst#refs/heads/}
    if [ "$branch" = "$MEDIA_BRANCH" ]; then
      if [ "$delete" = 1 ] || [ -z "$src" ] || [ "$force" = 1 ] || [ "$lease" = 1 ]; then
        al_add_reason "Only a plain push to $MEDIA_BRANCH: it is shared, so no force-push or delete."
      fi
    elif [ "$branch" = "$MAIN_BRANCH" ]; then
      al_add_reason "Push to $MAIN_BRANCH. Merge through a PR."
      continue
    elif ! in_prefix "$branch"; then
      al_add_reason "Push to ${branch:-an unknown branch}, outside the loop's ${BRANCH_PREFIX} branches."
      continue
    fi
    [ "$delete" = 1 ] || [ -z "$src" ] || check_pushed_ci "$src" "$moved"
  done
  # --force, -f or a + refspec overrides a lease given beside it.
  if [ "$force" = 1 ]; then
    al_add_reason "Force-push without a lease. Use --force-with-lease alone."
  fi
}

# check_pushed_ci <ref> <moved>: the commit about to be pushed changes no
# gate file or other CI system, and its new or changed workflows pass
# al_workflow_risks. A workflow runs from the pushed branch, so this is the
# last look before it does.
check_pushed_ci() {
  local ref=$1 moved=$2 sha base st a b f risks top
  # Paths in a diff's pathspec are relative to the folder git runs in, so run
  # it at the top of the work tree.
  top=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || top=$CWD
  # HEAD and its kin belong to one work tree. After cd or -C the hook can't
  # tell which, so it would check another commit than the one pushed.
  if [ "$moved" = 1 ]; then
    case "$ref" in HEAD*|@|@[~^]*|*@\{*|*_HEAD*)
      al_add_reason "A push from another folder that names $ref. Name the branch, or push from the worktree itself."; return ;;
    esac
  fi
  if ! sha=$(git -C "$top" rev-parse --verify --quiet "$ref^{commit}" 2>/dev/null); then
    # git can't push what it can't find, unless the push runs in another folder.
    [ "$moved" = 1 ] && al_add_reason "A push from another folder whose CI changes the hard stops can't read. Push from the worktree itself."
    return
  fi
  if ! git -C "$top" rev-parse --verify --quiet "refs/remotes/origin/$MAIN_BRANCH" >/dev/null 2>&1; then
    al_add_reason "origin/$MAIN_BRANCH isn't fetched, so the CI changes on $ref can't be checked. Fetch it first."
    return
  fi
  # A branch with no history in common with main, such as the media branch,
  # is compared with an empty tree.
  base=$(git -C "$top" merge-base "refs/remotes/origin/$MAIN_BRANCH" "$sha" 2>/dev/null) \
    || base=4b825dc642cb6eb9a060e54bf8d69288fbee4904
  while IFS="$(printf '\t')" read -r st a b; do
    [ -n "$st" ] || continue
    for f in "$a" "$b"; do
      [ -n "$f" ] || continue
      if printf '%s' "$f" | grep -Eq -- "$AL_OTHER_CI_RE"; then
        al_add_reason "The push changes $f, another CI system's config. Only the human changes it."
      elif al_is_gate_path "$f"; then
        al_add_reason "The push changes $f, a gate workflow. Only the human changes it."
      fi
    done
    f=${b:-$a}
    if ! al_is_workflow_path "$f" || al_is_gate_path "$f"; then continue; fi
    case "$st" in
      A*|C*|R*) risks=$(git -C "$top" show "$sha:$f" 2>/dev/null | al_workflow_file_risks) ;;
      M*|T*) risks=$( { git -C "$top" diff -U0 "$base" "$sha" -- "$f" | sed -n 's/^+\([^+]\)/\1/p; s/^+$//p' | al_workflow_risks
                       git -C "$top" diff -U0 "$base" "$sha" -- "$f" | grep -Eq '^-permissions:' \
                         && ! git -C "$top" show "$sha:$f" 2>/dev/null | grep -Eq '^permissions:' \
                         && echo "removes its top-level permissions:"; } ) ;;
      *) risks="" ;;
    esac
    while IFS= read -r r; do
      [ -n "$r" ] && al_add_reason "The push carries a workflow the loop may not write: $f $r. Ask the human."
    done <<RISK_EOF
$risks
RISK_EOF
  done <<DIFF_EOF
$(git -C "$top" diff --name-status -M "$base" "$sha" -- .github .gitlab-ci.yml .circleci .buildkite '*/.gitlab-ci.yml' 2>/dev/null)
DIFF_EOF
}

# gh_sub <segment>: prints gh's command group and subcommand, such as "pr merge".
gh_sub() {
  local w seen=0 skip=0 out=""
  for w in $(words "$1"); do
    if [ "$seen" = 0 ]; then case "$w" in gh|*/gh) seen=1 ;; esac; continue; fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$w" in
      -R|--repo|--hostname) skip=1 ;;
      -*) ;;
      *) out="$out $w"; [ "$(printf '%s' "$out" | wc -w | tr -d ' ')" = 2 ] && break
         [ "$w" = api ] && break ;;
    esac
  done
  printf '%s' "${out# }"
}

# gh_api_parts <segment>: sets API_METHOD and API_ENDPOINT.
gh_api_parts() {
  local w skip=0 seen=0 method="" input=0
  API_ENDPOINT=""
  for w in $(words "$1"); do
    if [ "$seen" = 0 ]; then [ "$w" = api ] && seen=1; continue; fi
    if [ "$skip" = 1 ]; then
      [ "$method" = "?" ] && method=$(printf '%s' "$w" | tr '[:lower:]' '[:upper:]')
      skip=0; continue
    fi
    case "$w" in
      -X|--method) method="?"; skip=1 ;;
      -X*) method=$(printf '%s' "${w#-X}" | tr -d '=' | tr '[:lower:]' '[:upper:]') ;;
      -[a-zA-Z]*X) method="?"; skip=1 ;;
      -[a-zA-Z]*X*) method=$(printf '%s' "${w#*X}" | tr -d '=' | tr '[:lower:]' '[:upper:]') ;;
      --method=*) method=$(printf '%s' "${w#--method=}" | tr '[:lower:]' '[:upper:]') ;;
      -f|-F|--field|--raw-field|--input) input=1; skip=1 ;;
      -f*|-F*|--field=*|--raw-field=*|--input=*) input=1 ;;
      -H|--header|-q|--jq|-t|--template|-p|--preview|--hostname|--cache) skip=1 ;;
      -*) ;;
      *) if [ -z "$API_ENDPOINT" ]; then API_ENDPOINT=${w%%\?*}; API_ENDPOINT=${API_ENDPOINT#/}; fi ;;
    esac
  done
  if [ -n "$method" ] && [ "$method" != "?" ]; then API_METHOD=$method
  elif [ "$input" = 1 ]; then API_METHOD=POST
  else API_METHOD=GET
  fi
}

check_gh() {
  local seg=$1 sub w prev="" n nums="" repo=""
  sub=$(gh_sub "$seg")
  case "$sub" in
    "pr merge")
      if [ "$IS_REVIEWER" = 1 ]; then al_add_reason "The cold reviewer only comments: no merges."; return; fi
      case " $seg " in *" --auto "*) al_add_reason "Auto-merge skips the merge gate. Merge with gh pr merge <number> once the gate passes."; return ;; esac
      for w in $(words "$seg"); do
        case "$prev" in -R|--repo) repo=$w ;; esac
        case "$w" in
          --repo=*) repo=${w#--repo=} ;;
          */pull/[0-9]*) n=${w##*/pull/}; nums="$nums ${n%%[!0-9]*}" ;;
          *[!0-9]*) ;;
          *) nums="$nums $w" ;;
        esac
        prev=$w
      done
      nums=$(printf '%s\n' "$nums" | tr ' ' '\n' | sort -u | grep -v '^$')
      if [ "$(printf '%s\n' "$nums" | grep -c .)" != 1 ]; then
        al_add_reason "A merge whose PR the hard stops can't read. Merge with gh pr merge <number>."
      else
        MERGE_PRS="$MERGE_PRS ${nums}@${repo:--}"
      fi
      ;;
    "pr review")
      if [ "$IS_REVIEWER" = 1 ]; then
        case " $seg " in *" --approve "*|*" -a "*|*" --request-changes "*|*" -r "*) al_add_reason "The cold reviewer only comments: no approvals or requested changes." ;; esac
      elif [ -n "$AGENT_TYPE" ]; then
        al_add_reason "Only the cold reviewer posts PR reviews. Reply on the review's threads instead."
      fi
      ;;
    "pr close"|"pr ready"|"pr edit"|"pr reopen")
      [ "$IS_REVIEWER" = 1 ] && al_add_reason "The cold reviewer only comments: no gh $sub."
      ;;
    "repo edit"|"repo rename"|"repo archive"|"repo delete"|"repo sync"|"secret set"|"secret delete"|"variable set"|"variable delete"|"ruleset create"|"ruleset delete")
      al_add_reason "Repo settings, rules and secrets are the human's (gh $sub)."
      ;;
    api|"api "*) check_gh_api "$seg" ;;
  esac
}

check_gh_api() {
  local seg=$1 ep file
  gh_api_parts "$seg"
  ep=$API_ENDPOINT
  [ "$API_METHOD" = GET ] && return
  case "$ep" in
    graphql|*/graphql)
      if printf '%s' "$TEXT" | grep -Eq 'mergePullRequest|enablePullRequestAutoMerge'; then
        al_add_reason "Merge with gh pr merge <number> so the merge gate can check it."
      fi
      if printf '%s' "$TEXT" | grep -Eq 'BranchProtectionRule|Ruleset|archiveRepository|deleteRepository|updateRepository|transferRepository|deleteRef|updateRef|createRef|createCommitOnBranch'; then
        al_add_reason "Repo rules, settings and refs on the host are the human's. Commit with git and push the branch."
      fi
      if [ "$IS_REVIEWER" = 1 ]; then
        if printf '%s' "$TEXT" | grep -Eq 'APPROVE|REQUEST_CHANGES|resolveReviewThread|dismissPullRequestReview'; then
          al_add_reason "The cold reviewer only comments: no approvals, dismissals or resolved threads."
        fi
      elif [ -n "$AGENT_TYPE" ] && printf '%s' "$TEXT" | grep -Eq '(add|submit|update)PullRequestReview([^T]|$)'; then
        al_add_reason "Only the cold reviewer posts PR reviews. Reply on the review's threads instead."
      fi
      return
      ;;
  esac
  case "$ep" in
    */pulls/[0-9]*/merge|*/auto_merge|*/merges)
      al_add_reason "Merge with gh pr merge <number> so the merge gate can check it."; return ;;
  esac
  if printf '%s\n' "$ep" | grep -Eq 'rulesets|/protection|/collaborators|/keys(/|$)|/transfer$|/teams/|/hooks(/|$)|/environments|/actions/(secrets|variables|permissions)|/invitations|^(https?://[^/]+(/api/v3)?/)?repos/[^/]+/[^/]+/?$'; then
    al_add_reason "Repo settings, rules, keys and collaborators are the human's ($API_METHOD $ep)."
    return
  fi
  case "$ep" in
    */git/refs|*/git/refs/*|*/branches/*/rename)
      al_add_reason "Branch changes through the API are the human's ($API_METHOD $ep). Push the branch with git."; return ;;
  esac
  if printf '%s\n' "$ep" | grep -Eq "(heads|branches)/$MAIN_BRANCH(/|\$)" || has_word "branch=(refs/heads/)?$MAIN_BRANCH" "$(words "$seg")"; then
    al_add_reason "A write to $MAIN_BRANCH through the API. Merge through a PR."
    return
  fi
  case "$ep" in
    */contents/*.github/*|*/contents/.gitlab-ci.yml*|*/contents/*/.gitlab-ci.yml*|*/contents/.circleci/*|*/contents/.buildkite/*)
      al_add_reason "A CI file written through the API skips the hard stops' checks ($API_METHOD $ep). Commit it and push the branch."; return ;;
    */contents/*)
      if ! printf '%s\n' "$(words "$seg")" | grep -Eq '(^| )branch=[^ ]'; then
        al_add_reason "A file write through the API without -f branch=<branch> goes to the default branch. Name the branch."
        return
      fi
      ;;
  esac
  if [ "$IS_REVIEWER" = 1 ]; then
    case "$ep" in
      */pulls/[0-9]*/reviews|*/pulls/[0-9]*/comments|*/pulls/[0-9]*/comments/[0-9]*/replies) ;;
      *) al_add_reason "The cold reviewer only posts reviews and replies ($API_METHOD $ep)."; return ;;
    esac
    case "$ep" in
      */reviews)
        # The review's body may be on stdin from a heredoc, so read the whole command.
        if printf '%s' "$TEXT" | tr -d "\"'" | grep -Eq 'event[^,}]*(APPROVE|REQUEST_CHANGES)'; then
          al_add_reason "The cold reviewer only comments: no approvals or requested changes."
        fi
        file=$(printf '%s\n' "$seg" | sed -nE 's/.*--input[ =]([^ ]+).*/\1/p')
        if [ "$file" = - ]; then
          case "$CMD" in *'<<'*) ;; *) al_add_reason "Post the review from a file (--input <path>) so the hard stops can read it." ;; esac
        elif [ -n "$file" ]; then
          file=$(abs_path "$file")
          if [ -r "$file" ] && grep -Eq '"event"[[:space:]]*:[[:space:]]*"(APPROVE|REQUEST_CHANGES)"' "$file"; then
            al_add_reason "The cold reviewer only comments: no approvals or requested changes."
          fi
        fi
        ;;
    esac
  elif [ -n "$AGENT_TYPE" ]; then
    case "$ep" in
      */pulls/[0-9]*/reviews|*/pulls/[0-9]*/reviews/*)
        al_add_reason "Only the cold reviewer posts PR reviews. Reply on the review's threads instead." ;;
    esac
  fi
}

# Words that can write a file. With a protected path in the same command, the
# command is refused.
WRITE_WORDS_RE='rm|rmdir|mv|cp|tee|truncate|ln|chmod|chown|install|dd|unlink|rsync|patch|sed|awk|perl|ruby|node|python[0-9.]*|find|checkout|restore|apply'
# git subcommands the cold reviewer may not run in the loop's repo.
REVIEWER_GIT_RE='commit|merge|rebase|reset|revert|cherry-pick|tag|am|apply|stash|push|switch|checkout|restore|rm|mv|clean|update-ref|symbolic-ref'

# redirects_are_safe: every > in the command writes to a plain path that is
# no protected file, gate file or workflow, or duplicates a descriptor
# (2>&1). Anything it can't read, such as >(...) or a variable, isn't safe.
redirects_are_safe() {
  local r t
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    t=$(printf '%s' "$r" | sed -E 's/^>+[|&]?[[:space:]]*//')
    case "$r" in '>&'[0-9]*|'>&-') continue ;; esac
    case "$t" in ''|'('*|*'$'*|*'`'*|*'*'*|*'?'*|*'['*|*'{'*) return 1 ;; esac
    t=$(abs_path "$t")
    if is_protected_path "$t" || holds_run_state "$t" || al_is_gate_path "$t" || al_is_workflow_path "$t"; then
      return 1
    fi
  done <<REDIR_EOF
$(segments "$TEXT" | grep -oE '>+[|&]?[[:space:]]*[^[:space:];|&<>)]*')
REDIR_EOF
  return 0
}

check_segment() {
  local seg=$1 ws w a sub="" skip=0 after=0 protected=0 holds=0
  check_time
  ws=$(words "$seg")
  # One grep per rule for the whole segment, so a long command stays fast.
  while IFS= read -r w; do
    [ -n "$w" ] && al_add_reason "Credential file: $w."
  done <<CRED_EOF
$(credential_words "$ws")
CRED_EOF
  # Only a word that names a protected file, or ends like the run's GOAL.md or
  # marker, can be one once resolved.
  for w in $(printf '%s\n' "$ws" | grep -E -- "$PROTECTED_RE|GOAL\.md\$|active\$"); do
    is_protected_path "$w" && protected=1
  done
  # Words such as open(".github/workflows/x.yml","w") hold a path among
  # quotes and brackets: take the path-shaped part.
  for w in $(printf '%s\n' "$ws" | grep -oE -- "[^\"'(),;=\`]*\\.github[^\"'(),;=\`]*"); do
    a=$(abs_path "$w")
    case "${a%/}" in
      # The folders themselves: copying a workflow into one is fine, removing
      # or moving one takes the gate files with it.
      */.github|*/.github/workflows)
        if has_word 'rm|rmdir|mv|unlink|rsync|checkout|restore|-delete|-exec|-execdir|-ok' "$ws"; then protected=1; else WORKFLOW_MENTION=1; fi ;;
      *) if al_is_gate_path "$a"; then protected=1
         elif al_is_workflow_path "$w"; then WORKFLOW_MENTION=1
         fi ;;
    esac
  done
  if has_word 'rm|rmdir|mv|unlink|find' "$ws"; then
    for w in $ws; do
      case "$w" in -*|*=*) ;; *) holds_run_state "$w" && holds=1 ;; esac
    done
  fi
  [ "$protected" = 1 ] && PROTECTED_MENTION=1
  if [ "$holds" = 1 ] && { has_word 'rm|rmdir|mv|unlink' "$ws" || { has_word find "$ws" && has_word '-delete|-exec|-execdir' "$ws"; }; }; then
    al_add_reason "Removing or moving the loop run's state."
  fi
  if has_word 'git|.*/git' "$ws"; then
    for w in $ws; do
      if [ "$after" = 0 ]; then case "$w" in git|*/git) after=1 ;; esac; continue; fi
      if [ "$skip" = 1 ]; then skip=0; continue; fi
      case "$w" in -C|-c|--git-dir|--work-tree) skip=1 ;; -*) ;; *) sub=$w; break ;; esac
    done
    has_word push "$ws" && check_push "$seg"
    case " $seg " in
      *" worktree remove "*)
        w=$(printf '%s\n' "$seg" | sed -E 's/.* worktree remove //' | tr ' ' '\n' | grep -v '^-' | head -n 1)
        case "$(basename "${w:-.}")" in
          "$WORKTREE_PREFIX"*) ;;
          *) al_add_reason "Removing worktree ${w:-?}, which the loop didn't create (its folder lacks the $WORKTREE_PREFIX prefix)." ;;
        esac ;;
    esac
    if [ "$IS_REVIEWER" = 1 ] && [ -n "$sub" ] && has_word "$REVIEWER_GIT_RE" "$sub"; then
      al_add_reason "The cold reviewer only comments: git $sub can change the repo. Check out another commit with git worktree add --detach <temp dir> <sha>."
    fi
  fi
  if [ "$IS_REVIEWER" = 1 ] && has_word '(.*/)?resolve-thread\.sh' "$ws"; then
    al_add_reason "The cold reviewer only comments: no resolved threads (resolve-thread.sh)."
  fi
  if has_word 'gh|.*/gh' "$ws"; then check_gh "$seg"; fi
}

if [ -n "$CMD" ]; then
  TEXT=$(data_free_text "$CMD")
  # A command that changes folder pushes from somewhere the hook can't see.
  MOVES=0
  PROTECTED_MENTION=0
  WORKFLOW_MENTION=0
  printf '%s\n' "$TEXT" | grep -Eq '(^|[^[:alnum:]_-])(cd|pushd)([[:space:]]|$)' && MOVES=1
  while IFS= read -r seg; do
    [ -n "$seg" ] && check_segment "$seg"
  done <<SEG_EOF
$(segments "$TEXT")
SEG_EOF

  # A protected path anywhere in the command, with anything that can write
  # anywhere in it. Reading one with cat, grep or git passes.
  if [ "$PROTECTED_MENTION" = 1 ] || [ "$WORKFLOW_MENTION" = 1 ]; then
    ALL_WORDS=$(words "$(segments "$TEXT" | tr '\n' ' ')")
    WRITES=0
    if has_word "$WRITE_WORDS_RE" "$ALL_WORDS" || ! redirects_are_safe; then WRITES=1; fi
    if [ "$PROTECTED_MENTION" = 1 ] && [ "$WRITES" = 1 ]; then
      al_add_reason "A write to a protected file (a gate workflow, another CI system's config, agent hooks, or the run's GOAL.md and marker)."
    fi
    # A write to another workflow: the whole command, heredoc bodies included,
    # is the text it may write. The push check below reads the file itself.
    if [ "$WORKFLOW_MENTION" = 1 ] && [ "$WRITES" = 1 ]; then
      add_workflow_reasons "$(printf '%s\n' "$CMD" | al_workflow_risks)"
    fi
  fi

  # A named agent other than the reviewer never sends the verdict marker.
  if [ "$IS_REVIEWER" = 0 ] && [ -n "$AGENT_TYPE" ]; then
    case "$TEXT" in *loop-review:*) al_add_reason "Only the cold reviewer posts a loop-review verdict." ;; esac
  fi

  while IFS= read -r pat; do
    [ -n "$pat" ] || continue
    printf '%s' "$TEXT" | grep -Eq -- "$pat" 2>/dev/null
    case $? in
      0) al_add_reason "The run's GOAL.md lists this as ask-first (deny: $pat)." ;;
      1) ;;
      *) al_add_reason "The deny pattern \"$pat\" in GOAL.md won't parse as an extended regex, so nothing can run until the human fixes it." ;;
    esac
  done <<DENY_EOF
$(al_settings deny)
DENY_EOF
fi
# --- MCP tools -------------------------------------------------------------------

# Claude Code and Codex name them mcp__<server>__<tool>. Cursor's preToolUse
# names them MCP:<tool>, and its beforeMCPExecution gives the bare tool name.
MCP_TOOL=""
case "$TOOL" in
  mcp__*|MCP:*) MCP_TOOL=$TOOL ;;
  *) [ "$EVENT" = beforeMCPExecution ] && MCP_TOOL=$TOOL ;;
esac

if [ -n "$MCP_TOOL" ]; then
  case "$MCP_TOOL" in
    *merge_pull_request*|*merge_pr*|*mergePullRequest*)
      pr=$(printf '%s' "$MCP_INPUT" | jq -r '.pullNumber // .pull_number // .pr_number // .number // empty' 2>/dev/null)
      repo=$(printf '%s' "$MCP_INPUT" | jq -r 'if .owner and .repo then "\(.owner)/\(.repo)" else empty end' 2>/dev/null)
      MERGE_PRS="$MERGE_PRS ${pr:-UNKNOWN}@${repo:--}"
      ;;
    *enable_auto_merge*|*auto_merge*)
      al_add_reason "Auto-merge skips the merge gate. Merge with gh pr merge <number> once the gate passes."
      ;;
  esac
  if [ "$IS_REVIEWER" = 1 ]; then
    case "$MCP_TOOL" in
      *merge*|*approve*|*resolve*|*push*|*create_or_update_file*|*delete_file*|*update_pull_request*)
        al_add_reason "The cold reviewer only comments ($MCP_TOOL)." ;;
    esac
    case "$MCP_INPUT" in *'"APPROVE"'*|*'"REQUEST_CHANGES"'*)
      al_add_reason "The cold reviewer only comments: no approvals or requested changes." ;;
    esac
  elif [ -n "$AGENT_TYPE" ]; then
    # Only a PR review carries a verdict the merge gate reads. Tracker writes
    # (a task description sent back whole, which may quote the marker) pass.
    case "$MCP_TOOL" in *review*|*Review*)
      case "$MCP_INPUT" in *loop-review:*)
        al_add_reason "Only the cold reviewer posts a loop-review verdict." ;;
      esac ;;
    esac
  fi
fi

# --- the merge gate ----------------------------------------------------------------

check_time

for item in $(printf '%s' "$MERGE_PRS" | tr ' ' '\n' | sort -u); do
  pr=${item%@*}
  repo=${item#*@}
  [ "$repo" = - ] && repo=""
  if [ "$pr" = UNKNOWN ]; then
    al_add_reason "A merge whose PR number the harness can't read. Merge with gh pr merge <number>."
    continue
  fi
  if ! out=$("$HARNESS_DIR/merge-gate.sh" "$pr" "$CWD" "$repo" 2>&1); then
    al_add_reason "Merge gate failed for PR $pr:
$out"
  fi
done

al_finish
