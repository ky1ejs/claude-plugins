#!/usr/bin/env bash
# Prints a short pointer to the engineering rules for an agent's session-start
# or subagent-start hook, so every session with the plugin installed knows when
# to read them. It prints only the pointer, never the rules, because it lands
# in every session.
#
# Usage: session-context.sh [--event SessionStart|SubagentStart] [--format hook|copilot|text]
#   hook     {"hookSpecificOutput": {"hookEventName": <event>, "additionalContext": ...}}
#            (the default; Claude Code and Codex read it)
#   copilot  {"additionalContext": ...} (the Copilot and VS Code sessionStart hook)
#   text     the pointer as plain text
#
# It always exits 0 and reads nothing, so a failure here never blocks a session.

set -u
event=SessionStart
format=hook
while [ $# -gt 0 ]; do
  case "$1" in
    --event) event=${2:-SessionStart}; shift 2 || shift ;;
    --format) format=${2:-hook}; shift 2 || shift ;;
    *) shift ;;
  esac
done
case "$event" in SessionStart | SubagentStart) ;; *) event=SessionStart ;; esac

root=$(cd "$(dirname "$0")/.." 2>/dev/null && pwd) || root=""
if [ -n "$root" ] && [ -f "$root/skills/engineering/SKILL.md" ]; then
  where="the \`engineering\` skill's index at $root/skills/engineering/SKILL.md"
else
  where="the \`engineering\` skill's index"
fi

text="Engineering rules are installed. Before you start a project, write or change code, add or upgrade a dependency, change CI, the build or a release, add or change a token or secret, add a platform service, or review a pull request, read $where and the area files beside it that your task touches. Where the repo's own agent guidance or decision records differ, the repo wins."

json_string() { # escape backslashes, quotes and tabs for a JSON string
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e "s/$(printf '\t')/\\\\t/g"
}

case "$format" in
  text) printf '%s\n' "$text" ;;
  copilot) printf '{"additionalContext":"%s"}\n' "$(json_string "$text")" ;;
  *) printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' "$event" "$(json_string "$text")" ;;
esac
exit 0
