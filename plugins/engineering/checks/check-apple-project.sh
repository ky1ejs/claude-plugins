#!/usr/bin/env bash
# Checks an iOS or macOS repo against the apple.md Project rules that a
# script can see:
#   - no committed .xcodeproj: the project is generated (XcodeGen or Tuist)
#   - the generator's spec sets the deployment target explicitly
#   - every CI job on a macOS runner pins the Xcode version it selects
#
# Usage: check-apple-project.sh [folder in the repo]   (default: the current
# folder). It checks the whole repo that folder is in, and fails outside a git
# checkout. Runs anywhere with git, grep and awk. Exits 0 when every check
# passes, 1 when any fails, 2 when it can't run.
#
# A job counts as macOS when its runs-on names macOS in any case, in a list or
# a block, or when runs-on uses an expression and the job's matrix names
# macOS. It counts as pinning Xcode when the job, or the workflow's env, runs
# xcode-select -s or --switch, or sets DEVELOPER_DIR, to a versioned path such
# as Xcode_16.2.app; runs xcodes select with a version; or uses setup-xcode
# with a numeric xcode-version. An expression such as ${{ env.XCODE }} in the
# version's place counts, since the script can't read it. Bare Xcode.app,
# latest and latest-stable don't count. Comment lines don't count.
#
# The deployment target counts when the spec, an XcodeGen file it can include
# (any tracked .yml outside .github) or a Tuist helper under Tuist/ sets
# deploymentTarget(s) or an *_DEPLOYMENT_TARGET build setting.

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
SETTING='(IPHONEOS|MACOSX|TVOS|WATCHOS|XROS)_DEPLOYMENT_TARGET'
if [ -z "$specs" ]; then
  fail "no project.yml (XcodeGen) or Project.swift (Tuist) found"
else
  while IFS= read -r spec; do
    [ -n "$spec" ] || continue
    case "$spec" in
      *.swift)
        pattern="deploymentTargets?[[:space:]]*:|$SETTING"
        others=$(tracked 'Tuist/*.swift')
        ;;
      *)
        pattern="^[[:space:]]*[\"']?(deploymentTarget|$SETTING)[\"']?[[:space:]]*:"
        others=$(tracked '*.yml' '*.yaml' | grep -v '^\.github/')
        ;;
    esac
    where=""
    if grep -Eq "$pattern" "$spec"; then
      where=$spec
    elif [ -n "$others" ]; then
      where=$(echo "$others" | tr '\n' '\0' | xargs -0 grep -El "$pattern" 2>/dev/null | head -n 1)
    fi
    if [ -n "$where" ]; then
      pass "$spec sets the deployment target (in $where)"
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
    # A versioned Xcode path, or an expression standing in for the version.
    function pins(b,   ver) {
      ver = "Xcode[-_]?([0-9]|\\$)"
      if (b ~ ("xcode-select[ \t]+(-s|--switch)[ \t]+[^ \t]*" ver)) return 1
      if (b ~ ("DEVELOPER_DIR[\"\047]?[ \t]*[:=][ \t]*[\"\047]?[^ \t]*" ver)) return 1
      if (b ~ /xcodes[ \t]+select[ \t]+[\"\047]?([0-9]|\$)/) return 1
      if (b ~ /setup-xcode/ && b ~ /xcode-version[\"\047]?[ \t]*:[ \t]*[\"\047]?([0-9]|\$)/) return 1
      return 0
    }
    function flush() {
      if (job == "") return
      lr = tolower(ro); lj = tolower(body)
      mac = (lr ~ /macos/) || (lr ~ /\$\{\{/ && lj ~ /macos/)
      sel = wfsel || pins(body)
      print job, mac ? 1 : 0, sel ? 1 : 0
    }
    /^[ \t]*#/ || /^[ \t]*$/ { next }
    {
      line = $0
      if (!injobs) {
        if (line ~ /^[\"\047]?jobs[\"\047]?:[ \t]*(#.*)?$/) { injobs = 1; next }
        if (pins(line)) wfsel = 1
        next
      }
      ind = indent(line)
      if (ind == 0) { flush(); job = ""; injobs = 0; next }
      if (jobind == 0) jobind = ind
      if (ind == jobind) {
        flush()
        job = line; sub(/^ */, "", job); sub(/:.*$/, "", job); gsub(/[\"\047]/, "", job)
        body = ""; ro = ""; inro = 0
        next
      }
      body = body "\n" line
      if (inro && ind > roind) { ro = ro " " line; next }
      inro = 0
      if (line ~ /^ *[\"\047]?runs-on[\"\047]?:/) {
        roind = ind; inro = 1
        v = line; sub(/^ *[\"\047]?runs-on[\"\047]?:/, "", v); ro = v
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
      pass "$wf: job $job pins the Xcode version"
    else
      fail "$wf: job $job runs on macOS without pinning an Xcode version"
    fi
  done <<EOF_JOBS
$(jobs_of "$wf")
EOF_JOBS
done <<EOF_WF
$workflows
EOF_WF

exit "$FAILED"
