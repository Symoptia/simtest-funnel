#!/usr/bin/env bash
# Pin the MCP server to the library version on the release branch and
# refuse to release a server whose pin cannot be installed (called first in
# the server line's prepareCmd, release.config.cjs).
#
# The library version V is the `version` of
# crates/simtest-funnel-python/pyproject.toml in the checkout: the library
# line writes it on every library release, so it is the latest library
# release on this branch, including one made earlier in the same workflow
# run. V is accepted when
#   - it equals LIB_RELEASED_VERSION (the library version released earlier in
#     this run; the workflow uploads the library before the server), or
#   - PyPI's JSON API lists files for simtest-funnel V.
# Otherwise the script fails without changing anything, which stops
# semantic-release in `prepare`, before the release commit, the tag and the
# GitHub Release. On success it writes `simtest-funnel==V` into
# python/simtest-funnel-mcp/pyproject.toml.
#
# Environment:
#   LIB_RELEASED_VERSION   library version released in this run (SemVer or
#                          PEP 440), empty if none
#   SIMTEST_PYPI_JSON_URL  base of the PyPI JSON API (default
#                          https://pypi.org/pypi; the dry-run harness points
#                          it at a local file:// tree)
#
# Usage: scripts/release/pin-library.sh
set -euo pipefail

here=$(dirname "$0")
cd "$here/../.."
lib_file=crates/simtest-funnel-python/pyproject.toml
server_file=python/simtest-funnel-mcp/pyproject.toml
pypi=${SIMTEST_PYPI_JSON_URL:-https://pypi.org/pypi}

lib=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$lib_file" | head -n 1)
lib=$(bash "$here/pep440.sh" "$lib")
old=$(grep -o '"simtest-funnel==[^"]*"' "$server_file" | sed 's/"simtest-funnel==\(.*\)"/\1/')
if [ -z "$old" ]; then
  echo "pin-library: no \"simtest-funnel==...\" dependency in $server_file" >&2
  exit 1
fi

released=""
if [ -n "${LIB_RELEASED_VERSION:-}" ]; then
  released=$(bash "$here/pep440.sh" "$LIB_RELEASED_VERSION")
fi

if [ "$lib" = "$released" ]; then
  echo "pin-library: simtest-funnel $lib was released in this run (uploaded before the server)"
else
  url="$pypi/simtest-funnel/$lib/json"
  files=$(curl -fsSL --retry 3 --retry-delay 2 "$url" 2>/dev/null \
    | python3 -c 'import json, sys; print(len(json.load(sys.stdin).get("urls") or []))' 2>/dev/null \
    || echo 0)
  if [ "$files" -gt 0 ] 2>/dev/null; then
    echo "pin-library: simtest-funnel $lib is on PyPI ($files files)"
  else
    echo "pin-library: simtest-funnel $lib is neither released in this run" \
      "(LIB_RELEASED_VERSION=${LIB_RELEASED_VERSION:-<none>}) nor installable from PyPI ($url);" \
      "not releasing simtest-funnel-mcp. Publish simtest-funnel $lib first" \
      "(re-run the failed upload jobs of its release run)." >&2
    exit 1
  fi
fi

sed -i "s/\"simtest-funnel==[^\"]*\"/\"simtest-funnel==$lib\"/" "$server_file"
echo "pin-library: simtest-funnel==$lib in $server_file (was $old)"
