#!/usr/bin/env bash
# Tests for the engineering plugin's optional CI checks, with stub Apple tools
# and a stub gh. Usage: plugins/engineering/tests/run.sh. Needs git and jq;
# runs the review gate's tests too when node is installed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
CHECKS="$HERE/../checks"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAILS=0
expect() { # expect <name> <want exit> <command...>
  local name=$1 want=$2 got
  shift 2
  "$@" >"$WORK/out" 2>&1
  got=$?
  if [ "$got" = "$want" ]; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
    echo "FAIL: $name (want exit $want, got $got)"
    sed 's/^/    /' "$WORK/out"
  fi
}

# Stub tools. STUB_OS sets uname -s; FAIL_<TOOL>=1 makes a tool fail.
BIN="$WORK/bin"
mkdir -p "$BIN"
cat >"$BIN/uname" <<'STUB'
#!/usr/bin/env bash
echo "${STUB_OS:-Darwin}"
STUB
for tool in codesign spctl pkgutil; do
  upper=$(echo "$tool" | tr '[:lower:]' '[:upper:]')
  # shellcheck disable=SC2016 # the stub expands it, not this script
  printf '#!/usr/bin/env bash\n[ "${FAIL_%s:-0}" = 1 ] && exit 1\nexit 0\n' "$upper" >"$BIN/$tool"
done
cat >"$BIN/xcrun" <<'STUB'
#!/usr/bin/env bash
[ "$1" = stapler ] && [ "${FAIL_STAPLER:-0}" = 1 ] && exit 1
exit 0
STUB
cat >"$BIN/ditto" <<'STUB'
#!/usr/bin/env bash
# ditto -x -k <zip> <dest>: unpack an app unless the zip is named *noapp*.
[ "${FAIL_DITTO:-0}" = 1 ] && exit 1
case "$3" in *noapp*) exit 0 ;; esac
mkdir -p "$4/Example.app/Contents"
case "$3" in *deep*) mkdir -p "$4/a/b/c/d/Deep.app/Contents" ;; esac
STUB
cat >"$BIN/unzip" <<'STUB'
#!/usr/bin/env bash
# unzip -Z1 <zip>: list an app unless the zip is named *noapp*.
[ "${FAIL_UNZIP:-0}" = 1 ] && exit 9
case "$2" in *noapp*) echo "notes.txt" ;; *) printf 'Example.app/\nExample.app/Contents/\n' ;; esac
STUB
chmod +x "$BIN"/*
export PATH="$BIN:$PATH"

# verify-release-artifacts.sh
V="$CHECKS/verify-release-artifacts.sh"
A="$WORK/artifacts"
mkdir -p "$A/Example.app"
echo data >"$A/notes.txt"
echo data >"$A/Example.dmg"
echo data >"$A/Example.pkg"
echo data >"$A/Example.zip"
echo data >"$A/noapp.zip"
: >"$A/empty.dmg"

expect "no arguments" 2 "$V"
expect "missing artifact" 1 "$V" "$A/notes.txt" "$A/gone.dmg"
expect "empty artifact" 1 "$V" "$A/empty.dmg"
expect "plain file present" 0 "$V" "$A/notes.txt"
expect "all Apple artifacts pass" 0 "$V" "$A/Example.app" "$A/Example.dmg" "$A/Example.pkg" "$A/Example.zip"
expect "zip with no app" 0 "$V" "$A/noapp.zip"
expect "zip with no app off macOS" 0 env STUB_OS=Linux "$V" "$A/noapp.zip"
expect "zip with an app off macOS" 1 env STUB_OS=Linux "$V" "$A/Example.zip"
expect "unreadable zip" 1 env FAIL_UNZIP=1 "$V" "$A/noapp.zip"
expect "zipped app not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.zip"
expect "zipped app codesign fails" 1 env FAIL_CODESIGN=1 "$V" "$A/Example.zip"
cp "$A/Example.zip" "$A/deep.zip"
expect "zip with a deeply nested app" 0 "$V" "$A/deep.zip"
grep -q "Deep.app" "$WORK/out" || { FAILS=$((FAILS + 1)); echo "FAIL: nested app not checked"; cat "$WORK/out"; }
expect "app codesign fails" 1 env FAIL_CODESIGN=1 "$V" "$A/Example.app"
expect "app rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.app"
expect "dmg not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.dmg"
expect "dmg rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.dmg"
expect "pkg not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.pkg"
expect "pkg rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.pkg"
expect "Apple artifact off macOS" 1 env STUB_OS=Linux "$V" "$A/Example.dmg"
expect "plain file off macOS" 0 env STUB_OS=Linux "$V" "$A/notes.txt"
expect "dmg codesign fails" 1 env FAIL_CODESIGN=1 "$V" "$A/Example.dmg"
expect "app not stapled" 1 env FAIL_STAPLER=1 "$V" "$A/Example.app"
expect "pkg signature fails" 1 env FAIL_PKGUTIL=1 "$V" "$A/Example.pkg"
expect "zip app rejected" 1 env FAIL_SPCTL=1 "$V" "$A/Example.zip"
expect "zip won't unpack" 1 env FAIL_DITTO=1 "$V" "$A/Example.zip"
expect "one failure fails all" 1 env FAIL_STAPLER=1 "$V" "$A/notes.txt" "$A/Example.dmg"

# Repo fixtures for the two repo checks.
new_repo() { # new_repo <dir>: an empty git repo
  rm -rf "$1"
  mkdir -p "$1"
  git -C "$1" init -q
}
commit_all() { git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@t commit -qm t; }

# check-apple-project.sh
P="$CHECKS/check-apple-project.sh"
R="$WORK/repo"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'name: App\noptions:\n  deploymentTarget:\n    iOS: "17.0"\n' >"$R/project.yml"
printf 'jobs:\n  build:\n    runs-on: macos-15\n    steps:\n      - run: sudo xcode-select -s /Applications/Xcode_16.2.app\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "good XcodeGen repo" 0 "$P" "$R"

mkdir -p "$R/App.xcodeproj"
echo x >"$R/App.xcodeproj/project.pbxproj"
commit_all "$R"
expect "committed xcodeproj" 1 "$P" "$R"

new_repo "$R"
printf 'name: App\noptions:\n  bundleIdPrefix: com.example\n' >"$R/project.yml"
commit_all "$R"
expect "no deployment target" 1 "$P" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'options:\n  deploymentTarget:\n    macOS: "14.0"\n' >"$R/project.yml"
printf 'jobs:\n  build:\n    runs-on: macos-latest\n    steps:\n      - run: xcodebuild\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "macOS job with no Xcode selected" 1 "$P" "$R"

new_repo "$R"
printf 'let project = Project(name: "App", targets: [.target(name: "App", destinations: .iOS, deploymentTargets: .iOS("17.0"))])\n' >"$R/Project.swift"
commit_all "$R"
expect "Tuist project with deployment targets" 0 "$P" "$R"

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "no generator spec" 1 "$P" "$R"

mac_repo() { # mac_repo <workflow text>: a repo with a good spec and that workflow
  new_repo "$R"
  mkdir -p "$R/.github/workflows" "$R/sub"
  printf 'options:\n  deploymentTarget:\n    macOS: "14.0"\n' >"$R/project.yml"
  printf '%b' "$1" >"$R/.github/workflows/ci.yml"
  echo x >"$R/sub/file"
  commit_all "$R"
}
mac_repo 'jobs:\n  build:\n    runs-on: [self-hosted, macOS, ARM64]\n    steps:\n      - run: xcodebuild\n'
expect "self-hosted macOS label list" 1 "$P" "$R"
mac_repo 'jobs:\n  build:\n    runs-on:\n      - self-hosted\n      - macOS\n    steps:\n      - run: xcodebuild\n'
expect "runs-on as a block list" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: sudo xcode-select -s /Applications/Xcode_16.2.app\n  b:\n    runs-on: macos-15\n    steps:\n      - run: xcodebuild\n'
expect "one of two macOS jobs selects no Xcode" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcode-select -p\n'
expect "xcode-select -p only prints" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      # sudo xcode-select -s /Applications/Xcode_16.2.app\n      - run: xcodebuild\n'
expect "selection only in a comment" 1 "$P" "$R"
mac_repo 'env:\n  DEVELOPER_DIR: /Applications/Xcode_16.2.app/Contents/Developer\njobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcodebuild\n'
expect "workflow-level DEVELOPER_DIR" 0 "$P" "$R"
# shellcheck disable=SC2016 # the expression is workflow text, not shell
mac_repo 'jobs:\n  a:\n    strategy:\n      matrix:\n        os: [ubuntu-latest, macos-15]\n    runs-on: ${{ matrix.os }}\n    steps:\n      - run: make\n'
expect "macOS through a matrix" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: make\n'
expect "Linux-only job" 0 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - uses: maxim-lobanov/setup-xcode@0123456789abcdef0123456789abcdef01234567\n        with:\n          xcode-version: "16.2"\n'
expect "setup-xcode with a version" 0 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - uses: maxim-lobanov/setup-xcode@0123456789abcdef0123456789abcdef01234567\n        with:\n          xcode-version: latest-stable\n'
expect "setup-xcode latest-stable" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: sudo xcode-select -s /Applications/Xcode.app\n'
expect "unversioned Xcode.app" 1 "$P" "$R"
# shellcheck disable=SC2016 # workflow text, not shell
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: echo "$DEVELOPER_DIR"\n'
expect "only reads DEVELOPER_DIR" 1 "$P" "$R"
# shellcheck disable=SC2016 # workflow text, not shell
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    env:\n      DEVELOPER_DIR: /Applications/Xcode_${{ env.XCODE }}.app/Contents/Developer\n    steps:\n      - run: xcodebuild\n'
expect "job DEVELOPER_DIR from an expression" 0 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcodes select 16.2\n'
expect "xcodes select with a version" 0 "$P" "$R"
mac_repo 'jobs: # all jobs\n  build:\n    runs-on: macos-15\n    steps:\n      - run: xcodebuild\n'
expect "jobs line with a comment" 1 "$P" "$R"
mac_repo '"jobs":\n  "build":\n    "runs-on": macos-15\n    steps:\n      - run: xcodebuild\n'
expect "quoted keys" 1 "$P" "$R"
grep -q "job build runs on macOS" "$WORK/out" || { FAILS=$((FAILS + 1)); echo "FAIL: quoted job name misread"; cat "$WORK/out"; }

deploy_repo() { # deploy_repo <spec name> <spec text> [<other file> <text>]
  new_repo "$R"
  printf '%b' "$2" >"$R/$1"
  if [ $# -ge 4 ]; then mkdir -p "$R/$(dirname "$3")"; printf '%b' "$4" >"$R/$3"; fi
  commit_all "$R"
}
deploy_repo project.yml 'settings:\n  base:\n    MACOSX_DEPLOYMENT_TARGET: "14.0"\n'
expect "target as a build setting" 0 "$P" "$R"
deploy_repo project.yml 'include:\n  - base.yml\n' base.yml 'options:\n  deploymentTarget:\n    iOS: "17.0"\n'
expect "target in an included file" 0 "$P" "$R"
deploy_repo Project.swift 'let project = Project.app(name: "App")\n' Tuist/ProjectDescriptionHelpers/Project+App.swift 'deploymentTargets: .iOS("17.0")\n'
expect "target in a Tuist helper" 0 "$P" "$R"
deploy_repo project.yml 'name: App\n' .github/workflows/ci.yml 'env:\n  MACOSX_DEPLOYMENT_TARGET: "14.0"\n'
expect "target only in a workflow" 1 "$P" "$R"
mac_repo 'jobs:\n  a:\n    runs-on: macos-15\n    steps:\n      - run: xcodes select 16.2\n'
expect "run from a subfolder" 0 "$P" "$R/sub"
expect "outside a git checkout" 2 "$P" "$WORK/artifacts"

# check-actions-pinned.sh
K="$CHECKS/check-actions-pinned.sh"
SHA=0123456789abcdef0123456789abcdef01234567

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v4\n      - uses: "actions/cache@%s"\n      - uses: ./local-action\n      - uses: docker://alpine@sha256:%s\n' "$SHA" "$SHA" "$SHA${SHA:0:24}" >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "all pinned" 0 "$K" "$R"

printf 'jobs:\n  b:\n    uses: org/repo/.github/workflows/x.yml@main\n' >"$R/.github/workflows/reuse.yml"
commit_all "$R"
expect "reusable workflow on a branch" 1 "$K" "$R"

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - name: checkout\n        uses: actions/checkout@v4\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "tag reference" 1 "$K" "$R"

printf 'jobs:\n  a:\n    steps:\n      - uses: docker://alpine:3\n' >"$R/.github/workflows/ci.yml"
commit_all "$R"
expect "docker image on a tag" 1 "$K" "$R"

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "no workflows" 0 "$K" "$R"
expect "pin check outside a git checkout" 2 "$K" "$WORK/artifacts"

new_repo "$R"
mkdir -p "$R/.github/workflows" "$R/sub"
printf 'jobs:\r\n  a:\r\n    steps:\r\n      - uses: actions/checkout@%s   \r\n      - uses: actions/cache@v4\r\n' "$SHA" >"$R/.github/workflows/ci.yml"
echo x >"$R/sub/file"
commit_all "$R"
expect "CRLF and trailing spaces still read; tag caught from a subfolder" 1 "$K" "$R/sub"
if ! grep -q "actions/cache@v4" "$WORK/out" || grep -q "checkout" "$WORK/out"; then
  FAILS=$((FAILS + 1)); echo "FAIL: CRLF pin misread"; cat "$WORK/out"
fi

# check-github-repo.sh, with a stub gh that serves fixture files. A path the
# fixture has no file for answers 404; a file named <key>.403 answers 403.
G="$CHECKS/check-github-repo.sh"
FIX="$WORK/gh"
cat >"$BIN/gh" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$FIX/calls"
[ "$1" = api ] || { echo "stub gh: only api" >&2; exit 1; }
key=$(printf '%s' "$2" | sed 's#[/?&=]#_#g')
if [ -f "$FIX/$key.403" ]; then echo "gh: Forbidden (HTTP 403)" >&2; exit 1; fi
if [ -f "$FIX/$key" ]; then cat "$FIX/$key"; exit 0; fi
echo "gh: Not Found (HTTP 404)" >&2
exit 1
STUB
chmod +x "$BIN/gh"
export FIX
fix() { printf '%s' "$2" >"$FIX/$(printf '%s' "$1" | sed 's#[/?&=]#_#g')"; }
fix_file() { # fix_file <path in repo> <text>
  fix "repos/o/r/contents/$1?ref=main" "{\"content\": \"$(printf '%b' "$2" | base64 | tr -d '\n')\"}"
}
good_repo() { # every setting as github.md wants it
  rm -rf "$FIX"
  mkdir -p "$FIX"
  : >"$FIX/calls"
  fix repos/o/r '{"default_branch": "main", "private": false, "permissions": {"admin": true}, "owner": {"type": "User"}, "delete_branch_on_merge": true, "allow_auto_merge": true, "security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}'
  fix repos/o/r/vulnerability-alerts ''
  fix repos/o/r/automated-security-fixes '{"enabled": true, "paused": false}'
  fix repos/o/r/private-vulnerability-reporting '{"enabled": true}'
  fix 'repos/o/r/releases?per_page=1' '[{"id": 1}]'
  fix repos/o/r/immutable-releases '{"enabled": true, "enforced_by_owner": false}'
  fix repos/o/r/actions/permissions/workflow '{"default_workflow_permissions": "read", "can_approve_pull_request_reviews": false}'
  fix repos/o/r/actions/permissions '{"enabled": true, "allowed_actions": "all", "sha_pinning_required": true}'
  fix repos/o/r/actions/permissions/fork-pr-contributor-approval '{"approval_policy": "all_external_contributors"}'
  fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=1' '[{"login": "owner", "permissions": {"admin": true, "push": true}}, {"login": "reader", "permissions": {"admin": false, "push": false}}]'
  fix repos/o/r/rules/branches/main '[{"type": "deletion", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "non_fast_forward", "ruleset_id": 1, "ruleset_source_type": "Repository"}, {"type": "pull_request", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_approving_review_count": 1, "dismiss_stale_reviews_on_push": true, "require_last_push_approval": true, "required_review_thread_resolution": true}}, {"type": "required_status_checks", "ruleset_id": 1, "ruleset_source_type": "Repository", "parameters": {"required_status_checks": [{"context": "review-gate", "integration_id": 15368}, {"context": "build"}]}}]'
  fix repos/o/r/rulesets/1 '{"id": 1, "target": "branch", "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "pull_request"}]}'
  fix 'repos/o/r/rulesets?targets=tag&per_page=100&page=1' '[{"id": 2, "target": "tag", "enforcement": "active"}]'
  fix repos/o/r/rulesets/2 '{"id": 2, "target": "tag", "conditions": {"ref_name": {"include": ["~ALL"]}}, "rules": [{"type": "creation"}, {"type": "update"}, {"type": "deletion"}], "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}, {"actor_id": 15368, "actor_type": "Integration", "bypass_mode": "always"}]}'
  fix 'repos/o/r/environments?&per_page=100&page=1' '{"environments": [{"name": "release", "deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}]}'
  fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": [{"name": "main", "type": "branch"}]}'
  fix 'repos/o/r/environments/release/secrets?per_page=1' '{"total_count": 1, "secrets": [{"name": "KEY"}]}'
  fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: "github-actions"\n    directory: /\n'
  fix 'repos/o/r/contents/.github/workflows?ref=main' '[{"type": "file", "name": "ci.yml", "path": ".github/workflows/ci.yml"}]'
  fix_file .github/workflows/ci.yml 'on: pull_request\npermissions:\n  contents: read\njobs: {}\n'
}
expect_out() { # expect_out <name> <text the last run printed>
  if grep -Fq -- "$2" "$WORK/out"; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: $1 (no \"$2\")"; sed 's/^/    /' "$WORK/out"; fi
}

good_repo
expect "repo set up as the rules say" 0 "$G" --repo o/r --check build
expect "a required check the ruleset lacks" 1 "$G" --repo o/r --check build --check lint
expect_out "names the missing check" "missing: required check: lint"

good_repo
fix repos/o/r/rules/branches/main '[]'
expect "no ruleset on the default branch" 1 "$G" --repo o/r --plan
expect_out "pull request rule missing" "missing: changes to main need a pull request with one approval"
expect_out "plan applies the ruleset" "checks/check-github-repo.sh --print-ruleset | gh api -X POST repos/o/r/rulesets --input -"
if grep -q -- '-X' "$FIX/calls"; then FAILS=$((FAILS + 1)); echo "FAIL: --plan changed something"; cat "$FIX/calls"; else PASS=$((PASS + 1)); fi

good_repo
fix repos/o/r/rulesets/1 '{"id": 1, "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]}'
expect "admins bypass outside pull requests" 1 "$G" --repo o/r
expect_out "bypass named" "missing: ruleset 1 lets only admins bypass it, through a pull request"

good_repo
fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=1' '[{"login": "owner", "permissions": {"admin": true, "push": true}}, {"login": "pat", "permissions": {"admin": false, "push": true}}]'
expect "a writer who isn't an admin" 1 "$G" --repo o/r
expect_out "writer named" "missing: only admins can push (also: pat)"

good_repo
fix 'repos/o/r/environments?&per_page=100&page=1' '{"environments": [{"name": "release", "deployment_branch_policy": null}]}'
expect "environment open to every branch" 1 "$G" --repo o/r --plan
expect_out "environment fix" "gh api -X POST repos/o/r/environments/release/deployment-branch-policies -f name=main -f type=branch"

good_repo
fix 'repos/o/r/environments/release/deployment-branch-policies?&per_page=100&page=1' '{"branch_policies": [{"name": "main", "type": "branch"}, {"name": "release/*", "type": "branch"}]}'
expect "environment open to another branch" 1 "$G" --repo o/r

good_repo
fix_file .github/workflows/ci.yml 'on:\n  pull_request_target:\njobs: {}\n'
expect "pull_request_target and no top-level permissions" 1 "$G" --repo o/r
expect_out "pull_request_target named" "missing: .github/workflows/ci.yml doesn't use pull_request_target"
expect_out "permissions named" "missing: .github/workflows/ci.yml sets top-level permissions"

good_repo
fix_file .github/dependabot.yml 'version: 2\nupdates:\n  - package-ecosystem: npm\n'
expect "Dependabot leaves actions alone" 1 "$G" --repo o/r
rm "$FIX/repos_o_r_contents_.github_dependabot.yml_ref_main"
expect "no Dependabot config" 1 "$G" --repo o/r
expect_out "Dependabot named" "missing: Dependabot updates GitHub Actions"

good_repo
fix 'repos/o/r/rulesets?targets=tag&per_page=100&page=1' '[]'
expect "no tag ruleset" 1 "$G" --repo o/r

good_repo
touch "$FIX/repos_o_r_actions_permissions_workflow.403"
expect "an unreadable setting with nothing missing" 3 "$G" --repo o/r
expect_out "unreadable setting named" "unknown: workflows get a read-only token by default"

good_repo
fix repos/o/r/immutable-releases '{"enabled": false, "enforced_by_owner": false}'
expect "mutable releases" 1 "$G" --repo o/r
fix 'repos/o/r/releases?per_page=1' '[]'
expect "no releases, so mutability doesn't matter" 0 "$G" --repo o/r

good_repo
fix repos/o/r/branches/main/protection '{"url": "x"}'
expect "classic branch protection too" 1 "$G" --repo o/r

# Review fixes: each case below once passed when it shouldn't have.
for form in 'on: pull_request_target\n' 'on: [push, pull_request_target]\n' 'on:\n  - pull_request_target\n' 'on:\n  "pull_request_target":\n'; do
  good_repo
  fix_file .github/workflows/ci.yml "${form}permissions: {}\njobs: {}\n"
  expect "pull_request_target found in: $form" 1 "$G" --repo o/r
done
good_repo
fix_file .github/workflows/ci.yml 'on: pull_request # not pull_request_target\npermissions: {}\njobs: {}\n'
expect "pull_request_target only in a comment" 0 "$G" --repo o/r

good_repo
fix repos/o/r/rules/branches/main '[{"type": "deletion", "ruleset_id": 1, "ruleset_source_type": "Repository"}]'
expect "the repo's own ruleset lacks rules" 1 "$G" --repo o/r --plan
expect_out "plan changes the repo's own ruleset" "| gh api -X PUT repos/o/r/rulesets/1 --input -"
good_repo
fix repos/o/r/rules/branches/main '[]'
expect "no ruleset" 1 "$G" --repo o/r --plan
expect_out "plan creates one when the repo has none" "| gh api -X POST repos/o/r/rulesets --input -"

good_repo
rm "$FIX/repos_o_r_automated-security-fixes"
expect "security updates off" 1 "$G" --repo o/r --plan
expect_out "security updates fix" "gh api -X PUT repos/o/r/automated-security-fixes"

good_repo
fix repos/o/r '{"default_branch": "main", "private": false, "permissions": {"admin": false}, "owner": {"type": "User"}, "delete_branch_on_merge": true, "allow_auto_merge": true, "security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}'
expect "not an admin" 3 "$G" --repo o/r
expect_out "immutable releases unknown without admin" "unknown: releases are immutable"
expect_out "security updates unknown without admin" "unknown: Dependabot security updates are on"

good_repo
fix repos/o/r/rulesets/2 '{"id": 2, "target": "tag", "conditions": {"ref_name": {"include": ["~ALL"]}}, "rules": [{"type": "creation"}, {"type": "update"}, {"type": "deletion"}], "bypass_actors": null}'
expect "tag ruleset bypass hidden" 3 "$G" --repo o/r
expect_out "tag ruleset unknown" "unknown: tags can't be created"

good_repo
fix 'repos/o/r/environments?&per_page=100&page=1' '{"environments": [{"name": "release", "deployment_branch_policy": {"protected_branches": true, "custom_branch_policies": false}}]}'
expect "environment open to protected branches" 1 "$G" --repo o/r
expect_out "protected branches named" "missing: environment release is limited to main"
fix 'repos/o/r/environments/release/secrets?per_page=1' '{"total_count": 0, "secrets": []}'
expect "environment with no secret isn't checked" 0 "$G" --repo o/r
rm "$FIX/repos_o_r_environments_release_secrets_per_page_1"
expect "environment secrets unreadable" 3 "$G" --repo o/r

# Second review: printed commands keep what the repo has, and lists are paged.
good_repo
fix repos/o/r/rulesets/1 '{"id": 1, "name": "protect", "target": "branch", "enforcement": "active", "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH", "refs/heads/release/*"], "exclude": []}}, "bypass_actors": [], "rules": [{"type": "required_linear_history"}, {"type": "pull_request", "parameters": {"required_approving_review_count": 2, "required_reviewers": []}}, {"type": "required_status_checks", "parameters": {"strict_required_status_checks_policy": true, "required_status_checks": [{"context": "build", "integration_id": 99}, {"context": "review-gate", "integration_id": 15368}]}}]}'
expect "merge into the repo's ruleset" 0 "$G" --repo o/r --update-ruleset 1 --check lint
cp "$WORK/out" "$WORK/merged.json"
merged() { # merged <name> <jq test on the printed ruleset>
  if jq -e "$2" "$WORK/merged.json" >/dev/null; then PASS=$((PASS + 1)); else FAILS=$((FAILS + 1)); echo "FAIL: $1"; cat "$WORK/merged.json"; fi
}
merged "keeps the ruleset's branches" '.conditions.ref_name.include == ["~DEFAULT_BRANCH", "refs/heads/release/*"] and .name == "protect"'
merged "keeps its other rules" 'any(.rules[]; .type == "required_linear_history")'
merged "keeps its required checks" '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] == ["build", "review-gate", "lint"]'
merged "keeps a check's app" 'any(.rules[].parameters.required_status_checks[]?; .context == "build" and .integration_id == 99)'
merged "keeps pull request settings the template doesn't name" 'any(.rules[]; .type == "pull_request" and .parameters.required_reviewers == [] and .parameters.require_last_push_approval == true)'
merged "one rule of each type" '[.rules[].type] | length == (unique | length)'
merged "no read-only fields" 'has("id") | not'
expect "unreadable ruleset" 3 "$G" --repo o/r --update-ruleset 9

good_repo
fix repos/o/r/actions/permissions '{"enabled": false}'
expect "Actions off" 0 "$G" --repo o/r
good_repo
fix repos/o/r/actions/permissions '{"enabled": true, "allowed_actions": "selected", "sha_pinning_required": false}'
expect "pinning off" 1 "$G" --repo o/r --plan
expect_out "pinning fix keeps allowed actions" "-f allowed_actions=selected -F sha_pinning_required=true"

good_repo
fix_file .github/workflows/ci.yml 'on: pull_request\npermissions: write-all\njobs: {}\n'
expect "write-all permissions" 1 "$G" --repo o/r
expect_out "write-all named" "missing: .github/workflows/ci.yml sets top-level permissions, not write-all"

good_repo
page1=$(jq -cn '[range(100) | {login: "admin\(.)", permissions: {admin: true, push: true}}]')
fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=1' "$page1"
fix 'repos/o/r/collaborators?affiliation=all&per_page=100&page=2' '[{"login": "pat", "permissions": {"admin": false, "push": true}}]'
expect "writer on the second page" 1 "$G" --repo o/r
expect_out "second-page writer named" "missing: only admins can push (also: pat)"

expect "unreadable repo" 3 "$G" --repo o/other
expect "unknown argument" 3 "$G" --nope
expect "print the ruleset" 0 "$G" --print-ruleset --check build
expect_out "check added" '"context": "build"'
expect_out "gate kept" '"context": "review-gate"'

# The review gate's own tests.
if command -v node >/dev/null 2>&1; then
  expect "review gate tests" 0 node --test "$HERE/../templates/github/scripts/review-gate.test.cjs"
else
  echo "skip: review gate tests (no node)"
fi

echo
echo "$PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
