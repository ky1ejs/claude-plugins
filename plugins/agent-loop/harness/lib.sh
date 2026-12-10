#!/usr/bin/env bash
# Shared helpers for the agent-loop harness scripts.
#
# Every script reads the hook's JSON on stdin, decides with no model involved,
# and blocks a step by printing the reason to stderr and exiting 2. Claude Code,
# Codex and Cursor all treat exit 2 as "deny". With --cursor, scripts also print
# Cursor's JSON permission, because Cursor reads stdout for permission hooks.
#
# The harness does nothing unless a loop run is active in the repo the agent
# works in, so the plugin is safe to leave installed:
#   - AGENT_LOOP_RUN_DIR names the run folder, or
#   - <git-common-dir>/loop/active holds the run folder's path on its first line.
# The run folder holds GOAL.md, whose "- key: value" lines are read below.

AL_CURSOR=0
AL_INPUT=""
AL_RUN_DIR=""
AL_REASONS=""

al_parse_args() {
  for arg in "$@"; do
    case "$arg" in
      --cursor) AL_CURSOR=1 ;;
    esac
  done
}

al_read_input() {
  AL_INPUT=$(cat)
}

al_has_jq() {
  command -v jq >/dev/null 2>&1
}

# al_json <jq filter>: prints the filter's result from the hook input, or nothing.
al_json() {
  printf '%s' "$AL_INPUT" | jq -r "($1) // empty" 2>/dev/null
}

al_cwd() {
  local cwd=""
  if al_has_jq; then
    cwd=$(al_json '.cwd')
  else
    # Rough read so that a missing jq still finds the run and fails closed.
    cwd=$(printf '%s' "$AL_INPUT" | sed -nE 's/.*"cwd"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -n 1)
  fi
  if [ -z "$cwd" ] || [ ! -d "$cwd" ]; then
    cwd=$PWD
  fi
  printf '%s' "$cwd"
}

al_common_dir() {
  git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null
}

# al_find_run_dir <cwd>: sets AL_RUN_DIR; returns 1 when no loop run is active.
al_find_run_dir() {
  local cwd=$1 common marker
  if [ -n "${AGENT_LOOP_RUN_DIR:-}" ]; then
    AL_RUN_DIR=$AGENT_LOOP_RUN_DIR
    return 0
  fi
  common=$(al_common_dir "$cwd") || return 1
  [ -n "$common" ] || return 1
  marker="$common/loop/active"
  [ -f "$marker" ] || return 1
  AL_RUN_DIR=$(head -n 1 "$marker")
  [ -n "$AL_RUN_DIR" ] || AL_RUN_DIR="$common/loop"
  return 0
}

# al_clean_value <key>: turns "- key: value [source]" lines into bare values.
# Drops the key, a trailing source note in square brackets, and backticks
# around the value.
al_clean_value() {
  sed -E "s/^[[:space:]]*[-*][[:space:]]+$1:[[:space:]]*//; s/[[:space:]]+\[[^]]*\][[:space:]]*\$//; s/[[:space:]]+\$//; s/^\`(.*)\`\$/\\1/"
}

# al_setting <key> [default]: the value of the first "- key: value" line in GOAL.md.
al_setting() {
  local key=$1 default=${2:-} value=""
  if [ -f "$AL_RUN_DIR/GOAL.md" ]; then
    value=$(grep -E "^[[:space:]]*[-*][[:space:]]+${key}:" "$AL_RUN_DIR/GOAL.md" | head -n 1 \
      | al_clean_value "$key")
  fi
  if [ -n "$value" ]; then printf '%s' "$value"; else printf '%s' "$default"; fi
}

# al_settings <key>: every value of "- key: value" lines in GOAL.md, one per line.
al_settings() {
  local key=$1
  [ -f "$AL_RUN_DIR/GOAL.md" ] || return 0
  grep -E "^[[:space:]]*[-*][[:space:]]+${key}:" "$AL_RUN_DIR/GOAL.md" \
    | al_clean_value "$key"
}

al_add_reason() {
  # The same reason once, though more than one check may find it.
  case "
$AL_REASONS
" in *"
- $1
"*) return 0 ;; esac
  if [ -z "$AL_REASONS" ]; then
    AL_REASONS="- $1"
  else
    AL_REASONS="$AL_REASONS
- $1"
  fi
}

al_allow() {
  if [ "$AL_CURSOR" = 1 ]; then
    printf '{"permission":"allow"}\n'
  fi
  exit 0
}

# al_deny <message>: blocks the step. The message goes to the agent.
al_deny() {
  local msg="agent-loop harness blocked this step.
$1
If the step is needed, stop and ask the human (LOOP.md: When to ask)."
  if [ "$AL_CURSOR" = 1 ] && al_has_jq; then
    jq -cn --arg m "$msg" '{permission:"deny", user_message:$m, agent_message:$m}'
  fi
  printf '%s\n' "$msg" >&2
  exit 2
}

al_finish() {
  if [ -n "$AL_REASONS" ]; then
    al_deny "$AL_REASONS"
  fi
  al_allow
}

# The hook's check time limit in seconds: 60, or AL_HOOK_TIME_LIMIT when it
# is a smaller whole number. The variable can lower the limit, never raise it.
al_time_limit() {
  local v=${AL_HOOK_TIME_LIMIT:-}
  case "$v" in
    ''|*[!0-9]*) echo 60; return ;;
  esac
  if [ "${#v}" -le 2 ] && [ "$v" -lt 60 ]; then echo "$v"; else echo 60; fi
}
