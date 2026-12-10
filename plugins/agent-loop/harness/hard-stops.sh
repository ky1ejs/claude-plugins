#!/usr/bin/env bash
# Pre-tool hook: the loop's hard stops (LOOP.md: Hard stops).
#
# Reads the hook's JSON on stdin and blocks, with exit 2, a step that would:
#   - push to the main branch, force-push without --force-with-lease, or
#     force-push or delete a branch outside the loop's prefix
#   - read or write credential files
#   - write CI configuration, agent hook settings, or the run's GOAL.md and
#     active marker, or remove the folder that holds them
#   - match a "- deny: <regex>" line in the run's GOAL.md (deploy commands,
#     migrations, anything else the human listed)
#   - merge a PR that fails the merge gate (merge-gate.sh), or merge in a way
#     the gate can't check
#   - post a loop-review verdict from any agent but the cold reviewer
#   - change anything while running as the cold reviewer
#
# Shell commands are split into words the way a shell would (quotes, chains,
# subshells, "bash -c"), then checked word by word. That catches an agent's
# ordinary commands, not a determined bypass such as a script that pushes for
# it. The repo host's branch rules are the stronger layer for pushes and merges.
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
MCP_INPUT=$(al_json '(if (.tool_input | type) == "string" then (.tool_input | try fromjson catch {}) else .tool_input end) | tojson')

BRANCH_PREFIX=$(al_setting branch-prefix "loop/")
WORKTREE_PREFIX=$(al_setting worktree-prefix "loop-")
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
    CMD=""
    ;;
esac

# The run's state: the marker, its folder and the run folder. Removing any of
# them, or a folder above them, turns the harness off.
COMMON=$(al_common_dir "$CWD")
STATE_PATHS="$COMMON/loop/active
$COMMON/loop
$AL_RUN_DIR"

# --- patterns -------------------------------------------------------------

ENV_ALLOWED='\.env\.(example|sample|template|dist|defaults)'
CRED_RE='(^|[^[:alnum:]_.])\.env(rc)?([.][[:alnum:]_-]+)?$|(^|/)\.env(rc)?([.][[:alnum:]_-]+)?/|(^|[/~])\.ssh(/|$)|(^|/)id_(rsa|dsa|ecdsa|ed25519)|\.aws/credentials|(^|/)\.npmrc$|(^|/)\.pypirc$|(^|/)\.netrc$|(^|/)\.git-credentials$|\.docker/config\.json|\.kube/config|\.config/gcloud|\.config/gh/hosts\.yml'
# Key files: only for words that don't start with a dot, so jq paths such as
# .data.key don't match.
KEYFILE_RE='^[^.].*[[:alnum:]_-]\.(pem|p12|pfx|key)$'
PROTECTED_RE='\.github/workflows/|\.gitlab-ci\.yml|\.circleci/|\.buildkite/|\.claude/settings[^/]*\.json|\.codex/|\.cursor/hooks\.json|(^|/)loop/active$|(^|/)loop/.*GOAL\.md$'

# is_credential_path <word>
is_credential_path() {
  local w
  w=$(printf '%s' "$1" | sed -E "s/$ENV_ALLOWED//g")
  printf '%s' "$w" | grep -Eq -- "$CRED_RE" && return 0
  printf '%s' "$1" | grep -Eq -- "$KEYFILE_RE"
}

is_protected_path() {
  local p=$1
  printf '%s' "$p" | grep -Eq -- "$PROTECTED_RE" && return 0
  case "$p" in "$AL_RUN_DIR/GOAL.md") return 0 ;; esac
  return 1
}

# A new run's GOAL.md may be created while another run is active. Existing
# ones are locked.
is_new_goal_file() {
  case "$1" in */GOAL.md) ;; *) return 1 ;; esac
  [ "$1" != "$AL_RUN_DIR/GOAL.md" ] && [ ! -e "$1" ]
}

# al_join <path> <base-dir>: an absolute path, with . and .. left as they
# are. Prints UNKNOWN for a path the shell would expand.
al_join() {
  local p=$1 base=$2
  case "$p" in
    *'$'*|*'`'*) printf 'UNKNOWN\n'; return ;;
    '~') p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    # ~-, ~+, ~user and ~N name folders the hook doesn't track.
    \~*) printf 'UNKNOWN\n'; return ;;
  esac
  case "$p" in
    /*) ;;
    *) [ "$base" = UNKNOWN ] && { printf 'UNKNOWN\n'; return; }; p="$base/$p" ;;
  esac
  printf '%s\n' "$p"
}

# al_phys <abs-path>: the path as the kernel reads it, one part at a time
# from the left, following each symlink (a relative one from the link's own
# folder) and taking .. after that. Prints UNRESOLVED past 40 links.
al_phys() {
  local rest=${1#/} cur="" comp t hops=0
  while [ -n "$rest" ]; do
    case "$rest" in
      */*) comp=${rest%%/*}; rest=${rest#*/} ;;
      *) comp=$rest; rest="" ;;
    esac
    case "$comp" in
      ''|.) continue ;;
      ..) cur=${cur%/*}; continue ;;
    esac
    if [ -L "$cur/$comp" ]; then
      hops=$((hops + 1))
      t=$(readlink "$cur/$comp") || t=""
      if [ "$hops" -gt 40 ] || [ -z "$t" ]; then printf 'UNRESOLVED\n'; return; fi
      case "$t" in /*) cur="" ;; esac
      t=${t#/}
      if [ -n "$rest" ]; then rest="$t/$rest"; else rest=$t; fi
      continue
    fi
    cur="$cur/$comp"
  done
  printf '%s\n' "${cur:-/}"
}

# reviewer_refuse <message> <path>: adds the reason, with a hint when the
# path is relative after a folder change.
reviewer_refuse() {
  case "$2" in
    *'$'*|*'`'*) al_add_reason "$1 The hook can't expand a variable or a command substitution, so name the path in full." ;;
    /*|'~'|\~/*) al_add_reason "$1" ;;
    *) if [ "$SEG_DIR" = UNKNOWN ]; then al_add_reason "$1 After cd, pushd or popd, give each path the reviewer writes in full."; else al_add_reason "$1"; fi ;;
  esac
}

# reviewer_may_write <abs-path, as joined by al_join>: /dev/null, or a temp
# folder outside the repo, both with .. folded as text and as the kernel
# resolves it.
reviewer_may_write() {
  local p top ctop gtop root phys folded in_tmp=0 tmpdir="" x
  [ "$1" = UNKNOWN ] && return 1
  # The shell expands globs and braces after the hook has checked the
  # command, so a path with them is refused: name each file.
  case "$1" in *[*?[]*|*"{"*"}"*) return 1 ;; esac
  folded=$(al_abs "$1" /)
  [ "$folded" = /dev/null ] && return 0
  phys=$(al_phys "$1")
  [ "$phys" = UNRESOLVED ] && return 1
  [ -n "${TMPDIR:-}" ] && tmpdir=$(al_phys "${TMPDIR%/}")
  for x in "$folded" "$phys"; do
    in_tmp=0
    case "$x" in /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*) in_tmp=1 ;; esac
    if [ -n "${TMPDIR:-}" ]; then
      case "$x" in "${TMPDIR%/}"/*|"$tmpdir"/*) in_tmp=1 ;; esac
    fi
    [ "$in_tmp" = 1 ] || return 1
  done
  top=$(git -C "$SEG_DIR" rev-parse --show-toplevel 2>/dev/null) || top=""
  ctop=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null) || ctop=""
  # The -C folder's checkout, and the main checkout that holds the shared
  # .git, count too.
  gtop=$(git -C "${git_dir:-$SEG_DIR}" rev-parse --show-toplevel 2>/dev/null) || gtop=""
  for root in "$top" "$ctop" "$gtop" "${COMMON:-}" "${COMMON%/.git}"; do
    [ -n "$root" ] || continue
    for x in "$root" "$(al_phys "$root")"; do
      for p in "$folded" "$phys"; do
        case "$p" in "$x"|"$x"/*) return 1 ;; esac
      done
    done
  done
  return 0
}

# al_abs <path> <base-dir>: an absolute path with . and .. folded, without
# touching the disk. Prints UNKNOWN for a path the shell would expand.
al_abs() {
  local p=$1 base=$2
  case "$p" in
    *'$'*|*'`'*) printf 'UNKNOWN'; return ;;
    '~') p=$HOME ;;
    \~/*) p="$HOME/${p#\~/}" ;;
    \~*) printf 'UNKNOWN'; return ;;
  esac
  case "$p" in
    /*) ;;
    *) [ "$base" = UNKNOWN ] && { printf 'UNKNOWN'; return; }; p="$base/$p" ;;
  esac
  printf '%s\n' "$p" | awk -F/ '{
    n = 0
    for (i = 1; i <= NF; i++) {
      if ($i == "" || $i == ".") continue
      if ($i == "..") { if (n > 0) n--; continue }
      parts[++n] = $i
    }
    out = ""
    for (i = 1; i <= n; i++) out = out "/" parts[i]
    print (out == "" ? "/" : out)
  }'
}

# physical <abs-path>: the path with symlinks resolved, where it exists.
physical() {
  if [ -d "$1" ]; then
    (cd -P "$1" 2>/dev/null && pwd)
  elif [ -d "$(dirname "$1")" ]; then
    printf '%s/%s' "$(cd -P "$(dirname "$1")" 2>/dev/null && pwd)" "$(basename "$1")"
  else
    printf '%s' "$1"
  fi
}

# touches_run_state <abs-path>: true when the path is the run's state or a
# folder above it.
touches_run_state() {
  local p=$1 pp s sp
  [ "$p" = UNKNOWN ] && return 1
  pp=$(physical "$p")
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    sp=$(physical "$s")
    case "$s/" in "$p"/*|"$pp"/*) return 0 ;; esac
    case "$sp/" in "$p"/*|"$pp"/*) return 0 ;; esac
  done <<STATE_EOF
$STATE_PATHS
STATE_EOF
  return 1
}

# --- file tools ---------------------------------------------------------------

if [ -n "$PATHS" ]; then
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if is_credential_path "$p"; then
      al_add_reason "$p looks like a credential file. The loop doesn't read or write those."
    fi
    if [ "$IS_READ" = 0 ]; then
      if is_protected_path "$p" && ! is_new_goal_file "$p"; then
        al_add_reason "$p is CI configuration, agent hook settings or the run's own settings. The loop doesn't change those."
      fi
      # The reviewer may write its review files to a temp folder outside
      # the repo, with a file tool as with the shell.
      if [ "$IS_REVIEWER" = 1 ] && ! SEG_DIR=$CWD reviewer_may_write "$(al_join "$p" "$CWD")"; then
        al_add_reason "The cold reviewer only comments. It doesn't edit files ($TOOL)."
      fi
    fi
  done <<PATHS_EOF
$PATHS
PATHS_EOF
fi

# --- shell commands -------------------------------------------------------------

SEP=$(printf '\036')

# split_words <command>: one shell word per line, with a SEP line between
# simple commands. Quotes are removed, chains (&& || ; | &), subshells and
# command substitutions split commands, and > is its own word.
split_words() {
  printf '%s' "$1" | awk -v sep="$SEP" -v comments="${SPLIT_COMMENTS:-0}" -v ansi="${SPLIT_ANSI:-1}" '
    # A word with an escape inside $'"'"'...'"'"' keeps a leading $'"'"', since the
    # hook does not decode the escape: a path then reads as unknown, and a
    # script for sh -c or eval is refused.
    function flush() { if (inword) { gsub(/\n/, " ", w); if (esc) w = "$'"'"'" w; print w; w = ""; inword = 0; qw = 0; esc = 0 } }
    function brk() { flush(); print sep }
    { text = text (NR > 1 ? "\n" : "") $0 }
    END {
      n = length(text); q = ""; w = ""; inword = 0
      for (i = 1; i <= n; i++) {
        c = substr(text, i, 1)
        if (q == "'"'"'") { if (c == "'"'"'") q = ""; else w = w c; continue }
        # $'"'"'...'"'"' ends only at a quote no backslash escapes.
        if (q == "A") {
          if (c == "\\" && i < n) { i++; w = w substr(text, i, 1); esc = 1; continue }
          if (c == "'"'"'") q = ""; else w = w c
          continue
        }
        if (q == "\"") {
          if (c == "\\" && i < n) { i++; w = w substr(text, i, 1); continue }
          if (c == "\"") q = ""; else w = w c
          continue
        }
        if (c == "\\") { if (i < n) { i++; c2 = substr(text, i, 1); if (c2 != "\n") { w = w c2; inword = 1; qw = 1 } }; continue }
        # A # that starts a word starts a comment, to the line end, in the
        # pass that reads comments (see SPLIT_COMMENTS).
        # Inside backticks a comment ends at the closing backtick.
        if (comments == 1 && c == "#" && !inword) {
          while (i < n && substr(text, i + 1, 1) != "\n" && !(bt && substr(text, i + 1, 1) == "`")) i++
          continue
        }
        if (c == "`") bt = !bt
        # $$ is the process id of the shell, so a quote after it opens a plain
        # single-quoted string, not a $'"'"'...'"'"' one.
        if (c == "$" && substr(text, i + 1, 1) == "$") { w = w "$$"; inword = 1; i++; continue }
        # bash reads $'"'"'...'"'"' with escapes; dash, sh on many systems,
        # reads $ and a plain quote. SPLIT_ANSI picks the reading.
        if (ansi == 1 && c == "$" && substr(text, i + 1, 1) == "'"'"'") { q = "A"; inword = 1; qw = 1; i++; continue }
        if (c == "'"'"'" || c == "\"") { q = c; inword = 1; qw = 1; continue }
        if (c == " " || c == "\t") { flush(); continue }
        # { and } group commands only as words of their own; inside a word,
        # such as gh api repos/{owner}/{repo}, they are plain characters.
        if ((c == "{" || c == "}") && !inword) {
          c2 = substr(text, i + 1, 1)
          if (i == n || c2 == " " || c2 == "\t" || c2 == "\n" || c2 == ";") { brk(); continue }
        }
        if (c == "\n" || c == ";" || c == "&" || c == "|" || c == "(" || c == ")" || c == "`") { brk(); continue }
        if (c == "$" && substr(text, i + 1, 1) == "(") { brk(); i++; continue }
        if (c == ">" || c == "<") {
          # An unquoted number joined to the redirect (2>file) names a
          # descriptor, not a word of the command.
          if (inword && !qw && w ~ /^[0-9]+$/) { w = ""; inword = 0 }
          flush()
          while (substr(text, i + 1, 1) == ">") i++
          if (substr(text, i + 1, 1) == "&") {
            # 2>&1 or >&- copies or closes a descriptor and writes no file:
            # print >& and drop the number. >& file still writes the file.
            i++; j = i + 1
            while (substr(text, j, 1) ~ /[0-9]/) j++
            if (j == i + 1 && substr(text, j, 1) == "-") j++
            d = substr(text, j, 1)
            if (j > i + 1 && (j > n || d == " " || d == "\t" || d == "\n" || d == ";" || d == "|" || d == "&" || d == ")" || d == "`")) { print ">&"; i = j - 1; continue }
          }
          print c
          continue
        }
        w = w c; inword = 1
      }
      flush(); print sep
    }'
}

current_branch() {
  [ "$1" = UNKNOWN ] && return 0
  git -C "$1" rev-parse --abbrev-ref HEAD 2>/dev/null
}

MERGE_PRS=""

# check_push <dir> <words after "push">...
check_push() {
  local dir=$1 tok force=0 lease=0 delete=0 all=0 skip=0 n=0
  local refspecs="" target src dst spec in_prefix cur
  shift
  for tok in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$tok" in
      ">"|"<") skip=1 ;;
      ">&") ;;
      --force-with-lease|--force-with-lease=*|--force-if-includes) lease=1 ;;
      --force) force=1 ;;
      --delete) delete=1 ;;
      --all|--mirror|--branches|--tags) [ "$tok" = --tags ] || all=1 ;;
      -o|--push-option|--repo|--receive-pack|--exec) skip=1 ;;
      --*) ;;
      -*)
        case "$tok" in *f*) force=1 ;; esac
        case "$tok" in *d*) delete=1 ;; esac
        ;;
      *)
        n=$((n + 1))
        [ "$n" -gt 1 ] && refspecs="$refspecs $tok"
        ;;
    esac
  done

  if [ "$all" = 1 ]; then
    al_add_reason "git push --all or --mirror pushes branches the loop doesn't own."
    return 0
  fi
  cur=$(current_branch "$dir")
  if [ -z "$refspecs" ]; then
    if [ -z "$cur" ] || [ "$cur" = HEAD ]; then
      al_add_reason "Can't tell which branch this push targets (no branch named, and the folder it runs in isn't known). Name the branch: git push origin $BRANCH_PREFIX<goal>/<task>."
      return 0
    fi
    refspecs=$cur
  fi

  for spec in $refspecs; do
    case "$spec" in +*) force=1; spec=${spec#+} ;; esac
    case "$spec" in
      *:*) src=${spec%%:*}; dst=${spec#*:} ;;
      *) src=$spec; dst=$spec ;;
    esac
    [ -n "$src" ] || delete=1
    if [ "$dst" = HEAD ] || [ "$dst" = @ ]; then
      if [ -z "$cur" ] || [ "$cur" = HEAD ]; then
        al_add_reason "Can't tell which branch HEAD is in the folder this push runs in. Name the branch."
        continue
      fi
      dst=$cur
    fi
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

# check_worktree_remove <dir> <words after "remove">...
# reviewer_env <NAME=value>: git reads some settings from the environment,
# and these can run a command or point git at another repo.
reviewer_env() {
  case "$1" in
    GIT_PAGER=|GIT_PAGER=cat|PAGER=|PAGER=cat|GIT_TERMINAL_PROMPT=[01]|GIT_OPTIONAL_LOCKS=[01]|GIT_TRACE*=[0-9]|GIT_TRACE*=true|GIT_TRACE*=false) ;;
    # A trace setting with a path writes that file; HOME and XDG_CONFIG_HOME
    # pick the .gitconfig git loads.
    GIT_*=*|PAGER=*|EDITOR=*|VISUAL=*|HOME=*|XDG_CONFIG_HOME=*|SSH_ASKPASS*=*|SSH_AUTH_SOCK=*) al_add_reason "The cold reviewer only comments: ${1%%=*} can make git run a command or write a file." ;;
  esac
}

# check_reviewer_git <subcommand> <args...>: the cold reviewer runs only git
# commands that read, fetch remote-tracking refs, or add a worktree in a temp
# folder, so it can't move a branch, the checkout or the repo's settings.
check_reviewer_git() {
  local sub=${1:-} a bad="" pos=0 list=0
  # git reads a relative path from the -C folder, not the shell's.
  local base=${git_dir:-$SEG_DIR}
  [ $# -gt 0 ] && shift
  # Options of read commands that write a file or run a command.
  for a in "$@"; do
    case "$a" in
      # git takes any unique start of a long option, so most of these match
      # prefixes. Diff commands take --output only in full.
      --output|--output=*|--up*|--exe|--exe=*|--exec*|-O*|--op*|--ext-*|--textc*|--set-u*)
        al_add_reason "The cold reviewer only comments: git $sub $a can write a file or run a command."
        return ;;
    esac
  done
  case "$sub" in
    status|log|show|diff|rev-parse|ls-files|ls-tree|cat-file|blame|grep|merge-base|describe|shortlog|rev-list|for-each-ref|show-ref|name-rev|range-diff|diff-tree|diff-index|diff-files|whatchanged|check-ignore|check-attr|count-objects|var|version|help|'')
      return 0 ;;
    ls-remote)
      # --u is a unique start of --upload-pack here.
      for a in "$@"; do
        case "$a" in --u|--u=*) bad=$a ;; esac
      done ;;
    fetch)
      # --stdin takes refspecs the hook can't see; depth options make the
      # shared repo shallow; prune and force options delete or move local
      # refs. git takes any unique start of a long option (--st is --stdin)
      # and groups short ones (-pP), so match prefixes and any short group
      # holding -p, -P, -u or -f.
      for a in "$@"; do
        case "$a" in
          *:*|--pru*|--refm*|--refe*|--rec*|--st*|--de*|--sha*|--un*|--fo*|--set*|--se|--se=*) bad=$a ;;
          --*) ;;
          -*[pPuf]*) bad=$a ;;
        esac
      done ;;
    config)
      # Options that only change how a read prints may come first; the
      # first other word must be a read, or git takes it as a key to set.
      for a in "$@"; do
        case "$a" in
          --show-origin|--show-scope|-z|--null|--name-only) ;;
          --get|--get-all|--get-regexp|--get-urlmatch|--list|-l|get|list) break ;;
          *) bad=$a; break ;;
        esac
      done ;;
    branch|tag)
      for a in "$@"; do
        case "$a" in
          # Only these put branch or tag in list mode; a name with any
          # other option creates one.
          -l|--list|--show-current|--contains|--no-contains|--merged|--no-merged|--points-at) list=1 ;;
          -a|--all|-r|--remotes|-v|-vv|--verbose|--sort=*|--format=*|--column*|--no-column|--color*|--no-color|-i|--ignore-case|--abbrev=*|-n*) ;;
          -*) bad=$a ;;
          *) pos=1 ;;
        esac
      done
      [ "$pos" = 1 ] && [ "$list" = 0 ] && bad=${bad:-"$sub name"} ;;
    remote)
      for a in "$@"; do
        case "$a" in -v|--verbose) ;; get-url|show) break ;; *) bad=$a; break ;; esac
      done ;;
    worktree)
      case "${1:-}" in
        list) ;;
        prune)
          shift
          for a in "$@"; do
            case "$a" in -n|--dry-run|-v|--verbose|--expire|--expire=*) ;; -*) bad=$a ;; esac
          done ;;
        remove)
          # Only a detached worktree in a temp folder, the kind it adds:
          # never the repo's own checkout or a worktree on a branch.
          shift
          local rpath="" rp real det
          for a in "$@"; do
            case "$a" in -f|--force|-ff) ;; -*) bad=$a ;; *) [ -z "$rpath" ] && rpath=$a ;; esac
          done
          rp=$(al_join "$rpath" "$base")
          if [ -z "$bad" ] && { [ -z "$rpath" ] || [ "$rp" = UNKNOWN ] || ! reviewer_may_write "$rp/x"; }; then
            bad="worktree remove outside a temp folder"
          fi
          if [ -z "$bad" ]; then
            real=$(al_phys "$rp")
            # List from the run's own repo, never the -C folder or the shell's,
            # which may be unknown after cd or a repo the reviewer wrote.
            det=$(git --git-dir="${COMMON:-/nonexistent}" worktree list --porcelain 2>/dev/null |
              awk -v a="$rp" -v b="$real" '/^worktree /{cur=substr($0, 10)} /^detached$/ && (cur == a || cur == b) {print "d"}')
            [ "$det" = d ] || bad="worktree remove of a worktree that isn't detached"
            case "$(basename "$real")" in "$WORKTREE_PREFIX"*) bad="worktree remove of a loop worktree" ;; esac
          fi ;;
        add)
          shift
          # Only a detached worktree: -b, -B, --orphan or no commit at all
          # would make or move a branch, and a branch name would tie the
          # branch to the worktree. Options count wherever they stand.
          local path="" skip=0 detach=0
          for a in "$@"; do
            if [ "$skip" = 1 ]; then skip=0; continue; fi
            case "$a" in
              -b|-B|--orphan|-b*|-B*|--orphan=*|-f|--force|--guess-remote|--track) bad=$a ;;
              -d|--detach) detach=1 ;;
              --no-detach|--no-d*) detach=0 ;;
              --reason) skip=1 ;;
              -*) ;;
              *) [ -z "$path" ] && path=$a ;;
            esac
          done
          [ -z "$bad" ] && [ "$detach" = 0 ] && bad="worktree add without --detach"
          case "$path" in *'$'*|*'`'*)
            [ -z "$bad" ] && bad="a worktree path held in a variable, which the hook can't expand. Make the temp folder in one command, then name it in full in the next" ;;
          esac
          local wp
          wp=$(al_join "$path" "$base")
          if [ -z "$bad" ] && { [ -z "$path" ] || [ "$wp" = UNKNOWN ] || ! reviewer_may_write "$wp/x"; }; then
            bad="worktree add outside a temp folder"
          fi ;;
        *) bad="worktree ${1:-}" ;;
      esac ;;
    *) bad=$sub ;;
  esac
  [ -z "$bad" ] || al_add_reason "The cold reviewer only comments: git $sub ($bad) can change the repo. It reads with git and adds a worktree in a temp folder (git worktree add --detach <temp dir> <sha>) to check out another commit."
}

check_worktree_remove() {
  local dir=$1 tok path=""
  shift
  for tok in "$@"; do
    case "$tok" in -*) ;; *) path=$tok; break ;; esac
  done
  case "$(basename "${path:-.}")" in
    "$WORKTREE_PREFIX"*) ;;
    *) al_add_reason "Removing worktree ${path:-?}, which the loop didn't create (its folder lacks the $WORKTREE_PREFIX prefix)." ;;
  esac
}

# check_gh <words after "gh">...
check_gh() {
  local all=" $* " tok pr="" repo="" seen=0 skip=0
  if [ "${1:-}" = pr ] && [ "${2:-}" = merge ]; then
    shift 2
    for tok in "$@"; do
      if [ "$skip" = 1 ]; then repo=$tok; skip=0; continue; fi
      if [ "$skip" = 2 ]; then skip=0; continue; fi
      case "$tok" in
        -R|--repo) skip=1 ;;
        --repo=*) repo=${tok#--repo=} ;;
        # Flags that take a value, so the value isn't read as the PR.
        --match-head-commit|-b|--body|-F|--body-file|-t|--subject|-A|--author-email) skip=2 ;;
        --auto) al_add_reason "Auto-merge skips the merge gate. Merge with gh pr merge <number> once the gate passes." ;;
        -*) ;;
        *) [ "$seen" = 0 ] && { pr=$tok; seen=1; } ;;
      esac
    done
    MERGE_PRS="$MERGE_PRS ${pr:-CURRENT}@${repo:--}"
    [ "$IS_REVIEWER" = 1 ] && al_add_reason "The cold reviewer only comments (gh pr merge)."
    return 0
  fi
  if [ "${1:-}" = repo ]; then
    case "${2:-}" in edit|rename|archive|unarchive|delete)
      al_add_reason "A change to the repo's own settings (gh repo ${2}). The loop doesn't change those." ;;
    esac
  fi
  case "${1:-}:${2:-}" in
    secret:set|secret:delete|secret:remove|variable:set|variable:delete|workflow:disable|workflow:enable)
      al_add_reason "A change to the repo's secrets, variables or workflows (gh $1 $2). The loop doesn't change those." ;;
  esac
  if [ "${1:-}" = api ]; then
    # Branch writes through the API skip the push rules above, so hold them to
    # the same lines: no ref changes at all, and file writes only to a named
    # branch that isn't main (the PR media branch, LOOP.md step 6). The
    # endpoint, method and fields come from gh api's own words, not from text
    # inside field values. Values gh reads from a file (--input, -F x=@file)
    # can't be checked here, so the writes that need them are refused, and the
    # reviewer's files are read for the checks below.
    local endpoint="" method="" fields=0 input=0 inputs="" event_files="" branch="" branch_file=0 query_file=0 files="" events="" next="skip" writes=0 val ftype
    for tok in "$@"; do
      if [ -n "$next" ]; then
        case "$next" in
          method) method=$tok ;;
          field|rawfield) val=$tok ;;
          input) files="$files
$tok"; inputs="$inputs
$tok" ;;
        esac
        case "$next" in field) ftype=F ;; rawfield) ftype=f ;; *) next=""; continue ;; esac
        next=""
      else
        val="" ftype=""
        # gh takes grouped short flags, such as -iX PUT, and -X=PUT; -i is
        # its only short flag that takes no value, so drop it from a group.
        case "$tok" in
          -i?*) t=${tok#-}; while [ "${t#i}" != "$t" ]; do t=${t#i}; done; tok=-$t ;;
        esac
        case "$tok" in
          -X|--method) next=method; continue ;;
          --method=*) method=${tok#--method=}; continue ;;
          -X?*) method=${tok#-X}; method=${method#=}; continue ;;
          -F|--field) fields=1; next=field; continue ;;
          -f|--raw-field) fields=1; next=rawfield; continue ;;
          -F?*) fields=1; ftype=F; val=${tok#-F}; val=${val#=} ;;
          -f?*) fields=1; ftype=f; val=${tok#-f}; val=${val#=} ;;
          --field=*) fields=1; ftype=F; val=${tok#--field=} ;;
          --raw-field=*) fields=1; ftype=f; val=${tok#--raw-field=} ;;
          --input) input=1; next=input; continue ;;
          --input=*) input=1; files="$files
${tok#--input=}"; inputs="$inputs
${tok#--input=}"; continue ;;
          -H|--header|-q|--jq|-t|--template|--hostname|--cache|-p|--preview) next=skip; continue ;;
          -*) continue ;;
          *) [ -n "$endpoint" ] || endpoint=$tok; continue ;;
        esac
      fi
      # gh reads a file only for -F values that start with @.
      case "$ftype:${val#*=}" in
        F:@*)
          files="$files
${val#*=@}"
          case "$val" in
            branch=*) branch_file=1 ;;
            query=*) query_file=1 ;;
            # gh sends an event file's text as the value, so read it as text.
            event=*) event_files="$event_files
${val#event=@}" ;;
          esac ;;
        *)
          case "$val" in
            branch=*) branch=${val#branch=} ;;
            event=*) events="$events ${val#event=}" ;;
          esac ;;
      esac
    done
    # Full URLs (github.com or an Enterprise host's /api/v3), a query and a
    # trailing slash all name the same endpoint.
    endpoint=$(printf '%s' "$endpoint" | sed -E 's#^https?://[^/]+/##; s#^api/v3/##; s#^/+##; s#[?#].*$##; s#/+$##; s#^api/graphql$#graphql#; s#^repositories/[0-9]+/#repos/_/_/#')
    branch=${branch#refs/heads/}
    method=$(printf '%s' "$method" | tr '[:lower:]' '[:upper:]')
    case "$method" in
      POST|PUT|PATCH|DELETE) writes=1 ;;
      "") { [ "$fields" = 1 ] || [ "$input" = 1 ]; } && writes=1 ;;
    esac
    if [ "$writes" = 1 ]; then
      # GitHub decodes %XX in a path, so pulls/9/%72eviews is reviews.
      case "$endpoint" in
        *%*) al_add_reason "An API write to a percent-escaped path, which the hook can't read. Write the path plainly." ;;
      esac
      # Match on the path after repos/<owner>/<repo>/, since a case pattern's *
      # also matches /: a media file named hooks-panel.png is not a webhook.
      local rest="" in_repo=0
      case "$endpoint" in repos/*/*) in_repo=1; rest=$(printf '%s' "$endpoint" | sed -E 's#^repos/[^/]+/[^/]+/?##') ;; esac
      # A merge through the REST API goes through the gate; auto-merge never
      # does, since it merges later on a head the gate didn't check.
      [ "$in_repo" = 1 ] && case "$rest" in
        pulls/*/ccr/auto_merge*|pulls/*/auto_merge*)
          al_add_reason "Auto-merge skips the merge gate. Merge with gh pr merge <number> once the gate passes." ;;
        pulls/*/merge)
          [ "$IS_REVIEWER" = 1 ] && al_add_reason "The cold reviewer only comments (a merge through the API)."
          pr=$(printf '%s' "$endpoint" | sed -nE 's#^repos/([^/]+/[^/]+)/pulls/([0-9]+)/merge$#\2@\1#p')
          case "$pr" in *"{"*) pr="${pr%%@*}@-" ;; esac
          MERGE_PRS="$MERGE_PRS ${pr:-UNKNOWN@-}" ;;
      esac
      # Organisation rulesets apply to the repo too.
      case "$endpoint" in orgs/*/rulesets*)
        case "$(printf '%s' "$endpoint" | sed -E 's#^orgs/[^/]+/##')" in rulesets*)
          al_add_reason "A change to branch protection or rulesets. The loop doesn't change those." ;;
        esac ;;
      esac
      if [ "$in_repo" = 1 ]; then
        case "$rest" in
          git/refs*|merges|merges\?*|merge-upstream*|branches/*/rename*)
            al_add_reason "A branch change through the API, which the push rules and merge gate can't check. Use git push, or gh pr merge for a merge." ;;
          branches/*/protection*|rulesets*)
            al_add_reason "A change to branch protection or rulesets. The loop doesn't change those." ;;
          contents/*)
            case "${rest#contents/}" in .github/*|*/.github/*)
              al_add_reason "A file write through the API under .github, where a workflow would run with the repo's secrets on any branch. Media goes in a folder named for the task." ;;
            esac
            if [ "$input" = 1 ] || [ "$branch_file" = 1 ]; then
              al_add_reason "A file write through the API whose branch comes from a file, which the hook can't read. Send the fields with -F content=@<file> -f branch=<media branch>."
            elif [ -z "$branch" ] || [ "$branch" = "$MAIN_BRANCH" ] || [ "$branch" = main ] || [ "$branch" = master ]; then
              al_add_reason "A file write through the API to ${branch:-the default branch}. Only merges reach $MAIN_BRANCH; name the media branch with -f branch=<name>."
            fi ;;
          # The settings around its CI: Actions permissions, environments,
          # secrets, variables, workflows switched on or off, and webhooks.
          actions/permissions*|environments*|actions/secrets*|actions/variables*|actions/workflows/*/disable|actions/workflows/*/enable|hooks*)
            [ "$writes" = 1 ] && al_add_reason "A change to the repo's CI settings ($endpoint). The loop doesn't change those." ;;
          # Who can reach the repo, and where it lives.
          collaborators*|keys*|transfer|invitations*)
            al_add_reason "A change to who can reach the repo, or where it lives ($endpoint). The loop doesn't change those." ;;
          # The repo's own settings, such as its default branch.
          "") { [ "$method" = PATCH ] || [ "$method" = DELETE ] || [ -z "$method" ]; } &&
            al_add_reason "A change to the repo's own settings. The loop doesn't change those." ;;
        esac
      fi
    fi
    if [ "$endpoint" = graphql ]; then
      if [ "$input" = 1 ] || [ "$query_file" = 1 ]; then
        al_add_reason "A GraphQL call whose query comes from a file, which the hook can't read. Send it with -f query='...'."
      else
        if printf '%s' "$all" | grep -Eq 'createCommitOnBranch|deleteRef|updateRefs?[^a-zA-Z]|createRef|mergeBranch'; then
          al_add_reason "A branch change through the GraphQL API, which the push rules can't check. Use git push."
        fi
        if printf '%s' "$all" | grep -Eq '(create|update|delete)BranchProtectionRule|(create|update|delete)RepositoryRuleset|updateRepository[^a-zA-Z]|(archive|unarchive)Repository|transferRepository|deleteRepository'; then
          al_add_reason "A change to branch protection, rulesets or the repo's own settings through the GraphQL API. The loop doesn't change those."
        fi
        if printf '%s' "$all" | grep -Eq 'mergePullRequest|enablePullRequestAutoMerge|mergeBranch|enqueuePullRequest'; then
          al_add_reason "A merge through the GraphQL API, which the merge gate can't check. Merge with gh pr merge <number>."
        fi
        # The reviewer posts through REST, so its GraphQL calls only read: any
        # mutation is refused, not just the ones a list could name.
        if [ "$IS_REVIEWER" = 1 ] && printf '%s' "$all" | grep -Eq '(^|[^A-Za-z0-9_])mutation([^A-Za-z0-9_]|$)|resolveReviewThread|dismissPullRequestReview|event:[[:space:]]*(APPROVE|REQUEST_CHANGES)'; then
          al_add_reason "The cold reviewer only comments: its GraphQL calls are queries. It posts reviews and comments through the REST API."
        fi
      fi
    fi
    # Only the cold reviewer posts a verdict, and only a PR review carries one
    # the merge gate reads: a review through REST, or any GraphQL call.
    if [ -n "$AGENT_TYPE" ] && [ "$IS_REVIEWER" = 0 ]; then
      case "$all" in *loop-review:*)
        case "$endpoint" in
          graphql|repos/*/pulls/*/reviews|repos/*/pulls/*/reviews/*)
            al_add_reason "Only the cold reviewer posts a loop-review verdict." ;;
        esac ;;
      esac
    fi
    if [ "$IS_REVIEWER" = 1 ] && [ -n "$files" ]; then
      # The hook reads the file before the command runs. Anything else in the
      # same command (a chain, a pipe, a redirect, a nested shell) could
      # rewrite it between the read and the post.
      if [ "${depth:-0}" != 0 ] || [ "$TOP_SEGMENTS" != 1 ] || case "$all" in *" > "*|*" < "*) true ;; *) false ;; esac; then
        al_add_reason "Post the review in a command of its own, gh api ... --input <absolute path> with nothing chained, piped, redirected or nested, so the file the hook reads is the file gh posts."
      fi
      local f orig
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        orig=$f
        if [ "$f" = - ]; then
          # Standard input can come from a pipe, a redirect or a heredoc, and
          # the hook can't tell which one gh reads.
          al_add_reason "The review comes from standard input, which the hook can't read. Write the JSON to a file in one command, then post it with --input <absolute path> in the next."
          continue
        fi
        case "$f" in
          /*) ;;
          *) case "$CMD" in
               *cd\ *|*pushd\ *) al_add_reason "The review's file $f is a relative path in a command that changes folder, so the hook can't tell which file gh reads. Give its absolute path."; continue ;;
             esac
             f="$CWD/$f" ;;
        esac
        if [ -f "$f" ] && [ -r "$f" ]; then
          # A review's JSON names its event. An --input file the hook can't
          # parse might still be one GitHub accepts, so it is refused.
          case "$inputs
" in
            *"
$orig
"*) jq -e 'type == "object"' "$f" >/dev/null 2>&1 ||
                  al_add_reason "The review's file $f isn't a JSON object the hook can read, so it can't check the event. Write valid JSON and post it again." ;;
          esac
          case "$event_files
" in
            *"
$orig
"*) events="$events $(tr -d '[:space:]' <"$f")" ;;
            *) events="$events $(jq -r '.event? // empty' "$f" 2>/dev/null | head -n 1)" ;;
          esac
        else
          al_add_reason "The review's file $f doesn't exist yet or can't be read, so the hook can't check it. Write the file in one command, then post it with --input <absolute path> in the next."
        fi
      done <<EOF2
$files
EOF2
    fi
    # The reviewer's REST limits come from the endpoint and the event field,
    # never from text in a comment body.
    if [ "$IS_REVIEWER" = 1 ]; then
      case "$endpoint" in
        */reviews/*/events*|*/dismissals*|*/resolve|*/resolve\?*)
          al_add_reason "The cold reviewer only comments: no approvals, requested changes or resolved threads." ;;
        *)
          # Its other API writes post a review or a comment: nothing that
          # updates, closes or edits the PR or its branch, and no edit or
          # delete of a comment or review, which may be the author's.
          if [ "$writes" = 1 ] && [ "$endpoint" != graphql ]; then
            if ! printf '%s' "$endpoint" | grep -Eq '^repos/[^/]+/[^/]+/(pulls/[^/]+/(reviews|comments|comments/[0-9]+/replies)|issues/[^/]+/comments)$'; then
              al_add_reason "The cold reviewer only comments: an API write to $endpoint isn't a new review or comment."
            elif [ -n "$method" ] && [ "$method" != POST ]; then
              al_add_reason "The cold reviewer only posts new reviews and comments ($method $endpoint)."
            fi
          fi ;;
      esac
      case " $(printf '%s' "$events" | tr '[:lower:]' '[:upper:]') " in
        *" APPROVE "*|*" REQUEST_CHANGES "*)
          al_add_reason "The cold reviewer only comments: post reviews with event COMMENT." ;;
      esac
    fi
  fi
  if [ "$IS_REVIEWER" = 1 ]; then
    # An allow-list: the gh commands a review uses. Anything else, such as
    # pr checkout, pr update-branch, issue close or edit, an alias or an
    # extension, could change the repo or the PR.
    case "${1:-}:${2:-}" in
      api:*|pr:view|pr:diff|pr:checks|pr:list|pr:status|pr:review|pr:comment|issue:view|issue:list|issue:status|issue:comment|repo:view|run:view|run:list|run:watch|workflow:view|workflow:list|release:view|release:list|search:*|auth:status|status:*|help:*|version:*|--version:*|--help:*|:) ;;
      *) al_add_reason "The cold reviewer only comments: gh ${1:-} ${2:-} isn't one of the gh commands a review uses (api, pr view, diff, checks, list, review and comment, issue and run reads, search)." ;;
    esac
    # pr and issue comment post a new comment only: their own flags can edit
    # or delete the account's last comment, which may be the author's.
    case "${1:-}:${2:-}" in pr:comment|issue:comment)
      for tok in "$@"; do
        case "$tok" in --edit-last*|--delete-last*|--create-if-none*|--yes*)
          al_add_reason "The cold reviewer only posts new comments: no $tok."
          break ;;
        esac
      done ;;
    esac
    # An escape in a $'...' string can spell a word the checks below look
    # for (mut\x61tion, APPR\x4fVE), and the hook doesn't decode it.
    for tok in "$@"; do
      case "$tok" in "\$'"*)
        al_add_reason "The cold reviewer's gh command has an escape in a \$'...' string, which the hook can't read the way the shell will. Write it out plainly."
        break ;;
      esac
    done
  fi
  if [ "$IS_REVIEWER" = 1 ] && [ "${1:-}" = pr ]; then
    case "${2:-}" in
      review)
        case "$all" in *" --approve "*|*" --request-changes "*|*" --approve="*|*" --request-changes="*)
          al_add_reason "The cold reviewer only comments: no approvals or requested changes." ;;
        esac
        # Short flags group (-ab ok is --approve --body ok) and take =value
        # (-a=true), so refuse any short-flag word with an a or r in its flags.
        for tok in "$@"; do
          case "$tok" in
            --*|-) ;;
            -*) case "${tok%%=*}" in *a*|*r*)
                  al_add_reason "The cold reviewer only comments: no approvals or requested changes ($tok). Post with gh pr review --comment, or build-review.sh's command."
                  break ;;
                esac ;;
          esac
        done
        ;;
    esac
  fi
  # Only the cold reviewer posts or edits a PR review. The merge gate reads
  # verdicts from reviews only, and a review's body can reach gh in ways the
  # hook can't read (standard input, a file written in the same command, a
  # command substitution), so other subagents don't write reviews at all.
  # Replying on a review thread uses pulls/<n>/comments/<id>/replies.
  if [ -n "$AGENT_TYPE" ] && [ "$IS_REVIEWER" = 0 ]; then
    if [ "${1:-}" = pr ] && [ "${2:-}" = review ]; then
      al_add_reason "Only the cold reviewer posts a PR review during a loop. Reply on a review thread instead (gh api repos/<owner>/<repo>/pulls/<n>/comments/<id>/replies)."
    fi
    if [ "${1:-}" = api ] && [ "${writes:-0}" = 1 ]; then
      case "${endpoint:-}" in
        repos/*/pulls/*/reviews|repos/*/pulls/*/reviews/*)
          al_add_reason "Only the cold reviewer posts or edits a PR review during a loop. Reply on a review thread instead (gh api repos/<owner>/<repo>/pulls/<n>/comments/<id>/replies)." ;;
      esac
    fi
    if [ "${1:-}" = api ] && [ "${endpoint:-}" = graphql ] &&
      printf '%s' "$all" | grep -Eq '(add|submit|update)PullRequestReview[^a-zA-Z]|addPullRequestReview$'; then
      al_add_reason "Only the cold reviewer posts or edits a PR review during a loop."
    fi
  fi
  # Only the cold reviewer posts a verdict, and the command text isn't the only
  # way a body reaches gh: read the files it posts too (gh api --input or
  # -F x=@file, gh pr/issue --body-file or -F).
  if [ -n "$AGENT_TYPE" ] && [ "$IS_REVIEWER" = 0 ]; then
    local bodies="${files:-}" want=0 b
    case "${1:-}" in pr|issue) want=1 ;; esac
    for tok in "$@"; do
      if [ "$want" = 2 ]; then bodies="$bodies
$tok"; want=1; continue; fi
      case "$tok" in
        --body-file|-F) [ "$want" = 1 ] && want=2 ;;
        --body-file=*) bodies="$bodies
${tok#--body-file=}" ;;
        -F?*) [ "$want" = 1 ] && bodies="$bodies
${tok#-F}" ;;
      esac
    done
    while IFS= read -r b; do
      [ -n "$b" ] && [ "$b" != - ] || continue
      case "$b" in /*) ;; *) b="$CWD/$b" ;; esac
      if [ -f "$b" ] && [ -r "$b" ] && grep -q 'loop-review:' "$b" 2>/dev/null; then
        al_add_reason "Only the cold reviewer posts a loop-review verdict ($b holds one)."
      fi
    done <<EOF3
$bodies
EOF3
  fi
}

# check_segment <depth> <word>...: the rules for one simple command. Reads and
# updates SEG_DIR, the folder the command runs in.
# A hook that outlasts the agent's time limit (often 120 s) may let the
# command run, so a command that takes too long to check is refused.
# AL_HOOK_TIME_LIMIT can only lower the 60 s default (the tests use it).
TIME_LIMIT=$(al_time_limit)
SECONDS=0
TIMED_OUT=0

check_segment() {
  local depth=$1 cmd i n w prev="" redirect=0 writes=0 git_dir sub
  shift
  if [ "$SECONDS" -ge "$TIME_LIMIT" ]; then
    [ "$TIMED_OUT" = 1 ] || al_add_reason "A command too long for the hook to check in time. Split it into shorter commands."
    TIMED_OUT=1
    return 0
  fi
  # Drop leading assignments. A wrapper (timeout 30 gh ..., nice -n 5 git
  # push) takes options and values the hook can't all know, so check each
  # tail of its words that could be the wrapped command: one after an option
  # (the option may have taken it as a value), the first one that isn't, and
  # for timeout, chrt and taskset the word after their own value. A tail that
  # starts with another wrapper covers the rest. A word with a space in it,
  # or env's -S value, is a command line of its own.
  local k after_opt pos wrap tails
  while [ $# -gt 0 ]; do
    case "$1" in
      # Keywords that start a command in a loop or an if: if, then, do...
      if|then|else|elif|do|while|until|!|coproc) shift ;;
      -*) break ;;
      *=*)
        # GIT_SSH_COMMAND, GIT_EXTERNAL_DIFF and others run a command.
        if [ "$IS_REVIEWER" = 1 ]; then reviewer_env "$1"; fi
        shift ;;
      *) break ;;
    esac
  done
  if [ "$IS_REVIEWER" = 1 ] && [ $# -gt 0 ]; then
    case "$1" in export|declare|typeset|local|readonly)
      for k in "$@"; do case "$k" in *=*) reviewer_env "$k" ;; esac; done ;;
    esac
  fi
  [ $# -gt 0 ] || return 0
  case "$(basename "$1")" in
    sudo|command|builtin|exec|env|nohup|time|nice|xargs|timeout|stdbuf|ionice|setsid|chrt|taskset|caffeinate|unbuffer|doas|flock|watch)
      wrap=$(basename "$1")
      case "$wrap" in timeout|chrt|taskset|flock) pos=1 ;; *) pos=0 ;; esac
      shift
      # Each tail below is checked whole, so count them first, cheaply, and
      # refuse a command with so many wrapper options that checking would
      # outlast the hook's time limit.
      after_opt=0 tails=0 k=$pos
      for w in "$@"; do
        case "$w" in
          -S?*|-[!-]*S?*) [ "$wrap" = env ] && after_opt=0 || after_opt=1 ;;
          --split-string=*|*" "*|*"	"*|--|-*=*) after_opt=0 ;;
          -*) after_opt=1 ;;
          *)
            # A wrapper after a wrapper: keep counting through its options.
            case "${w##*/}" in
              timeout|chrt|taskset|flock) after_opt=0 k=1; continue ;;
              sudo|command|builtin|exec|env|nohup|time|nice|xargs|stdbuf|ionice|setsid|caffeinate|unbuffer|doas|watch) after_opt=0 k=0; continue ;;
            esac
            if [ "$after_opt" = 0 ]; then
              [ "$k" = 1 ] || break
              k=0
            fi
            # An option value, or a wrapper's own value such as timeout's.
            tails=$((tails + 1))
            after_opt=0 ;;
        esac
      done
      if [ "$tails" -gt 8 ]; then
        al_add_reason "A command behind too many wrapper options, which the hook can't check in time. Drop the extra options."
        return 0
      fi
      after_opt=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --split-string=*) check_command "${1#--split-string=}" $((depth + 1)); after_opt=0 ;;
          -S?*|-[!-]*S?*)
            # Only env's -S takes a command line; sudo's -S reads a password.
            if [ "$wrap" = env ]; then k=${1#-}; check_command "${k#*S}" $((depth + 1)); after_opt=0; else after_opt=1; fi ;;
          *" "*|*"	"*) check_command "$1" $((depth + 1)); after_opt=0 ;;
          --) after_opt=0 ;;
          -*=*) after_opt=0 ;;
          -*) after_opt=1 ;;
          *)
            check_segment "$depth" "$@"
            case "$(basename "$1")" in
              sudo|command|builtin|exec|env|nohup|time|nice|xargs|timeout|stdbuf|ionice|setsid|chrt|taskset|caffeinate|unbuffer|doas|flock|watch) return 0 ;;
            esac
            if [ "$after_opt" = 0 ]; then
              [ "$pos" = 1 ] || return 0
              pos=0
            fi
            after_opt=0
            ;;
        esac
        shift
      done
      return 0
      ;;
  esac
  cmd=$(basename "$1")

  # Words: credentials anywhere, protected paths and run state on writes.
  for w in "$@"; do
    [ "$w" = ">" ] && redirect=1
  done
  case "$cmd" in
    rm|rmdir|unlink|mv|cp|ln|tee|truncate|chmod|chown|install|dd|touch|patch|shred) writes=1 ;;
    sed|perl)
      # -i, alone or in a group (-pi, -ni), or --in-place edits files. In
      # a group, a letter that takes a value (perl -Mstrict, sed -e) takes
      # the rest of the word, so an i after it is part of the value.
      local pv g ch
      case "$cmd" in perl) pv=MmIeExCdDV ;; *) pv=efl ;; esac
      for w in "${@:2}"; do
        case "$w" in
          --in-place*) writes=1 ;;
          --*|-) ;;
          -*)
            g=${w#-}
            while [ -n "$g" ]; do
              ch=${g:0:1}
              g=${g:1}
              [ "$ch" = i ] && { writes=1; break; }
              # BSD sed's -I also edits in place.
              [ "$cmd:$ch" = sed:I ] && { writes=1; break; }
              # perl's -0 and -l take only digits (-0777, -0x1FF, -l0), and
              # the group goes on after them (-0777i).
              if [ "$cmd" = perl ] && { [ "$ch" = 0 ] || [ "$ch" = l ]; }; then
                [ "$ch" = 0 ] && case "$g" in x*|X*) g=${g:1}; while case "$g" in [0-9a-fA-F]*) true ;; *) false ;; esac; do g=${g:1}; done ;; esac
                while case "$g" in [0-9]*) true ;; *) false ;; esac; do g=${g:1}; done
                continue
              fi
              case "$pv" in *"$ch"*) break ;; esac
            done
            ;;
        esac
      done
      ;;
  esac
  [ "$redirect" = 1 ] && writes=1
  for w in "$@"; do
    case "$prev" in
      -m|--message|-b|--body|--title|--notes) prev=$w; continue ;;
    esac
    prev=$w
    case "$w" in *" "*|*"	"*) continue ;; esac
    if is_credential_path "$w"; then
      al_add_reason "This command touches $w, which looks like a credential file. The loop doesn't read or write those."
    fi
    if [ "$writes" = 1 ] && [ "$w" != "$1" ]; then
      if is_protected_path "$w"; then
        al_add_reason "This command looks like it changes $w: CI configuration, agent hook settings or the run's own settings."
      fi
      case "$cmd" in
        rm|rmdir|unlink|mv|shred)
          # For a glob, check the folder it starts in.
          case "$w" in
            *[*?[]*) w=${w%%[*?[]*}; w=${w%/}; [ -n "$w" ] || w=. ;;
          esac
          if touches_run_state "$(al_abs "$w" "$SEG_DIR")"; then
            al_add_reason "This command removes or moves $w, which holds the loop run's state. Only the human ends a run."
          fi
          ;;
      esac
    fi
  done

  # The cold reviewer writes nothing outside temp folders.
  if [ "$IS_REVIEWER" = 1 ]; then
    prev=""
    for w in "$@"; do
      if [ "$prev" = ">" ] && ! reviewer_may_write "$(al_join "$w" "$SEG_DIR")"; then
        reviewer_refuse "The cold reviewer only comments. It doesn't write $w." "$w"
      fi
      prev=$w
    done
    case "$cmd" in
      tee|truncate|patch|sed|perl)
        [ "$writes" = 1 ] && [ "$redirect" = 0 ] && al_add_reason "The cold reviewer only comments. It doesn't edit files ($cmd)."
        ;;
      # File commands: every path for these, the target for cp, mv, ln and
      # install, must be in a temp folder outside the repo.
      # A link made from a temp folder can point anywhere, and a relative
      # one is read from the link's own folder, so the reviewer makes none.
      ln|link)
        al_add_reason "The cold reviewer only comments. It doesn't make links ($cmd)."
        ;;
      # Commands that write a file through an option rather than a
      # redirect: refused in their writing forms, since a redirect to a temp
      # folder does the same and the hook checks its target.
      curl|wget|tar|bsdtar|gtar|unzip|rsync|sort|awk|gawk)
        local wbad="" wa wfirst=${2:-}
        for wa in "${@:2}"; do
          case "$cmd:$wa" in
            curl:-o|curl:-O|curl:--output*|curl:--remote-name*|curl:--create-dirs) wbad=$wa ;;
            curl:--*) ;;
            curl:-[!-]*[oO]*) wbad=$wa ;;
            sort:-o*|sort:--output*|sort:--o) wbad=$wa ;;
            sort:--*) ;;
            sort:-[!-]*o*) wbad=$wa ;;
            awk:*inplace*|gawk:*inplace*) wbad=$wa ;;
            unzip:-d*|tar:-C*|tar:--directory*|tar:--extract|tar:--get|tar:--create|tar:--append|tar:--update|tar:--cd*) wbad=$wa ;;
            bsdtar:-C*|bsdtar:--directory*|gtar:-C*|gtar:--directory*) wbad=$wa ;;
          esac
          [ -n "$wbad" ] && break
        done
        case "$cmd" in
          wget)
            # It writes a file unless told to write to standard output.
            case " ${*:2} " in *" -O - "*|*" -O- "*|*" -qO- "*|*" -qO - "*|*" --output-document=- "*|*" --output-document - "*) ;; *) wbad=${wbad:-wget} ;; esac ;;
          rsync) wbad=rsync ;;
          tar|bsdtar|gtar)
            # Only listing: a first word of -t... or t... with no other mode.
            case "$wfirst" in
              --list|-t*|t*) case "${wfirst#-}" in *[xcruA]*) wbad=${wbad:-$wfirst} ;; esac ;;
              *) wbad=${wbad:-$wfirst} ;;
            esac ;;
          unzip)
            # Only listing or testing.
            case " ${*:2} " in *" -l "*|*" -Z "*|*" -v "*|*" -t "*|*" -lv "*|*" -tq "*) ;; *) wbad=${wbad:-unzip} ;; esac ;;
        esac
        [ -n "$wbad" ] && al_add_reason "The cold reviewer only comments. It doesn't write files with $cmd ($wbad). Send the output to a temp folder with a redirect instead."
        ;;
      rm|rmdir|unlink|touch|mkdir|shred|cp|mv|install)
        # Redirects (already checked above) and their targets are skipped,
        # and so are option values. A -t or --target-directory value (or a
        # shortened --target-directory, which GNU tools accept) is the
        # target. mv and ln check every path: mv removes its sources, and a
        # link to a repo file is a way to write it.
        local targets="" last="" a k nwords=$# vals tdir="" opts=1 skip=0 count=0 dirs=0 links=0 paths="" lmode="" rec=0
        case "$cmd" in
          mkdir) vals=m ;;
          touch) vals=drt ;;
          install) vals=mogtS ;;
          cp|mv|ln) vals=tS ;;
          shred) vals=ns ;;
          *) vals="" ;;
        esac
        k=2
        while [ "$k" -le "$nwords" ]; do
          a=${!k}
          k=$((k + 1))
          if [ "$skip" = 1 ]; then skip=0; continue; fi
          if [ "$skip" = t ]; then skip=0; tdir=$a; continue; fi
          case "$a" in ">"|"<") skip=1; continue ;; ">&") continue ;; esac
          if [ "$opts" = 1 ]; then
            case "$a" in
              --) opts=0; continue ;;
              --mode|--date|--reference|--time|--owner|--group|--suffix|--iterations|--size|--strip-program) skip=1; continue ;;
              # --context's value is optional (--context=CTX), so the next
              # word is a path.
              --t*)
                local td=--target-directory
                case "$td" in "${a%%=*}"*)
                  case "$a" in *=*) tdir=${a#*=} ;; *) skip=t ;; esac
                esac
                continue
                ;;
              --*)
                case "$cmd:$a" in
                  cp:--li*|cp:--sy*) links=1 ;;
                  cp:--no-d*|cp:--a*) lmode=P ;;
                  cp:--rec*) rec=1 ;;
                  cp:--der*) lmode=L ;;
                esac
                continue
                ;;
              -?*)
                # A short group: the first letter that takes a value takes
                # the rest of the word, or the next word.
                local g=${a#-} ch
                while [ -n "$g" ]; do
                  ch=${g:0:1}
                  g=${g:1}
                  [ "$cmd" = install ] && [ "$ch" = d ] && dirs=1
                  case "$cmd:$ch" in
                    cp:l|cp:s) links=1 ;;
                    cp:P|cp:d|cp:a) lmode=P ;;
                    cp:r|cp:R) rec=1 ;;
                    cp:L) lmode=L ;;
                    cp:H) lmode=H ;;
                  esac
                  case "$vals" in *"$ch"*) ;; *) continue ;; esac
                  if [ -n "$g" ]; then
                    [ "$ch" = t ] && tdir=$g
                  elif [ "$ch" = t ]; then skip=t
                  else skip=1
                  fi
                  break
                done
                continue
                ;;
            esac
          fi
          last=$a
          count=$((count + 1))
          paths="$paths
$a"
          case "$cmd" in cp) ;; install) [ "$dirs" = 1 ] && targets="$targets
$a" ;; *) targets="$targets
$a" ;; esac
        done
        case "$cmd" in
          mv|ln)
            [ -n "$tdir" ] && targets="$targets
$tdir"
            [ "$cmd" = ln ] && [ "$count" = 1 ] && [ -z "$tdir" ] && targets="$targets
."
            ;;
          cp|install)
            if [ -n "$tdir" ]; then targets=$tdir
            elif [ "$dirs" = 1 ]; then :
            elif [ "$count" -ge 1 ]; then targets=$last
            fi
            ;;
        esac
        [ "$links" = 1 ] && al_add_reason "The cold reviewer only comments. It doesn't make links (cp)."
        # cp -P, -d, -a or -r copies a symlink as a link, and mv moves one.
        # cp goes by the last of -L and -P/-d/-a, and -r copies links as
        # links unless -L is the last.
        # The hook checks a command before it runs, so it can't follow a link
        # the command itself puts in place. So no source may be or hold one.
        if { [ "$cmd" = cp ] && { [ "$lmode" = P ] || { [ "$rec" = 1 ] && [ "$lmode" != L ]; }; }; } || [ "$cmd" = mv ]; then
          local n2=0 src sp
          while IFS= read -r src; do
            [ -n "$src" ] || continue
            n2=$((n2 + 1))
            [ -z "$tdir" ] && [ "$n2" = "$count" ] && continue
            sp=$(al_join "$src" "$SEG_DIR")
            if [ "$sp" = UNKNOWN ]; then
              al_add_reason "The cold reviewer only comments. It doesn't copy or move links ($src)."
              continue
            fi
            case "$sp" in *[*?[]*|*"{"*"}"*) sp=UNKNOWN ;; esac
            if [ "$sp" = UNKNOWN ] || [ -L "$sp" ] || { [ -d "$sp" ] && [ -n "$(find "$sp" -type l -print -quit 2>/dev/null)" ]; }; then
              al_add_reason "The cold reviewer only comments. It doesn't copy or move links ($src)."
            fi
          done <<SOURCES_EOF
$paths
SOURCES_EOF
        fi
        while IFS= read -r a; do
          [ -n "$a" ] || continue
          reviewer_may_write "$(al_join "$a" "$SEG_DIR")" || reviewer_refuse "The cold reviewer only comments. It doesn't change $a ($cmd)." "$a"
        done <<TARGETS_EOF
$targets
TARGETS_EOF
        ;;
    esac
  fi

  # Only the cold reviewer posts a verdict. Only a PR review carries one the
  # merge gate reads, so a tracker write that quotes the marker passes.
  if [ -n "$AGENT_TYPE" ] && [ "$IS_REVIEWER" = 0 ]; then
    case " $* " in *loop-review:*)
      case " $* " in *" pr review "*)
        al_add_reason "Only the cold reviewer posts a loop-review verdict." ;;
      esac ;;
    esac
  fi

  case "$cmd" in
    cd|pushd|popd)
      # The hook reads a command before it runs, so it can't tell where a
      # folder change lands: cd - or popd go back, CDPATH redirects a
      # relative name, a failed cd stays put and a cd in a subshell or a
      # branch may not apply. So after one, the reviewer's relative write
      # paths are refused and it names each file in full.
      if [ "$IS_REVIEWER" = 1 ]; then
        SEG_DIR=UNKNOWN
      elif [ "$cmd" = cd ]; then
        if [ -n "${2:-}" ]; then SEG_DIR=$(al_abs "$2" "$SEG_DIR"); else SEG_DIR=$HOME; fi
      elif [ "$cmd" = pushd ]; then
        [ -n "${2:-}" ] && SEG_DIR=$(al_abs "$2" "$SEG_DIR")
      fi
      ;;
    sh|bash|zsh|dash|ksh)
      n=$#
      i=2
      while [ "$i" -le "$n" ]; do
        w=${!i}
        case "$w" in
          -c|-[a-z]*c)
            i=$((i + 1))
            if [ "$i" -le "$n" ]; then
              sub=${!i}
              case "$sub" in "\$'"*)
                al_add_reason "The script for $cmd -c has an escape in a \$'...' string, which the hook can't read the way the shell will. Write it out plainly." ;;
              esac
              check_command "$sub" $((depth + 1))
            fi
            break
            ;;
        esac
        i=$((i + 1))
      done
      ;;
    eval)
      shift
      for w in "$@"; do
        case "$w" in "\$'"*)
          al_add_reason "eval is given an escape in a \$'...' string, which the hook can't read the way the shell will. Write the command out plainly." ;;
        esac
      done
      check_command "$*" $((depth + 1))
      ;;
    git)
      shift
      git_dir=$SEG_DIR
      while [ $# -gt 0 ]; do
        case "$1" in
          -C) git_dir=$(al_abs "${2:-}" "$git_dir"); shift 2 ;;
          -c)
            # A setting given here can run a command (core.fsmonitor,
            # core.sshCommand, diff.external and others), so the reviewer
            # may set only display ones.
            if [ "$IS_REVIEWER" = 1 ]; then
              case "${2:-}" in
                color.*|core.quotepath=*|core.quotePath=*|core.pager=cat|safe.directory=*) ;;
                *) al_add_reason "The cold reviewer only comments: git -c ${2:-} can run a command or change the repo." ;;
              esac
            fi
            shift 2 ;;
          --git-dir|--work-tree|--namespace) shift 2 ;;
          --config-env*|--exec-path=*)
            [ "$IS_REVIEWER" = 1 ] && al_add_reason "The cold reviewer only comments: git $1 can run a command."
            shift ;;
          -*) shift ;;
          *) break ;;
        esac
      done
      [ "$IS_REVIEWER" = 1 ] && check_reviewer_git "$@"
      case "${1:-}" in
        push)
          if [ "$IS_REVIEWER" = 1 ]; then al_add_reason "The cold reviewer only comments: no git push."; fi
          shift; check_push "$git_dir" "$@" ;;
        worktree)
          if [ "$IS_REVIEWER" = 0 ] && [ "${2:-}" = remove ]; then shift 2; check_worktree_remove "$git_dir" "$@"; fi
          ;;
        clean)
          if [ "$IS_REVIEWER" = 1 ]; then al_add_reason "The cold reviewer only comments (git clean)."; fi
          ;;
        commit|merge|rebase|reset|am|cherry-pick|revert|apply|stash|rm|mv|restore)
          if [ "$IS_REVIEWER" = 1 ]; then al_add_reason "The cold reviewer only comments: no git $1."; fi
          ;;
      esac
      ;;
    gh)
      shift
      check_gh "$@"
      ;;
  esac
}

# check_command <text> <depth>
check_command() {
  local text=$1 depth=$2 w
  local words=()
  if [ "$depth" -gt 3 ]; then
    al_add_reason "Commands nested this deep can't be checked."
    return 0
  fi
  while IFS= read -r w; do
    if [ "$w" = "$SEP" ]; then
      if [ ${#words[@]} -gt 0 ]; then
        check_segment "$depth" "${words[@]}"
      fi
      words=()
    else
      words+=("$w")
    fi
  done <<WORDS_EOF
$(split_words "$text")
WORDS_EOF
}

# count_segments <command>: how many simple commands it holds at the top level.
count_segments() {
  split_words "$1" | awk -v sep="$SEP" '$0 == sep { if (words) n++; words = 0; next } { words = 1 } END { print n + 0 }'
}

TOP_SEGMENTS=0
if [ -n "$CMD" ]; then
  SEG_DIR=$CWD
  TOP_SEGMENTS=$(count_segments "$CMD")

  # The command checks and GOAL.md's deny patterns read the command text,
  # except the body of a heredoc that cat writes to a file, which is data
  # such as a review, not a command: a review that names `gh pr merge` in
  # backticks runs nothing. The body is skipped only in one plain shape, so
  # the hook never has to guess at the shell's quoting: the command's first
  # line is cat > <plain path> <<'X' or cat <<'X' > <plain path> (or <<"X" or
  # <<\X) and nothing else,
  # and nothing but blank lines follows the closing delimiter, since a later
  # line could run the file. Any other heredoc is checked whole. A pattern
  # that won't parse blocks, so a typo can't switch a stop off. Only a space
  # or a tab counts as a gap, as in bash, and only <<- strips leading tabs, so
  # a control character can't move the hook's idea of the delimiter.
  DENY_TEXT=$(printf '%s\n' "$CMD" | awk '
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
    END { printf "%s", ((state == 2 && !late) ? first "\n" : full) }')
  # Two passes: one reads a # that starts a word as a comment, so a quote
  # in a comment opens nothing; one reads # as a plain character, since
  # inside backticks or (( )) it isn't always a comment. Either refuses.
  SPLIT_COMMENTS=1 check_command "$DENY_TEXT" 0
  SEG_DIR=$CWD
  SPLIT_COMMENTS=0 check_command "$DENY_TEXT" 0
  # $'...' reads one way in bash and another in dash (sh on Debian and
  # Ubuntu), so a command that could hold one, even spelled as $""' or
  # \$\' for a nested sh -c, is also checked the dash way, nested
  # commands included.
  case "$DENY_TEXT" in
    *'$'*"'"*)
      SEG_DIR=$CWD
      SPLIT_ANSI=0 SPLIT_COMMENTS=1 check_command "$DENY_TEXT" 0
      SEG_DIR=$CWD
      SPLIT_ANSI=0 SPLIT_COMMENTS=0 check_command "$DENY_TEXT" 0
      ;;
  esac

  while IFS= read -r pat; do
    [ -n "$pat" ] || continue
    printf '%s' "$DENY_TEXT" | grep -Eq -- "$pat" 2>/dev/null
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
