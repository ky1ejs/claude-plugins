#!/usr/bin/env bash
# Tests for the engineering plugin's optional CI checks, with stub Apple tools.
# Usage: plugins/engineering/tests/run.sh. Needs git.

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

echo
echo "$PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
