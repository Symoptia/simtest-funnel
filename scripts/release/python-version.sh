#!/usr/bin/env bash
# Write a release version, in its PEP 440 form, into one Python package's
# pyproject.toml (called from the prepareCmd of release.config.cjs).
#
#   simtest-funnel      crates/simtest-funnel-python/pyproject.toml  (library line)
#   simtest-funnel-mcp  python/simtest-funnel-mcp/pyproject.toml     (server line)
#
# hatchling writes the server's metadata version as spelled in
# pyproject.toml, so writing the PEP 440 form keeps the metadata,
# `simtest-funnel-mcp --version` and the MCP serverInfo.version in the form
# pip, uv and PyPI show. The library release does not touch the server: the
# server's library pin is moved by the server line (pin-library.sh).
#
# Usage: scripts/release/python-version.sh <simtest-funnel|simtest-funnel-mcp> <semver>
set -euo pipefail

if [ $# -ne 2 ]; then
  echo "usage: $0 <simtest-funnel|simtest-funnel-mcp> <semver version, e.g. 1.0.0-beta.21>" >&2
  exit 2
fi
here=$(dirname "$0")
case $1 in
  simtest-funnel) file=crates/simtest-funnel-python/pyproject.toml ;;
  simtest-funnel-mcp) file=python/simtest-funnel-mcp/pyproject.toml ;;
  *) echo "python-version: unknown package '$1'" >&2; exit 2 ;;
esac
pep440=$(bash "$here/pep440.sh" "$2")

cd "$here/../.."
sed -i "s/^version = .*/version = \"$pep440\"/" "$file"
echo "$1: $pep440 (from $2) in $file"
