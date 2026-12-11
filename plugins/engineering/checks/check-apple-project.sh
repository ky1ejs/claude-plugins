#!/usr/bin/env bash
# Checks an iOS or macOS repo against the apple.md Project rules that a
# script can see:
#   - no committed .xcodeproj: the project is generated (XcodeGen or Tuist)
#   - the generator's spec sets the deployment target explicitly
#   - every CI job on a macOS runner selects an Xcode version
#
# Usage: check-apple-project.sh [repo dir]   (default: the current folder)
# Runs anywhere with git and grep. Exits 0 when every check passes, 1 when any
# fails.

set -u

DIR=${1:-.}
cd "$DIR" || { echo "check-apple-project: can't open $DIR" >&2; exit 2; }

FAILED=0
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "ok: $1"; }

tracked() { git ls-files -- "$@" 2>/dev/null; }

# 1. Generated project.
committed=$(tracked '*.xcodeproj/project.pbxproj')
if [ -n "$committed" ]; then
  fail "committed Xcode project, generate it with XcodeGen or Tuist instead: $(echo "$committed" | tr '\n' ' ')"
else
  pass "no committed .xcodeproj"
fi

# 2. Explicit deployment target in the generator's spec.
specs=$(tracked 'project.yml' '*/project.yml' 'project.yaml' '*/project.yaml' 'Project.swift' '*/Project.swift')
if [ -z "$specs" ]; then
  fail "no project.yml (XcodeGen) or Project.swift (Tuist) found"
else
  while IFS= read -r spec; do
    [ -n "$spec" ] || continue
    case "$spec" in
      *.swift) pattern='deploymentTargets?[[:space:]]*:' ;;
      *) pattern='^[[:space:]]*deploymentTarget[[:space:]]*:' ;;
    esac
    if grep -Eq "$pattern" "$spec"; then
      pass "$spec sets the deployment target"
    else
      fail "$spec doesn't set the deployment target explicitly"
    fi
  done <<EOF_SPECS
$specs
EOF_SPECS
fi

# 3. Xcode selected in every workflow that runs on macOS.
workflows=$(tracked '.github/workflows/*.yml' '.github/workflows/*.yaml')
while IFS= read -r wf; do
  [ -n "$wf" ] || continue
  grep -Eq 'runs-on:.*macos' "$wf" || continue
  if grep -Eq 'xcode-select|DEVELOPER_DIR|setup-xcode|xcodes select' "$wf"; then
    pass "$wf selects an Xcode version"
  else
    fail "$wf runs on macOS without selecting an Xcode version"
  fi
done <<EOF_WF
$workflows
EOF_WF

exit "$FAILED"
