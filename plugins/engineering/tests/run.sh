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

# check-actions-pinned.sh
K="$CHECKS/check-actions-pinned.sh"
SHA=0123456789abcdef0123456789abcdef01234567

new_repo "$R"
mkdir -p "$R/.github/workflows"
printf 'jobs:\n  a:\n    steps:\n      - uses: actions/checkout@%s # v4\n      - uses: "actions/cache@%s"\n      - uses: ./local-action\n      - uses: docker://alpine:3\n' "$SHA" "$SHA" >"$R/.github/workflows/ci.yml"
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

new_repo "$R"
echo readme >"$R/README.md"
commit_all "$R"
expect "no workflows" 0 "$K" "$R"

echo
echo "$PASS passed, $FAILS failed"
[ "$FAILS" = 0 ]
