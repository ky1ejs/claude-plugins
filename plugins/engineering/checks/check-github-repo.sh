#!/usr/bin/env bash
# Audits a GitHub repository's settings against the GitHub rules (github.md in
# the engineering skill). Read-only: it never changes a setting.
#
# Usage: check-github-repo.sh [--repo owner/repo] [--check name]... [--plan]
#        check-github-repo.sh --print-ruleset [--check name]...
#        check-github-repo.sh --repo owner/repo --update-ruleset id [--check name]...
#
# Each --check names a status check the default branch must require besides
# review-gate, as the repo host shows it (a CI job's name). --plan also prints,
# for each thing missing, the gh command that would fix it, for a person to
# read and run; nothing is run. --print-ruleset prints
# templates/github/ruleset-default-branch.json with the checks added.
# --update-ruleset prints the repo's ruleset <id> with the template's rules and
# bypass list merged in, for a PUT: it keeps the ruleset's name, enforcement,
# branches, other rules and required checks.
#
# Prints one line per rule: "ok: ...", "missing: ..." or "unknown: ..." (it
# couldn't read the setting, usually because only an admin can). Exit 0 when
# everything is ok, 1 when something is missing, 3 when nothing is missing but
# something couldn't be read or the script can't run. Needs gh and jq.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
TEMPLATES="$HERE/../templates/github"
ACTIONS_APP=15368 # the GitHub Actions app, which sets review-gate

REPO=""
CHECKS=""
PLAN=0
PRINT=0
UPDATE=""
need_value() {
  if [ $# -lt 2 ] || [ -z "$2" ]; then echo "check-github-repo: $1 needs a value" >&2; exit 3; fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--check|--update-ruleset) need_value "$@" ;;
  esac
  case "$1" in
    --repo) REPO=$2; shift 2 ;;
    --check) CHECKS="$CHECKS${CHECKS:+
}$2"; shift 2 ;;
    --plan) PLAN=1; shift ;;
    --print-ruleset) PRINT=1; shift ;;
    --update-ruleset) UPDATE=$2; shift 2 ;;
    *) echo "check-github-repo: unknown argument $1" >&2; exit 3 ;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "check-github-repo: needs jq" >&2; exit 3; }

# The template with the --check names added to its required checks.
template() {
  jq --argjson c "$(printf '%s\n' "$CHECKS" | jq -R 'select(length > 0) | {context: .}' | jq -s .)" \
    '(.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks) += $c' \
    "$TEMPLATES/ruleset-default-branch.json"
}
if [ "$PRINT" = 1 ]; then
  template
  exit $?
fi

command -v gh >/dev/null 2>&1 || { echo "check-github-repo: needs gh" >&2; exit 3; }
if [ -z "$REPO" ]; then
  REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) \
    || { echo "check-github-repo: can't tell which repo; pass --repo owner/repo" >&2; exit 3; }
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ERR="$WORK/err"
FIXES="$WORK/fixes"
: >"$FIXES"

# get <path>: the JSON at the API path. Fails when it can't be read; then
# not_found tells a 404 from any other failure.
get() { gh api "$1" 2>"$ERR"; }
not_found() { grep -q 'HTTP 404' "$ERR"; }
# get_all <path with ?> [<jq path to the list>]: every page of a list, as one
# array. Fails when a page can't be read.
get_all() {
  local page=1 all='[]' one
  while :; do
    one=$(get "$1&per_page=100&page=$page") || return 1
    one=$(printf '%s' "$one" | jq -c "${2:-.}")
    all=$(jq -cn --argjson a "$all" --argjson b "$one" '$a + $b')
    [ "$(printf '%s' "$one" | jq length)" -lt 100 ] && break
    page=$((page + 1))
  done
  printf '%s' "$all"
}

MISSING=0
UNKNOWN=0
ok() { echo "ok: $1"; }
missing() { # missing <rule> [<fix command or # comment>]...
  echo "missing: $1"
  MISSING=1
  shift
  for fix in "$@"; do [ -z "$fix" ] || printf '%s\n' "$fix" >>"$FIXES"; done
}
unknown() { echo "unknown: $1"; UNKNOWN=1; }
# is <json> <jq test>: whether the test holds for the JSON.
is() { printf '%s' "$1" | jq -e "$2" >/dev/null 2>&1; }

if [ -n "$UPDATE" ]; then
  CUR=$(get "repos/$REPO/rulesets/$UPDATE") || { echo "check-github-repo: can't read ruleset $UPDATE of $REPO" >&2; exit 3; }
  # Template rules replace the ruleset's rules of the same type. The pull
  # request rule keeps any setting the template doesn't name, and the
  # required checks keep every check the ruleset already requires.
  template | jq --argjson cur "$CUR" '
    . as $t
    | ($t.rules | map(.type)) as $types
    | ($cur.rules // []) as $old
    | ($old | map(select(.type == "pull_request")) | .[0].parameters // {}) as $oldpr
    | ($old | map(select(.type == "required_status_checks")) | .[0].parameters // {}) as $oldsc
    | {
        name: $cur.name,
        target: $cur.target,
        enforcement: $cur.enforcement,
        conditions: $cur.conditions,
        bypass_actors: $t.bypass_actors,
        rules: (
          ($old | map(select(.type as $x | $types | index($x) | not)))
          + ($t.rules | map(
              if .type == "pull_request" then .parameters = ($oldpr + .parameters)
              elif .type == "required_status_checks" then
                .parameters = ($oldsc + .parameters)
                | .parameters.required_status_checks =
                    (($oldsc.required_status_checks // []) + .parameters.required_status_checks
                     | reduce .[] as $c ([]; if any(.[]; .context == $c.context) then . else . + [$c] end))
              else . end))
        )
      }'
  exit $?
fi

if ! REPO_JSON=$(get "repos/$REPO"); then
  echo "check-github-repo: can't read $REPO" >&2
  exit 3
fi
BRANCH=$(printf '%s' "$REPO_JSON" | jq -r .default_branch)
ADMIN=0
is "$REPO_JSON" '.permissions.admin == true' && ADMIN=1
PRIVATE=0
is "$REPO_JSON" '.private == true' && PRIVATE=1
ADMIN_ONLY="only an admin can read it"

# Repository settings.
if is "$REPO_JSON" '.delete_branch_on_merge == true'; then
  ok "merged branches are deleted"
else
  missing "merged branches are deleted" "gh api -X PATCH repos/$REPO -F delete_branch_on_merge=true"
fi
if is "$REPO_JSON" '.allow_auto_merge == true'; then
  ok "auto-merge is allowed"
else
  missing "auto-merge is allowed" "gh api -X PATCH repos/$REPO -F allow_auto_merge=true"
fi

for feature in secret_scanning secret_scanning_push_protection; do
  rule="$(printf '%s' "$feature" | tr _ ' ') is on"
  if ! is "$REPO_JSON" '.security_and_analysis != null'; then
    unknown "$rule ($ADMIN_ONLY)"
  elif is "$REPO_JSON" ".security_and_analysis.$feature.status == \"enabled\""; then
    ok "$rule"
  elif [ "$PRIVATE" = 1 ]; then
    unknown "$rule (a private repo needs GitHub Secret Protection for it)"
  else
    missing "$rule" "gh api -X PATCH repos/$REPO -f 'security_and_analysis[$feature][status]=enabled'"
  fi
done

if [ "$ADMIN" = 0 ]; then
  unknown "Dependabot alerts are on ($ADMIN_ONLY)"
elif get "repos/$REPO/vulnerability-alerts" >/dev/null; then
  ok "Dependabot alerts are on"
elif not_found; then
  missing "Dependabot alerts are on" "gh api -X PUT repos/$REPO/vulnerability-alerts"
else
  unknown "Dependabot alerts are on (couldn't read it)"
fi

if [ "$ADMIN" = 0 ]; then
  unknown "Dependabot security updates are on ($ADMIN_ONLY)"
elif ! FIX_JSON=$(get "repos/$REPO/automated-security-fixes"); then
  if not_found; then
    missing "Dependabot security updates are on" "gh api -X PUT repos/$REPO/automated-security-fixes"
  else
    unknown "Dependabot security updates are on (couldn't read it)"
  fi
elif is "$FIX_JSON" '.enabled == true and .paused != true'; then
  ok "Dependabot security updates are on"
else
  missing "Dependabot security updates are on" "gh api -X PUT repos/$REPO/automated-security-fixes"
fi

if [ "$PRIVATE" = 0 ]; then
  if ! PVR=$(get "repos/$REPO/private-vulnerability-reporting"); then
    unknown "private vulnerability reporting is on (couldn't read it)"
  elif is "$PVR" '.enabled == true'; then
    ok "private vulnerability reporting is on"
  else
    missing "private vulnerability reporting is on" "gh api -X PUT repos/$REPO/private-vulnerability-reporting"
  fi
fi

# A repo that publishes releases keeps them immutable.
if RELEASES=$(get "repos/$REPO/releases?per_page=1") && is "$RELEASES" 'length > 0'; then
  if [ "$ADMIN" = 0 ]; then
    unknown "releases are immutable ($ADMIN_ONLY)"
  elif ! IMM=$(get "repos/$REPO/immutable-releases"); then
    if not_found; then
      missing "releases are immutable" "gh api -X PUT repos/$REPO/immutable-releases"
    else
      unknown "releases are immutable (couldn't read it)"
    fi
  elif is "$IMM" '.enabled == true'; then
    ok "releases are immutable"
  else
    missing "releases are immutable" "gh api -X PUT repos/$REPO/immutable-releases"
  fi
fi

# GitHub Actions settings.
if ! WF=$(get "repos/$REPO/actions/permissions/workflow"); then
  unknown "workflows get a read-only token by default ($ADMIN_ONLY)"
  unknown "GitHub Actions can't approve pull requests ($ADMIN_ONLY)"
else
  fix="gh api -X PUT repos/$REPO/actions/permissions/workflow -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false"
  if is "$WF" '.default_workflow_permissions == "read"'; then
    ok "workflows get a read-only token by default"
  else
    missing "workflows get a read-only token by default" "$fix"
    fix=""
  fi
  if is "$WF" '.can_approve_pull_request_reviews == false'; then
    ok "GitHub Actions can't approve pull requests"
  elif [ -n "$fix" ]; then
    missing "GitHub Actions can't approve pull requests" "$fix"
  else
    missing "GitHub Actions can't approve pull requests"
  fi
fi

if ! AP=$(get "repos/$REPO/actions/permissions"); then
  unknown "actions must be pinned to a commit SHA ($ADMIN_ONLY)"
elif is "$AP" '.sha_pinning_required == true'; then
  ok "actions must be pinned to a commit SHA"
elif is "$AP" '.enabled == false'; then
  ok "actions must be pinned to a commit SHA (GitHub Actions is off)"
elif ! allowed=$(printf '%s' "$AP" | jq -er '.allowed_actions'); then
  unknown "actions must be pinned to a commit SHA (couldn't read which actions are allowed)"
else
  missing "actions must be pinned to a commit SHA" \
    "# Run checks/check-actions-pinned.sh first: unpinned workflows fail once this is on." \
    "gh api -X PUT repos/$REPO/actions/permissions -F enabled=true -f allowed_actions=$allowed -F sha_pinning_required=true"
fi

if [ "$PRIVATE" = 0 ]; then
  if ! FORK=$(get "repos/$REPO/actions/permissions/fork-pr-contributor-approval"); then
    unknown "workflows from every outside contributor's fork wait for approval ($ADMIN_ONLY)"
  elif is "$FORK" '.approval_policy == "all_external_contributors"'; then
    ok "workflows from every outside contributor's fork wait for approval"
  else
    missing "workflows from every outside contributor's fork wait for approval" \
      "gh api -X PUT repos/$REPO/actions/permissions/fork-pr-contributor-approval -f approval_policy=all_external_contributors"
  fi
else
  if ! FORK=$(get "repos/$REPO/actions/permissions/fork-pr-workflows-private-repos"); then
    unknown "fork pull requests get no write token and no secrets ($ADMIN_ONLY)"
  elif is "$FORK" '.run_workflows_from_fork_pull_requests == false or (.send_write_tokens_to_workflows != true and .send_secrets_and_variables != true and .require_approval_for_fork_pr_workflows == true)'; then
    ok "fork pull requests get no write token and no secrets"
  else
    missing "fork pull requests get no write token and no secrets" \
      "gh api -X PUT repos/$REPO/actions/permissions/fork-pr-workflows-private-repos -F run_workflows_from_fork_pull_requests=false"
  fi
fi

# Who can write. The review gate trusts admins' pushes, and a workflow on any
# branch someone can push to could set its status.
if ! COLLAB=$(get_all "repos/$REPO/collaborators?affiliation=all"); then
  unknown "only admins can push (couldn't list collaborators)"
else
  writers=$(printf '%s' "$COLLAB" | jq -r '.[] | select(.permissions.push == true and .permissions.admin != true) | .login')
  teams=""
  if is "$REPO_JSON" '.owner.type == "Organization"'; then
    if TEAMS=$(get_all "repos/$REPO/teams?"); then
      teams=$(printf '%s' "$TEAMS" | jq -r '.[] | select(.permission == "push" or .permission == "maintain") | .slug')
    else
      unknown "no team below admin can push (couldn't list teams)"
    fi
  fi
  if [ -z "$writers$teams" ]; then
    ok "only admins can push"
  else
    list=$(printf '%s\n%s\n' "$writers" "$teams" | grep -v '^$' | tr '\n' ' ')
    missing "only admins can push (also: ${list% })" \
      "# Lower each of these to triage in Settings > Collaborators and teams: ${list% }"
  fi
fi

# The default branch's rules, from every ruleset that applies to it.
if ! RULES=$(get "repos/$REPO/rules/branches/$BRANCH"); then
  unknown "rules on $BRANCH (couldn't read them)"
else
  # Change the repo's own ruleset on the branch if it has one, so two don't overlap; otherwise create one.
  check_args=$(printf '%s\n' "$CHECKS" | grep -v '^$' | sed 's/.*/ --check "&"/' | tr -d '\n')
  own=$(printf '%s' "$RULES" | jq -r '[.[] | select(.ruleset_source_type == "Repository") | .ruleset_id | select(. != null)] | unique | .[0] // empty')
  if [ -n "$own" ]; then
    rules_note="# Merge the template's rules into ruleset $own, keeping its branches, other rules and required checks; it also limits its bypass list to admins through a pull request. Check the printed JSON first:"
    rules_fix="checks/check-github-repo.sh --repo $REPO --update-ruleset $own$check_args | gh api -X PUT repos/$REPO/rulesets/$own --input -"
  else
    rules_note="# Create the ruleset, with a --check for each CI job $BRANCH must pass:"
    rules_fix="checks/check-github-repo.sh --print-ruleset$check_args | gh api -X POST repos/$REPO/rulesets --input -"
  fi
  rule_check() { # rule_check <description> <jq test on the rules list>
    if is "$RULES" "$2"; then
      ok "$1"
    else
      missing "$1" "${rules_fix:+$rules_note}" "$rules_fix"
      rules_fix=""
    fi
  }
  pr='.[] | select(.type == "pull_request") | .parameters'
  rule_check "changes to $BRANCH need a pull request with one approval" "any($pr; .required_approving_review_count >= 1)"
  rule_check "a push dismisses earlier approvals" "any($pr; .dismiss_stale_reviews_on_push == true)"
  rule_check "the most recent push needs someone else's approval" "any($pr; .require_last_push_approval == true)"
  rule_check "review threads must be resolved before a merge" "any($pr; .required_review_thread_resolution == true)"
  rule_check "force-pushes to $BRANCH are blocked" 'any(.[]; .type == "non_fast_forward")'
  rule_check "$BRANCH can't be deleted" 'any(.[]; .type == "deletion")'
  checks='[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]]'
  rule_check "review-gate is required, from GitHub Actions" "any(${checks}[]; .context == \"review-gate\" and .integration_id == $ACTIONS_APP)"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    rule_check "required check: $c" "any(${checks}[]; .context == $(printf '%s' "$c" | jq -R .))"
  done <<CHECKS_EOF
$CHECKS
CHECKS_EOF

  # Who can bypass them. Only admins, and only through a pull request.
  for id in $(printf '%s' "$RULES" | jq -r '[.[].ruleset_id | select(. != null)] | unique | .[]'); do
    if ! RS=$(get "repos/$REPO/rulesets/$id") || ! is "$RS" '.bypass_actors != null'; then
      unknown "ruleset $id lets only admins bypass it, through a pull request ($ADMIN_ONLY)"
    elif is "$RS" 'all(.bypass_actors[]; (.actor_type == "RepositoryRole" and .actor_id == 5) or .actor_type == "OrganizationAdmin") and all(.bypass_actors[]; .bypass_mode == "pull_request")'; then
      ok "ruleset $id lets only admins bypass it, through a pull request"
    else
      missing "ruleset $id lets only admins bypass it, through a pull request" \
        "# Set ruleset $id's bypass list to the repository admin role, \"For pull requests only\"."
    fi
  done
fi
if get "repos/$REPO/branches/$BRANCH/protection" >/dev/null; then
  missing "$BRANCH uses a ruleset, not classic branch protection" \
    "# Once the ruleset above is active, remove classic protection:" \
    "gh api -X DELETE repos/$REPO/branches/$BRANCH/protection"
fi

# A tag ruleset on every tag.
if ! SETS=$(get_all "repos/$REPO/rulesets?targets=tag"); then
  unknown "tags can't be created, moved or deleted except by admins and GitHub Actions (couldn't list rulesets)"
else
  found=0
  tag_unknown=0
  for id in $(printf '%s' "$SETS" | jq -r '.[] | select(.target == "tag" and .enforcement == "active") | .id'); do
    RS=$(get "repos/$REPO/rulesets/$id") || { tag_unknown=1; continue; }
    is "$RS" '(.conditions.ref_name.include | index("~ALL")) and ([.rules[].type] | contains(["creation", "update", "deletion"]))' || continue
    if ! is "$RS" '.bypass_actors != null'; then
      tag_unknown=1
    elif is "$RS" "all(.bypass_actors[]; (.actor_type == \"RepositoryRole\" and .actor_id == 5) or .actor_type == \"OrganizationAdmin\" or (.actor_type == \"Integration\" and .actor_id == $ACTIONS_APP))"; then
      found=1
    fi
  done
  if [ "$found" = 1 ]; then
    ok "tags can't be created, moved or deleted except by admins and GitHub Actions"
  elif [ "$tag_unknown" = 1 ]; then
    unknown "tags can't be created, moved or deleted except by admins and GitHub Actions (couldn't read a tag ruleset's bypass list; $ADMIN_ONLY)"
  else
    missing "tags can't be created, moved or deleted except by admins and GitHub Actions" \
      "gh api -X POST repos/$REPO/rulesets --input templates/github/ruleset-tags.json"
  fi
fi

# Environments that hold a secret: each limited to the default branch.
if ! ENVS=$(get_all "repos/$REPO/environments?" .environments); then
  unknown "environments with secrets are limited to $BRANCH (couldn't list them)"
else
  for env in $(printf '%s' "$ENVS" | jq -r '.[].name | @uri'); do
    name=$(printf '%s' "$ENVS" | jq -r --arg e "$env" '.[] | select((.name | @uri) == $e) | .name')
    if ! SECRETS=$(get "repos/$REPO/environments/$env/secrets?per_page=1"); then
      unknown "environment $name is limited to $BRANCH, if it holds a secret (couldn't list its secrets; $ADMIN_ONLY)"
      continue
    fi
    is "$SECRETS" '.total_count > 0' || continue
    policy=$(printf '%s' "$ENVS" | jq -c --arg e "$env" '.[] | select((.name | @uri) == $e) | .deployment_branch_policy')
    fix0="# A PUT may reset what it leaves out: add environment $name's reviewers and wait_timer to it if it has them."
    fix1="gh api -X PUT repos/$REPO/environments/$env -F 'deployment_branch_policy[protected_branches]=false' -F 'deployment_branch_policy[custom_branch_policies]=true'"
    fix2="gh api -X POST repos/$REPO/environments/$env/deployment-branch-policies -f name=$BRANCH -f type=branch"
    if is "$policy" '.custom_branch_policies == true'; then
      if ! POL=$(get_all "repos/$REPO/environments/$env/deployment-branch-policies?" .branch_policies); then
        unknown "environment $name is limited to $BRANCH (couldn't read its branches)"
      elif printf '%s' "$POL" | jq -e --arg b "$BRANCH" 'length > 0 and all(.[]; .name == $b and (.type // "branch") == "branch")' >/dev/null; then
        ok "environment $name is limited to $BRANCH"
      else
        missing "environment $name is limited to $BRANCH" "# Remove every branch and tag rule but $BRANCH from environment $name." "$fix2"
      fi
    else
      # "Protected branches" lets every protected branch in, and every branch when none is protected.
      missing "environment $name is limited to $BRANCH" "$fix0" "$fix1" "$fix2"
    fi
  done
fi

# Files on the default branch: Dependabot's config and the workflows.
file_text() { # file_text <path>: the file's text on the default branch
  local json
  json=$(get "repos/$REPO/contents/$1?ref=$BRANCH") || return 1
  printf '%s' "$json" | jq -er '.content | gsub("\\s"; "") | @base64d'
}
if DEP=$(file_text .github/dependabot.yml) || DEP=$(file_text .github/dependabot.yaml); then
  if printf '%s\n' "$DEP" | grep -Eq '^[[:space:]]*-?[[:space:]]*package-ecosystem:[[:space:]]*["'\'']?github-actions'; then
    ok "Dependabot updates GitHub Actions"
  else
    missing "Dependabot updates GitHub Actions" "# Add the github-actions entry from templates/github/dependabot.yml to .github/dependabot.yml."
  fi
elif not_found; then
  missing "Dependabot updates GitHub Actions" "# Copy templates/github/dependabot.yml to .github/dependabot.yml and add the repo's package managers."
else
  unknown "Dependabot updates GitHub Actions (couldn't read .github/dependabot.yml)"
fi

if WFS=$(get "repos/$REPO/contents/.github/workflows?ref=$BRANCH"); then
  wf_bad=0
  for f in $(printf '%s' "$WFS" | jq -r '.[] | select(.type == "file" and (.name | test("\\.ya?ml$"))) | .path'); do
    if ! text=$(file_text "$f"); then
      unknown "$f (couldn't read it)"
      wf_bad=1
      continue
    fi
    # Any mention outside a comment: on: pull_request_target, a flow list, a block list or a key.
    if printf '%s\n' "$text" | sed 's/#.*//' | grep -Eq '(^|[^[:alnum:]_-])pull_request_target([^[:alnum:]_-]|$)'; then
      wf_bad=1
      missing "$f doesn't use pull_request_target" "# Move $f to a pull_request run plus a workflow_run, as templates/github/workflows/ does."
    fi
    top=$(printf '%s\n' "$text" | tr -d '\r' | sed 's/#.*//' | grep -E '^permissions:' | head -1)
    if [ -z "$top" ] || printf '%s\n' "$top" | grep -Eq 'write-all'; then
      wf_bad=1
      missing "$f sets top-level permissions, not write-all" "# Add a top-level permissions: block to $f (permissions: {} or contents: read), and grant more per job."
    fi
  done
  [ "$wf_bad" = 0 ] && ok "workflows use no pull_request_target and set top-level permissions, not write-all"
elif not_found; then
  ok "no workflows"
else
  unknown "workflows (couldn't list .github/workflows)"
fi

if [ "$PLAN" = 1 ] && [ -s "$FIXES" ]; then
  echo
  echo "To fix what is missing (read each first; nothing was run). Paths are from plugins/engineering:"
  awk '!seen[$0]++' "$FIXES"
fi

if [ "$MISSING" = 1 ]; then exit 1; fi
if [ "$UNKNOWN" = 1 ]; then exit 3; fi
exit 0
