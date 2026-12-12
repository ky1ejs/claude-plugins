#!/usr/bin/env bash
# Tests for the engineering plugin's optional CI checks, with stub Apple tools,
# and for the session-start pointer its hooks and Cursor rule give every session.
# Usage: plugins/engineering/tests/run.sh. Needs git and jq.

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

# Session-start pointer: hooks/session-context.sh and the files that run it.
PLUGIN="$HERE/.."
CTX="$PLUGIN/hooks/session-context.sh"
check() { # check <name> <command...>: passes when the command succeeds
  local name=$1
  shift
  if "$@" >"$WORK/out" 2>&1; then
    PASS=$((PASS + 1))
  else
    FAILS=$((FAILS + 1))
    echo "FAIL: $name"
    sed 's/^/    /' "$WORK/out"
  fi
}
ctx_json() { # ctx_json <jq filter> <script args...>
  local filter=$1
  shift
  bash "$CTX" "$@" | jq -e "$filter"
}
ctx_text() { bash "$CTX" --format text; }
named_skill_exists() {
  local p
  p=$(ctx_text | sed -nE 's/.* index at (.*SKILL\.md) and the area .*/\1/p')
  [ -f "$p" ]
}
pointer_is_short() { [ "$(ctx_text | wc -c)" -lt 1000 ]; }
pointer_names_no_vendor() { ! ctx_text | grep -Eiq 'claude|codex|cursor|copilot|openai|anthropic'; }
odd_path_escaped() { # odd_path_escaped <plugin dir> <format>
  bash "$1/hooks/session-context.sh" --format "$2" |
    jq -e --arg p "$1/skills/engineering/SKILL.md" '(.hookSpecificOutput.additionalContext // .additionalContext) | contains($p)'
}
hook_configs_run_script() {
  local f
  for f in "$PLUGIN/hooks/hooks.json" "$PLUGIN/com.github.copilot/hooks/hooks.json"; do
    jq -e '[.. | strings | select(test("hooks/session-context.sh"))] | length > 0' "$f" >/dev/null || { echo "$f"; return 1; }
  done
}
cursor_rule_matches_hook() {
  local want got
  # shellcheck disable=SC2016 # the backticks are literal Markdown
  want=$(ctx_text | sed -E 's/ index at .*SKILL\.md and the area / index (its `SKILL.md`) and the area /')
  got=$(awk 'f >= 2; /^---$/ { f++ }' "$PLUGIN/cursor/rules/engineering.mdc" | sed '/./,$!d')
  [ "$want" = "$got" ] || { printf 'want: %s\ngot:  %s\n' "$want" "$got"; return 1; }
}

check "context script is executable" test -x "$CTX"
check "SessionStart output is hook JSON naming the event" \
  ctx_json '.hookSpecificOutput.hookEventName == "SessionStart" and (.hookSpecificOutput.additionalContext | test("write or change code"))'
check "SubagentStart output names its event" \
  ctx_json '.hookSpecificOutput.hookEventName == "SubagentStart"' --event SubagentStart
check "an unknown event falls back to SessionStart" \
  ctx_json '.hookSpecificOutput.hookEventName == "SessionStart"' --event Bogus
check "copilot output has top-level additionalContext" \
  ctx_json '(.additionalContext | length) > 0 and (has("hookSpecificOutput") | not)' --format copilot
check "the pointer names the installed SKILL.md, which exists" named_skill_exists
check "the pointer stays short (it lands in every session)" pointer_is_short
check "the pointer never names an agent or vendor" pointer_names_no_vendor

# A plugin path with a space, a quote and a backslash still makes valid JSON.
ODD="$WORK/odd \"dir\\ x/engineering"
mkdir -p "$ODD/hooks" "$ODD/skills/engineering"
cp "$CTX" "$ODD/hooks/"
touch "$ODD/skills/engineering/SKILL.md"
check "odd install path is escaped" odd_path_escaped "$ODD" hook
check "odd install path is escaped for copilot" odd_path_escaped "$ODD" copilot
rm -f "$ODD/skills/engineering/SKILL.md"
check "without the skill file the pointer names the skill only" \
  grep -q "skill's index and the area" <<<"$(bash "$ODD/hooks/session-context.sh" --format text)"

check "every hook config runs the context script" hook_configs_run_script
check "session and subagent hooks for the hooks/hooks.json readers" \
  jq -e '.hooks | has("SessionStart") and has("SubagentStart")' "$PLUGIN/hooks/hooks.json"
check "sessionStart hook for the com.github.copilot reader" \
  jq -e '.version == 1 and (.hooks | has("sessionStart"))' "$PLUGIN/com.github.copilot/hooks/hooks.json"
check "Cursor manifest ships the rule and points at an empty hooks file" \
  jq -e '.rules == "./cursor/rules/" and .hooks == "./cursor/hooks.json"' "$PLUGIN/.cursor-plugin/plugin.json"
check "Cursor's hooks file runs nothing" jq -e '.version == 1 and .hooks == {}' "$PLUGIN/cursor/hooks.json"
claude_hook_cmd() { # claude_hook_cmd <event>: the configured command, run through sh as an agent runs it
  sh -c "$(jq -r --arg e "$1" '.hooks[$e][0].hooks[0].command' "$PLUGIN/hooks/hooks.json")"
}
copilot_hook_cmd() {
  bash -c "$(jq -r '.hooks.sessionStart[0].bash' "$PLUGIN/com.github.copilot/hooks/hooks.json")"
}
claude_hook_prints() { # claude_hook_prints <event>
  CLAUDE_PLUGIN_ROOT="$PLUGIN" claude_hook_cmd "$1" | jq -e --arg e "$1" '.hookSpecificOutput.hookEventName == $e' >/dev/null
}
claude_hook_quiet_without_root() {
  [ -z "$(CLAUDE_PLUGIN_ROOT='' claude_hook_cmd "$1")" ]
}
copilot_hook_prints() {
  PLUGIN_ROOT="$PLUGIN" copilot_hook_cmd | jq -e '.additionalContext | length > 0' >/dev/null
}
copilot_hook_empty_without_root() {
  [ "$(PLUGIN_ROOT='' copilot_hook_cmd)" = "{}" ]
}
for ev in SessionStart SubagentStart; do
  check "configured $ev command prints its context" claude_hook_prints "$ev"
  check "configured $ev command does nothing without a plugin root" claude_hook_quiet_without_root "$ev"
done
check "configured copilot command prints its context" copilot_hook_prints
check "configured copilot command answers {} without a plugin root" copilot_hook_empty_without_root
check "Cursor rule always applies" grep -qx 'alwaysApply: true' "$PLUGIN/cursor/rules/engineering.mdc"
check "Cursor rule says what the hook says" cursor_rule_matches_hook
check "skill description triggers on writing or changing code" \
  grep -Eq '^description:.*writing or changing code' "$PLUGIN/skills/engineering/SKILL.md"

echo
echo "$PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
