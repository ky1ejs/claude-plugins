#!/usr/bin/env bash
# Fails when a change needs a version bump it didn't get:
#   - a plugin's files changed, but its version (plugin.json) didn't
#   - a catalog's own fields changed (anything outside its plugins list), but
#     its metadata.version didn't, for each catalog that has one
#
# scripts/validate.sh checks that the bumped version matches across every
# manifest and catalog entry.
#
# Usage: check-versions.sh [base-ref]. Compares base-ref (default HEAD~1) with HEAD.
# Needs jq.

set -u
BASE=${1:-HEAD~1}
CATALOGS=".claude-plugin/marketplace.json .agents/plugins/marketplace.json .cursor-plugin/marketplace.json"
ERRORS=()

echo "Comparing $BASE to HEAD"
CHANGED=$(git diff --name-only "$BASE" HEAD)
if [ -z "$CHANGED" ]; then
  echo "No files changed."
  exit 0
fi
printf 'Changed files:\n%s\n\n' "$CHANGED"

at_base() { git show "$BASE:$1" 2>/dev/null; }

plugin_version() {
  # The root manifest, or the Claude Code one for plugins from before it existed.
  jq -r '.version // empty' 2>/dev/null
}

echo "Checking catalogs..."
for catalog in $CATALOGS; do
  printf '%s\n' "$CHANGED" | grep -qx "$catalog" || continue
  [ -f "$catalog" ] || continue
  old=$(at_base "$catalog")
  if [ -z "$old" ]; then
    echo "  $catalog is new."
    continue
  fi
  old_meta=$(printf '%s' "$old" | jq -S 'del(.plugins) | del(.metadata.version)')
  new_meta=$(jq -S 'del(.plugins) | del(.metadata.version)' "$catalog")
  if [ "$old_meta" = "$new_meta" ]; then
    echo "  $catalog: only plugin entries changed."
    continue
  fi
  has_version=$(jq -r '.metadata.version // empty' "$catalog")
  if [ -z "$has_version" ]; then
    echo "  $catalog changed and has no metadata.version to bump."
    continue
  fi
  old_version=$(printf '%s' "$old" | jq -r '.metadata.version // empty')
  if [ "$old_version" = "$has_version" ]; then
    ERRORS+=("$catalog changed outside its plugins list but metadata.version is still $has_version")
  else
    echo "  $catalog: metadata.version ${old_version:-none} -> $has_version"
  fi
done

echo
echo "Checking plugins..."
for plugin in $(printf '%s\n' "$CHANGED" | grep '^plugins/' | cut -d/ -f2 | sort -u); do
  dir=plugins/$plugin
  if [ ! -d "$dir" ]; then
    echo "  $plugin was removed."
    continue
  fi
  new_version=$(plugin_version < "$dir/plugin.json")
  old_version=$(at_base "$dir/plugin.json" | plugin_version)
  [ -n "$old_version" ] || old_version=$(at_base "$dir/.claude-plugin/plugin.json" | plugin_version)
  if [ -z "$old_version" ]; then
    echo "  $plugin is new ($new_version)."
  elif [ "$old_version" = "$new_version" ]; then
    ERRORS+=("Plugin '$plugin' changed but its version is still $new_version")
  else
    echo "  $plugin: $old_version -> $new_version"
  fi
done

echo
if [ ${#ERRORS[@]} -gt 0 ]; then
  echo "FAILED:"
  printf '  - %s\n' "${ERRORS[@]}"
  exit 1
fi
echo "PASSED"
