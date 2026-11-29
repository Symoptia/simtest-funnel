#!/usr/bin/env bash
# Write the server version into the Claude Code plugin (called from the
# server line's prepareCmd in release.config.cjs, after python-version.sh).
#
#   plugins/simtest-funnel/.claude-plugin/plugin.json   "version": "<V>"
#   plugins/simtest-funnel/.mcp.json                    "simtest-funnel-mcp==<V>"
#   plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md
#                                                       metadata  version: "<V>"
#
# Plugin version = pinned server version = server release version
# (openspec/changes/add-claude-skill/design.md §6). The three files are git
# assets of the server line, so they land in its release commit, the commit
# the mcp-v<V> tag points to.
#
# Without an argument, V is the `version` of
# python/simtest-funnel-mcp/pyproject.toml (written there by
# python-version.sh in the same prepareCmd). V is written in its PEP 440
# form; anything that is not a release version is refused. The script fails
# unless every file carries V exactly once afterwards and the JSON files
# still parse; running it twice is a no-op.
#
# Usage: scripts/release/plugin-version.sh [VERSION]
set -euo pipefail

if [ $# -gt 1 ]; then
  echo "usage: $0 [version, default: python/simtest-funnel-mcp/pyproject.toml]" >&2
  exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../.."

server_pyproject=python/simtest-funnel-mcp/pyproject.toml
plugin_json=plugins/simtest-funnel/.claude-plugin/plugin.json
mcp_json=plugins/simtest-funnel/.mcp.json
skill_md=plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md

if [ $# -eq 1 ]; then
  raw=$1
else
  raw=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$server_pyproject" | head -n 1)
  if [ -z "$raw" ]; then
    echo "plugin-version: no version in $server_pyproject" >&2
    exit 1
  fi
fi
v=$(bash "$here/pep440.sh" "$raw")

for f in "$plugin_json" "$mcp_json" "$skill_md"; do
  [ -f "$f" ] || { echo "plugin-version: $f is missing" >&2; exit 1; }
done

# Exactly one place to change in each file, before and after.
once() { # <file> <extended regex> <what>
  local n
  n=$(grep -Ec -- "$2" "$1" || true)
  if [ "$n" != 1 ]; then
    echo "plugin-version: expected exactly one $3 in $1, found $n" >&2
    exit 1
  fi
}
once "$plugin_json" '^  "version": "[^"]*",$' '"version" line'
once "$mcp_json" '"simtest-funnel-mcp==[^"]*"' 'simtest-funnel-mcp== pin'
# metadata.version: the two-space indented `version:` line of the frontmatter.
once "$skill_md" '^  version: "[^"]*"$' 'metadata version line'

sed -i "s/^  \"version\": \"[^\"]*\",\$/  \"version\": \"$v\",/" "$plugin_json"
sed -i "s/\"simtest-funnel-mcp==[^\"]*\"/\"simtest-funnel-mcp==$v\"/" "$mcp_json"
sed -i "1,/^---\$/s/^  version: \"[^\"]*\"\$/  version: \"$v\"/" "$skill_md"

once "$plugin_json" "^  \"version\": \"${v//./\\.}\",\$" "\"version\": \"$v\""
once "$mcp_json" "\"simtest-funnel-mcp==${v//./\\.}\"" "simtest-funnel-mcp==$v"
once "$skill_md" "^  version: \"${v//./\\.}\"\$" "metadata version \"$v\""
for f in "$plugin_json" "$mcp_json"; do
  python3 -c 'import json, sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$f" \
    || { echo "plugin-version: $f is no longer valid JSON" >&2; exit 1; }
done
echo "plugin simtest-funnel: $v (from $raw) in $plugin_json, $mcp_json, $skill_md"
