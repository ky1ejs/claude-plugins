#!/usr/bin/env bash
# Checks that the repo host's rules guard the main branch, since they, not the
# hard-stops hook, are what stop a push or merge the hook can't read
# (LOOP.md: Hard stops). GitHub only.
#
# Usage: branch-rules.sh [--repo owner/repo] [--branch name] [--check name]...
#        branch-rules.sh --print-ruleset [--check name]...
#
# Each --check names a status check that must pass before a merge, as the
# repo host shows it (a CI job's name, or loop-review from the CI template).
# With no --check, at least one required check must exist.
#
# Prints one line per rule, "ok: ..." or "missing: ...". Exit 0 when nothing
# is missing, 1 when something is, 3 when the rules can't be read.
# --print-ruleset prints templates/rulesets/github-main.json with the checks
# filled in, for the human to apply in the repo's settings.

set -u
HARNESS_DIR=$(cd "$(dirname "$0")" && pwd)
TEMPLATE="$HARNESS_DIR/../templates/rulesets/github-main.json"

REPO=""
BRANCH=""
CHECKS=""
PRINT=0
need_value() {
  if [ $# -lt 2 ] || [ -z "$2" ]; then echo "branch-rules: $1 needs a value" >&2; exit 3; fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--branch|--check) need_value "$@" ;;
  esac
  case "$1" in
    --repo) REPO=${2:-}; shift 2 ;;
    --branch) BRANCH=${2:-}; shift 2 ;;
    --check) CHECKS="$CHECKS${CHECKS:+
}${2:-}"; shift 2 ;;
    --print-ruleset) PRINT=1; shift ;;
    *) echo "branch-rules: unknown argument $1" >&2; exit 3 ;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "branch-rules: needs jq" >&2; exit 3; }

checks_json() {
  printf '%s\n' "$CHECKS" | jq -R 'select(length > 0) | {context: .}' | jq -s .
}

if [ "$PRINT" = 1 ]; then
  if [ -z "$CHECKS" ]; then
    echo "branch-rules: --print-ruleset needs at least one --check <CI job name>, or main would require no checks" >&2
    exit 3
  fi
  jq --argjson c "$(checks_json)" \
    '(.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks) = $c' "$TEMPLATE"
  exit 0
fi

command -v gh >/dev/null 2>&1 || { echo "branch-rules: needs gh" >&2; exit 3; }
if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || { echo "branch-rules: can't tell which repo; pass --repo owner/repo" >&2; exit 3; }
fi
if [ -z "$BRANCH" ]; then
  BRANCH=$(gh api "repos/$REPO" --jq .default_branch 2>/dev/null) || { echo "branch-rules: can't read $REPO" >&2; exit 3; }
fi

# Rules from rulesets that apply to the branch. Anyone who can read the repo
# can read these.
if ! RULES=$(gh api "repos/$REPO/rules/branches/$BRANCH" 2>/dev/null); then
  echo "branch-rules: can't read the rules for $REPO $BRANCH" >&2
  exit 3
fi
# Classic branch protection. GitHub answers 404 when there is none, and only
# shows it to admins.
PROT=$(gh api "repos/$REPO/branches/$BRANCH/protection" 2>/dev/null) || PROT='{}'
printf '%s' "$PROT" | jq -e 'type == "object"' >/dev/null 2>&1 || PROT='{}'

MISSING=0
report() {
  if [ "$1" = ok ]; then echo "ok: $2"; else echo "missing: $2"; MISSING=1; fi
}
has_rule() { printf '%s' "$RULES" | jq -e --arg t "$1" 'any(.[]; .type == $t)' >/dev/null; }
prot() { printf '%s' "$PROT" | jq -e "$1" >/dev/null 2>&1; }

if has_rule pull_request || prot '.required_pull_request_reviews != null'; then
  report ok "changes to $BRANCH need a pull request"
else
  report missing "changes to $BRANCH need a pull request"
fi

if printf '%s' "$RULES" | jq -e 'any(.[]; .type == "pull_request" and .parameters.required_review_thread_resolution == true)' >/dev/null \
  || prot '.required_conversation_resolution.enabled == true'; then
  report ok "review threads must be resolved before a merge"
else
  report missing "review threads must be resolved before a merge"
fi

if has_rule non_fast_forward || prot '.url != null and .allow_force_pushes.enabled == false'; then
  report ok "force-pushes to $BRANCH are blocked"
else
  report missing "force-pushes to $BRANCH are blocked"
fi

if has_rule deletion || prot '.url != null and .allow_deletions.enabled == false'; then
  report ok "$BRANCH can't be deleted"
else
  report missing "$BRANCH can't be deleted"
fi

REQUIRED=$( { printf '%s' "$RULES" | jq -r '.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context'
  printf '%s' "$PROT" | jq -r '.required_status_checks | objects | (.contexts // [])[], ((.checks // [])[] | .context)'; } | sort -u)
if [ -z "$REQUIRED" ]; then
  report missing "status checks must pass before a merge"
elif printf '%s' "$RULES" | jq -e 'any(.[]; .type == "required_status_checks" and .parameters.strict_required_status_checks_policy == true)' >/dev/null \
  || prot '.required_status_checks.strict == true'; then
  report ok "status checks must pass on a branch up to date with $BRANCH"
else
  report missing "status checks must pass on a branch up to date with $BRANCH"
fi
while IFS= read -r c; do
  [ -n "$c" ] || continue
  if printf '%s\n' "$REQUIRED" | grep -Fxq -- "$c"; then
    report ok "required check: $c"
  else
    report missing "required check: $c"
  fi
done <<CHECKS_EOF
$CHECKS
CHECKS_EOF

# The rules bind the account the loop runs as only if it can't bypass them.
for id in $(printf '%s' "$RULES" | jq -r '[.[].ruleset_id | select(. != null)] | unique | .[]'); do
  by=$(gh api "repos/$REPO/rulesets/$id" --jq '.current_user_can_bypass // "unknown"' 2>/dev/null) || by=unknown
  case "$by" in
    never) report ok "ruleset $id binds this account" ;;
    *) report missing "ruleset $id binds this account (it can bypass: $by)" ;;
  esac
done
if prot '.url != null'; then
  if prot '(.required_pull_request_reviews.bypass_pull_request_allowances // {}) | ((.users // []) + (.teams // []) + (.apps // [])) | length > 0'; then
    report missing "no one can skip the pull request (branch protection lets some accounts bypass it)"
  fi
  if prot '.enforce_admins.enabled == true'; then
    report ok "branch protection binds admins"
  else
    report missing "branch protection binds admins"
  fi
fi

exit "$MISSING"
