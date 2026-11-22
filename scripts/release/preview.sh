#!/usr/bin/env bash
# Report what a push of the current branch would release, without releasing
# anything: semantic-release --dry-run for the library line, then for the
# server line assuming the library version the first run would release.
# Used by the release workflow's dry run (workflow_dispatch) and by
# scripts/release/dry-run.sh.
#
# Needs the release tooling (npm ci --prefix scripts/release), a checkout
# with full history, tags and the refs/notes/semantic-release-* notes, and
# push access to the remote (semantic-release checks it even in a dry run).
# GitHub and npm plugins are left out (RELEASE_OFFLINE=1): their dry-run
# work is only credential checks.
#
# Output: one line per release line, also in $GITHUB_STEP_SUMMARY when set;
# with PREVIEW_JSON=<file>, both reports as {"library": {...}, "mcp": {...}}.
# Exit status 0 unless semantic-release itself fails.
#
# Usage: scripts/release/preview.sh
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
bin="$here/node_modules/.bin/semantic-release"
if [ ! -x "$bin" ]; then
  echo "preview: run 'npm ci --prefix scripts/release' first" >&2
  exit 1
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

run_line() { # <line> <report> [extra env...]
  local line=$1 report=$2
  shift 2
  rm -f "$report"
  (cd "$root" && env RELEASE_LINE="$line" RELEASE_OFFLINE=1 RELEASE_REPORT="$report" "$@" \
    "$bin" --dry-run --no-ci) >"$report.log" 2>&1 || {
    cat "$report.log" >&2
    echo "preview: semantic-release failed for the $line line" >&2
    exit 1
  }
  if [ -n "${PREVIEW_VERBOSE:-}" ]; then cat "$report.log" >&2; fi
}

field() { # <report> <field>; empty if missing or null
  [ -f "$1" ] || return 0
  node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const v = r[process.argv[2]]; if (v !== null && v !== undefined) process.stdout.write(String(v));' "$1" "$2"
}

lib_report="$work/library.json"
mcp_report="$work/mcp.json"
run_line library "$lib_report"
lib_next=$(field "$lib_report" release)
run_line simtest-funnel-mcp "$mcp_report" RELEASE_LIB_VERSION="$lib_next"

describe() { # <report> <name>
  local report=$1 name=$2
  if [ ! -f "$report" ]; then
    echo "$name: no release (branch not configured for this line)"
    return
  fi
  local next type last pin changed
  next=$(field "$report" release)
  type=$(field "$report" type)
  last=$(field "$report" lastRelease)
  pin=$(field "$report" pin)
  changed=$(field "$report" pinChanged)
  local suffix=""
  if [ -n "$pin" ]; then
    if [ "$changed" = true ]; then suffix=", pins simtest-funnel==$pin (moved)"; else suffix=", pins simtest-funnel==$pin"; fi
  fi
  if [ -n "$next" ]; then
    echo "$name: $next ($type after ${last:-none})$suffix"
  else
    echo "$name: no release (last ${last:-none})$suffix"
  fi
}

summary=$(
  describe "$lib_report" library
  describe "$mcp_report" simtest-funnel-mcp
)
branch=$(git -C "$root" rev-parse --abbrev-ref HEAD)
echo "Release preview for $branch at $(git -C "$root" rev-parse --short HEAD):"
echo "$summary"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### Release dry run"
    echo
    echo '```'
    echo "$summary"
    echo '```'
  } >>"$GITHUB_STEP_SUMMARY"
fi
if [ -n "${PREVIEW_JSON:-}" ]; then
  node -e 'const fs = require("fs"); const load = (f) => fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, "utf8")) : null;
    fs.writeFileSync(process.argv[3], JSON.stringify({ library: load(process.argv[1]), mcp: load(process.argv[2]) }, null, 2) + "\n");' \
    "$lib_report" "$mcp_report" "$PREVIEW_JSON"
fi
