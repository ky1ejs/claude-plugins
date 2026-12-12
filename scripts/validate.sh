#!/usr/bin/env bash
# Checks that every plugin's manifests and catalog entries agree.
#
#   - every JSON file parses
#   - each plugin has README.md, plugin.json (with $schema and name),
#     .claude-plugin/plugin.json and skills/<skill>/SKILL.md with name and
#     description
#   - name and version match across a plugin's manifests and its entry in each
#     catalog, and every plugin is in every catalog
#   - mcp.json has $schema and mcpServers
#   - files a manifest points at exist
#   - concise's skill ruleset matches its output style's body
#
# Usage: scripts/validate.sh. Needs jq.

set -u
cd "$(dirname "$0")/.." || exit 1
command -v jq >/dev/null 2>&1 || { echo "validate: jq is not installed" >&2; exit 1; }

ERRORS=0
err() { echo "error: $1"; ERRORS=$((ERRORS + 1)); }

SCHEMA="https://agent-plugins.org/schemas/1.0.0/plugin.schema.json"
MCP_SCHEMA="https://agent-plugins.org/schemas/1.0.0/mcp.schema.json"
CLAUDE_CATALOG=.claude-plugin/marketplace.json
CODEX_CATALOG=.agents/plugins/marketplace.json
CURSOR_CATALOG=.cursor-plugin/marketplace.json

while IFS= read -r f; do
  jq empty "$f" 2>/dev/null || err "$f isn't valid JSON"
done <<EOF_JSON
$(git ls-files --cached --others --exclude-standard '*.json')
EOF_JSON
[ "$ERRORS" = 0 ] || { echo "$ERRORS errors"; exit 1; }

for catalog in "$CLAUDE_CATALOG" "$CODEX_CATALOG" "$CURSOR_CATALOG"; do
  [ -f "$catalog" ] || err "$catalog is missing"
done

cursor_root=$(jq -r '.metadata.pluginRoot // "."' "$CURSOR_CATALOG")

for dir in plugins/*/; do
  dir=${dir%/}
  plugin=${dir#plugins/}
  [ "$plugin" = _template ] && continue

  [ -f "$dir/README.md" ] || [ -f "README.md" ] || err "$plugin has no README.md"

  root="$dir/plugin.json"
  claude="$dir/.claude-plugin/plugin.json"
  cursor="$dir/.cursor-plugin/plugin.json"
  if [ ! -f "$root" ]; then err "$plugin has no plugin.json"; continue; fi
  if [ ! -f "$claude" ]; then err "$plugin has no .claude-plugin/plugin.json"; continue; fi

  [ "$(jq -r '."$schema" // ""' "$root")" = "$SCHEMA" ] || err "$root needs \"\$schema\": \"$SCHEMA\""
  name=$(jq -r '.name // ""' "$root")
  version=$(jq -r '.version // ""' "$root")
  [ "$name" = "$plugin" ] || err "$root name is '$name', expected '$plugin'"
  printf '%s' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+' || err "$root has no semver version"

  check_manifest() {
    local file=$1
    [ "$(jq -r '.name // ""' "$file")" = "$name" ] || err "$file name differs from plugin.json"
    [ "$(jq -r '.version // ""' "$file")" = "$version" ] || err "$file version $(jq -r '.version' "$file") differs from plugin.json $version"
  }
  check_manifest "$claude"
  [ -f "$cursor" ] && check_manifest "$cursor"

  # Paths a manifest points at.
  for file in "$claude" ${cursor:+"$cursor"}; do
    [ -f "$file" ] || continue
    while IFS= read -r ref; do
      [ -n "$ref" ] || continue
      [ -e "$dir/$ref" ] || err "$file points at $ref, which doesn't exist"
    done <<EOF_REFS
$(jq -r '[.outputStyles, .mcpServers, .commands, .agents, .hooks, .skills, .rules] | flatten | map(select(type == "string")) | .[]' "$file")
EOF_REFS
  done

  # Skills.
  skill_count=0
  for skill in "$dir"/skills/*/SKILL.md; do
    [ -f "$skill" ] || continue
    skill_count=$((skill_count + 1))
    front=$(awk 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { exit } infront { print }' "$skill")
    printf '%s\n' "$front" | grep -Eq '^name:[[:space:]]*[^[:space:]]' || err "$skill has no name"
    printf '%s\n' "$front" | grep -Eq '^description:[[:space:]]*[^[:space:]]' || err "$skill has no description"
    skill_name=$(printf '%s\n' "$front" | sed -nE 's/^name:[[:space:]]*"?([^"]*)"?[[:space:]]*$/\1/p')
    expected=$(basename "$(dirname "$skill")")
    [ "$skill_name" = "$expected" ] || err "$skill name '$skill_name' differs from its folder '$expected'"
  done
  [ "$skill_count" -gt 0 ] || err "$plugin has no skills/<skill>/SKILL.md"

  if [ -f "$dir/mcp.json" ]; then
    [ "$(jq -r '."$schema" // ""' "$dir/mcp.json")" = "$MCP_SCHEMA" ] || err "$dir/mcp.json needs \"\$schema\": \"$MCP_SCHEMA\""
    jq -e '.mcpServers | type == "object"' "$dir/mcp.json" >/dev/null || err "$dir/mcp.json needs an mcpServers object"
  fi

  # Catalog entries.
  for catalog in "$CLAUDE_CATALOG" "$CODEX_CATALOG" "$CURSOR_CATALOG"; do
    entry=$(jq -c --arg n "$name" '[.plugins[] | select(.name == $n)]' "$catalog")
    count=$(printf '%s' "$entry" | jq 'length')
    if [ "$count" != 1 ]; then
      err "$catalog lists $plugin $count times, expected once"
      continue
    fi
    v=$(printf '%s' "$entry" | jq -r '.[0].version // ""')
    [ -z "$v" ] || [ "$v" = "$version" ] || err "$catalog has $plugin at $v, plugin.json says $version"
    src=$(printf '%s' "$entry" | jq -r '.[0].source | if type == "object" then .path else . end')
    case "$catalog" in
      "$CURSOR_CATALOG") src="$cursor_root/$src" ;;
    esac
    src=${src#./}
    [ "$src" = "$dir" ] || err "$catalog points $plugin at $src, expected $dir"
  done
done

# Every catalog entry is a plugin folder.
for catalog in "$CLAUDE_CATALOG" "$CODEX_CATALOG" "$CURSOR_CATALOG"; do
  while IFS= read -r n; do
    [ -d "plugins/$n" ] || err "$catalog lists $n, which has no plugins/$n folder"
  done <<EOF_NAMES
$(jq -r '.plugins[].name' "$catalog")
EOF_NAMES
done

# concise: the skill's ruleset is the output style's body.
style=plugins/concise/claude/output-styles/concise.md
rules=plugins/concise/skills/concise/rules.md
if [ -f "$style" ] && [ -f "$rules" ]; then
  body=$(awk 'NR == 1 && $0 == "---" { infront = 1; next } infront && $0 == "---" { infront = 0; started = 1; next } !infront { print }' "$style" | sed '/./,$!d')
  if [ "$body" != "$(sed '/./,$!d' "$rules")" ]; then
    err "$rules differs from the body of $style. Change both together."
  fi
fi

if [ "$ERRORS" -gt 0 ]; then
  echo "$ERRORS errors"
  exit 1
fi
echo "All plugins and catalogs agree."
