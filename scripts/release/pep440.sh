#!/usr/bin/env bash
# Print the PEP 440 form of a SemVer release version.
#
#   1.2.3 | 1.2.3-alpha.N | 1.2.3-beta.N | 1.2.3-rc.N  ->  1.2.3, 1.2.3aN, 1.2.3bN, 1.2.3rcN
#
# semantic-release computes SemVer versions (1.0.0-beta.21), which
# Cargo.toml and package.json keep; Python packaging normalises them to
# PEP 440 (1.0.0b21), the form pip, uv and PyPI show. A version that is
# already in PEP 440 form is printed unchanged.
#
# Usage: scripts/release/pep440.sh <version>
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: $0 <semver version, e.g. 1.0.0-beta.21>" >&2
  exit 2
fi
pep440=$(printf '%s\n' "$1" | sed -E 's/^([0-9]+\.[0-9]+\.[0-9]+)(-(alpha|beta|rc)\.([0-9]+))?$/\1\3\4/; s/alpha/a/; s/beta/b/')
if ! printf '%s\n' "$pep440" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+((a|b|rc)[0-9]+)?$'; then
  echo "pep440: cannot convert '$1' to PEP 440" >&2
  exit 1
fi
printf '%s\n' "$pep440"
