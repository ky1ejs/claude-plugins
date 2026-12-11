#!/usr/bin/env bash
# Checks an iOS or macOS repo against the apple.md Project rules that a
# script can see:
#   - no committed .xcodeproj: the project is generated (XcodeGen or Tuist)
#   - the generator's spec sets the deployment target explicitly
#   - every CI job on a macOS runner selects an Xcode version
#
# Usage: check-apple-project.sh [folder in the repo]   (default: the current
# folder). It checks the whole repo that folder is in, and fails outside a git
# checkout. Runs anywhere with git, grep and awk. Exits 0 when every check
# passes, 1 when any fails, 2 when it can't run.
#
# A job counts as macOS when its runs-on names macOS in any case, in a list or
# a block, or when runs-on uses an expression and the job's matrix names
# macOS. It counts as selecting Xcode when the job, or the workflow's env,
# runs xcode-select -s or --switch, sets DEVELOPER_DIR, uses setup-xcode or
# runs xcodes select. Comment lines don't count.

set -u

DIR=${1:-.}
ROOT=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) \
  || { echo "check-apple-project: $DIR isn't in a git checkout" >&2; exit 2; }
cd "$ROOT" || exit 2

FAILED=0
fail() { echo "FAIL: $1"; FAILED=1; }
pass() { echo "ok: $1"; }

tracked() { git ls-files -- "$@"; }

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

# 3. Xcode selected in every job that runs on macOS.
# Prints one line per job: <job> <macos 0|1> <selects 0|1>.
jobs_of() {
  tr -d '\r' <"$1" | awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    function flush() {
      if (job == "") return
      lr = tolower(ro); lj = tolower(body)
      mac = (lr ~ /macos/) || (lr ~ /\$\{\{/ && lj ~ /macos/)
      sel = wfsel || (body ~ /xcode-select[ \t]+(-s|--switch)|DEVELOPER_DIR|setup-xcode|xcodes[ \t]+select/)
      print job, mac ? 1 : 0, sel ? 1 : 0
    }
    /^[ \t]*#/ || /^[ \t]*$/ { next }
    {
      line = $0
      if (!injobs) {
        if (line ~ /^jobs:[ \t]*$/) { injobs = 1; next }
        if (line ~ /DEVELOPER_DIR/) wfsel = 1
        next
      }
      ind = indent(line)
      if (ind == 0) { flush(); job = ""; injobs = 0; next }
      if (jobind == 0) jobind = ind
      if (ind == jobind) {
        flush()
        job = line; sub(/^ */, "", job); sub(/:.*$/, "", job)
        body = ""; ro = ""; inro = 0
        next
      }
      body = body "\n" line
      if (inro && ind > roind) { ro = ro " " line; next }
      inro = 0
      if (line ~ /^ *runs-on:/) {
        roind = ind; inro = 1
        v = line; sub(/^ *runs-on:/, "", v); ro = v
      }
    }
    END { flush() }
  '
}

workflows=$(tracked '.github/workflows/*.yml' '.github/workflows/*.yaml')
while IFS= read -r wf; do
  [ -n "$wf" ] || continue
  while read -r job mac sel; do
    [ -n "$job" ] || continue
    [ "$mac" = 1 ] || continue
    if [ "$sel" = 1 ]; then
      pass "$wf: job $job selects an Xcode version"
    else
      fail "$wf: job $job runs on macOS without selecting an Xcode version"
    fi
  done <<EOF_JOBS
$(jobs_of "$wf")
EOF_JOBS
done <<EOF_WF
$workflows
EOF_WF

exit "$FAILED"
