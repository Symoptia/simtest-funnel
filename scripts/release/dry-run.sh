#!/usr/bin/env bash
# Rehearse both release lines end to end without touching GitHub, npm,
# crates.io or PyPI (MAINTAINER.md, "Release rehearsal").
#
# The script clones this repository into a temporary directory with a local
# bare repository as `origin` (tags included; the semantic-release notes are
# taken from the repository or, where missing, recreated: channel "beta"
# for v*-beta.* tags, no channel otherwise), and a file:// stand-in for the
# PyPI JSON API that knows every library version tagged so far. It then
# pushes scenario commits to `beta` one at a time and, for each push:
#
#   1. runs scripts/release/preview.sh (semantic-release --dry-run of both
#      lines) and records what it predicts;
#   2. performs the release run the workflow would do, against the local
#      remote, with GitHub and npm publishing left out (RELEASE_OFFLINE=1):
#      the library line, then the server line with LIB_RELEASED_VERSION set
#      to the library version just released (the prepareCmds, the lockfile
#      guard, the pin guard, the release commits, tags and notes are real);
#   3. "uploads" a released library version to the PyPI stand-in unless the
#      scenario simulates a failed wheel build;
#   4. checks the prediction against the outcome and the expected versions,
#      pins, tags and the files each release commit touched (a server release
#      commit also carries the Claude Code plugin's version and server pin,
#      scripts/release/plugin-version.sh).
#
# Modes:
#   (default)          start from HEAD of this checkout; if no mcp-v* tag is
#                      reachable, bootstrap the server line on HEAD first
#   --migration <base> start from <base> (e.g. origin/beta) without the split
#                      tooling: bootstrap mcp-v0.0.0 on <base> with
#                      bootstrap-mcp-line.sh, then replay the commits
#                      `merge-base(<base>, HEAD)..HEAD` (commit A, then B) one
#                      push at a time with `git cherry-pick -X theirs` (the
#                      same conflict resolution as `git rebase -X theirs
#                      <base>`), expecting no release from A and server 0.1.0
#                      from B; then the common scenarios
#   --together         with --migration: push all replayed commits in one
#                      push (as the coordinator will) instead of one by one
#   --keep             keep the temporary directory (printed at the end)
#
# Needs: git, node + npm, bash, curl, python3, cargo and uv (the same uv as
# the workflow, see release.yml) on PATH; network access for `npm ci` and
# for `uv lock` / `cargo update` unless their caches are warm.
#
# Usage: scripts/release/dry-run.sh [--migration <base> [--together]] [--keep]
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
migration_base=""
together=""
keep=""
while [ $# -gt 0 ]; do
  case $1 in
    --migration) migration_base=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    --together) together=1; shift ;;
    *) echo "usage: $0 [--migration <base> [--together]] [--keep]" >&2; exit 2 ;;
  esac
done

tmp=$(mktemp -d "${TMPDIR:-/tmp}/release-dry-run.XXXXXX")
if [ -z "$keep" ]; then trap 'rm -rf "$tmp"' EXIT; fi
bare="$tmp/origin.git"
work="$tmp/work"
mcpwork="$tmp/work-mcp"
pypi="$tmp/pypi"
logs="$tmp/logs"
mkdir -p "$pypi" "$logs"
rows=()
failures=0

log() { printf '\033[1m[dry-run]\033[0m %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
check() { # <condition description> <command...>
  local what=$1
  shift
  if "$@"; then return 0; fi
  log "CHECK FAILED: $what"
  failures=$((failures + 1))
  return 1
}

# Run a command with no CI environment, so semantic-release (env-ci) takes
# the branch from the local clone even when this script runs in GitHub
# Actions.
scrub() {
  env -u CI -u GITHUB_ACTIONS -u GITHUB_REF -u GITHUB_REF_NAME -u GITHUB_HEAD_REF \
    -u GITHUB_BASE_REF -u GITHUB_EVENT_NAME -u GITHUB_EVENT_PATH -u GITHUB_SHA \
    -u GITHUB_REPOSITORY -u GITHUB_RUN_ID -u GITHUB_STEP_SUMMARY -u GITHUB_OUTPUT \
    SIMTEST_PYPI_JSON_URL="file://$pypi" "$@"
}

g() { git -C "$work" "$@"; }

pep440() { bash "$here/pep440.sh" "$1"; }

publish_lib() { # <semver or pep440>: make the version "installable" on the stand-in
  local v
  v=$(pep440 "$1")
  mkdir -p "$pypi/simtest-funnel/$v"
  printf '{"info":{"version":"%s"},"urls":[{"filename":"simtest_funnel-%s.tar.gz"}]}\n' \
    "$v" "$v" >"$pypi/simtest-funnel/$v/json"
}

file_at() { g show "$1:$2"; }
lib_version_at() { file_at "$1" crates/simtest-funnel-python/pyproject.toml | sed -n 's/^version = "\(.*\)"$/\1/p' | head -n 1; }
mcp_version_at() { file_at "$1" python/simtest-funnel-mcp/pyproject.toml | sed -n 's/^version = "\(.*\)"$/\1/p' | head -n 1; }
pin_at() { file_at "$1" python/simtest-funnel-mcp/pyproject.toml | grep -o '"simtest-funnel==[^"]*"' | sed 's/"simtest-funnel==\(.*\)"/\1/'; }
# The Claude Code plugin at a commit: "<plugin.json version>/<.mcp.json pin>/<skill metadata.version>"
# (all three equal the server version from the first server release that runs plugin-version.sh).
plugin_at() {
  local v p s
  v=$(file_at "$1" plugins/simtest-funnel/.claude-plugin/plugin.json | sed -n 's/^  "version": "\(.*\)",$/\1/p')
  p=$(file_at "$1" plugins/simtest-funnel/.mcp.json | grep -o '"simtest-funnel-mcp==[^"]*"' | sed 's/"simtest-funnel-mcp==\(.*\)"/\1/')
  s=$(file_at "$1" plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md | sed -n '1,/^---$/s/^  version: "\(.*\)"$/\1/p')
  echo "$v/$p/$s"
}
remote_tags() { git --git-dir="$bare" tag -l "$1" | sort; }
last_mcp() { git --git-dir="$bare" tag -l 'mcp-v*' --sort=-v:refname | head -n 1 | sed 's/^mcp-v//'; }

bump() { # <x.y.z> <patch|minor>  (0.x: a breaking change is already a minor)
  local IFS=.
  # shellcheck disable=SC2086
  set -- $1 "$2"
  case $4 in
    patch) echo "$1.$2.$(($3 + 1))" ;;
    minor) echo "$1.$(($2 + 1)).0" ;;
    *) die "bump: $4" ;;
  esac
}

lib_next_expected() { # <last lib semver>: exact only for x.0.0-beta.N (every bump -> beta.N+1)
  if [[ $1 =~ ^([0-9]+)\.0\.0-beta\.([0-9]+)$ ]]; then
    echo "${BASH_REMATCH[1]}.0.0-beta.$((BASH_REMATCH[2] + 1))"
  fi
}

ensure_tooling() {
  if [ ! -x "$work/scripts/release/node_modules/.bin/semantic-release" ]; then
    log "npm ci (release tooling)"
    npm ci --prefix "$work/scripts/release" --no-audit --no-fund --loglevel=error >"$logs/npm-ci.log" 2>&1 \
      || { cat "$logs/npm-ci.log" >&2; die "npm ci failed"; }
  fi
}

sr() { # <dir> <line> [VAR=value...]: real (non-dry) offline release of one line
  local dir=$1 line=$2
  shift 2
  (cd "$dir" && scrub RELEASE_LINE="$line" RELEASE_OFFLINE=1 "$@" \
    "$dir/scripts/release/node_modules/.bin/semantic-release" --no-ci)
}

# The server step runs in its own clone, detached at the commit the library
# step left on the remote, like release-mcp's fresh checkout in release.yml.
mcp_checkout() { # <sha>
  if [ ! -d "$mcpwork" ]; then
    git clone -q "file://$bare" "$mcpwork"
    git -C "$mcpwork" config user.email dry-run@example.invalid
    git -C "$mcpwork" config user.name "release dry run"
    git -C "$mcpwork" config commit.gpgsign false
    git -C "$mcpwork" config tag.gpgsign false
  fi
  git -C "$mcpwork" fetch -q origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*' '+refs/notes/*:refs/notes/*'
  git -C "$mcpwork" checkout -q --detach "$1"
  git -C "$mcpwork" reset -q --hard
  git -C "$mcpwork" clean -fdq
  ln -sfn "$work/scripts/release/node_modules" "$mcpwork/scripts/release/node_modules"
}

preview() { # <name>: dry run of both lines -> $logs/<name>.preview.json
  (cd "$work" && scrub PREVIEW_JSON="$logs/$1.preview.json" bash scripts/release/preview.sh) \
    >"$logs/$1.preview.txt" 2>&1 || { cat "$logs/$1.preview.txt" >&2; die "$1: preview failed"; }
  sed 's/^/    /' "$logs/$1.preview.txt" >&2
}

pjson() { # <file> <js expression on r>
  node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
    const v = (function () { return eval(process.argv[2]); })();
    if (v !== null && v !== undefined) process.stdout.write(String(v));' "$1" "$2"
}

contains() { grep -qF -- "$2" <<<"$1"; } # <text> <fixed string>

changelog_lists() { # <changelog text> <version>: header first, then an entry for the version
  head -n 1 <<<"$1" | grep -qx "# Changelog: simtest-funnel-mcp" &&
    grep -Eq "^##? \[?${2//./\\.}\]?[ (]" <<<"$1"
}

files_of() { g diff-tree --no-commit-id --name-only -r "$1"; }

# --------------------------------------------------------------------------
# One push and its release run.
#   scenario <name> <lib: release|none> <mcp: none|patch|minor|refused> <upload: yes|no>
# The commits of the scenario are made (locally) before calling it.
# --------------------------------------------------------------------------
scenario() {
  local name=$1 want_lib=$2 want_mcp=$3 upload=$4
  local before_head lib_before lib_last mcp_last pin_before plugin_before
  log "scenario: $name"
  local id
  id=$(printf "%s" "$name" | tr -c "A-Za-z0-9._-" "_")
  g push -q origin HEAD:beta
  before_head=$(g rev-parse HEAD)
  lib_before=$(lib_version_at HEAD)
  pin_before=$(pin_at HEAD)
  plugin_before=$(plugin_at HEAD)
  lib_last=$(git --git-dir="$bare" tag -l 'v*' --merged beta --sort=-v:refname | head -n 1 | sed 's/^v//')
  mcp_last=$(last_mcp)
  local commits
  commits=$(g log --format=%s "${ROW_FROM:-HEAD~1}..HEAD" | tac | paste -sd ';' -)
  ROW_FROM=""

  preview "$id"
  local p_lib p_mcp p_pin p_mcp_configured
  p_lib=$(pjson "$logs/$id.preview.json" 'r.library && r.library.release')
  p_mcp=$(pjson "$logs/$id.preview.json" 'r.mcp && r.mcp.release')
  p_pin=$(pjson "$logs/$id.preview.json" 'r.mcp && r.mcp.pin')
  p_mcp_configured=$(pjson "$logs/$id.preview.json" 'r.mcp ? "yes" : "no"')

  # The release run: library line, then server line.
  rm -f "$work/.release-version"
  sr "$work" library >"$logs/$id.library.log" 2>&1 || { cat "$logs/$id.library.log" >&2; die "$name: library release failed"; }
  local lib_v="" mcp_v="" mcp_rc=0
  [ -f "$work/.release-version" ] && lib_v=$(cat "$work/.release-version")
  local lib_head
  lib_head=$(g rev-parse HEAD)
  mcp_checkout "$lib_head"
  sr "$mcpwork" simtest-funnel-mcp LIB_RELEASED_VERSION="$lib_v" >"$logs/$id.mcp.log" 2>&1 || mcp_rc=$?
  [ -f "$mcpwork/.release-mcp-version" ] && mcp_v=$(cat "$mcpwork/.release-mcp-version")
  if [ -n "$lib_v" ] && [ "$upload" = yes ]; then publish_lib "$lib_v"; fi
  # Like the workflow's fresh checkouts: drop what the runs left in the work
  # tree (.release-*version, packages/sdk/package.json written by the npm
  # plugin after the release commit).
  g fetch -q origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*' '+refs/notes/*:refs/notes/*'
  g reset -q --hard origin/beta
  g clean -fdq

  # Expected versions.
  local e_lib="" e_mcp="" e_pin=""
  if [ "$want_lib" = release ]; then e_lib=$(lib_next_expected "$lib_last"); fi
  case $want_mcp in
    patch | minor) e_mcp=$(bump "${mcp_last:-0.0.0}" "$want_mcp") ;;
  esac
  if [ -n "$lib_v" ]; then e_pin=$(pep440 "$lib_v"); else e_pin=$(pep440 "$lib_before"); fi

  local ok=1
  # Library line.
  if [ "$want_lib" = release ]; then
    check "$name: library released" test -n "$lib_v" || ok=0
    if [ -n "$e_lib" ]; then check "$name: library version $e_lib (got ${lib_v:-none})" test "$lib_v" = "$e_lib" || ok=0; fi
    check "$name: library prediction ${p_lib:-none} = outcome ${lib_v:-none}" test "$p_lib" = "$lib_v" || ok=0
    if [ -n "$lib_v" ]; then
      check "$name: tag v$lib_v on the remote" test "$(remote_tags "v$lib_v")" = "v$lib_v" || ok=0
      local f bad=""
      for f in $(files_of "v$lib_v"); do
        case $f in
          python/simtest-funnel-mcp/* | plugins/simtest-funnel/*) bad="$bad $f" ;;
        esac
      done
      check "$name: library release commit touches no server file ($bad)" test -z "$bad" || ok=0
      check "$name: server version and pin unchanged by the library release" \
        test "$(mcp_version_at "v$lib_v")/$(pin_at "v$lib_v")" = "$(mcp_version_at "$before_head")/$pin_before" || ok=0
      check "$name: plugin unchanged by the library release" test "$(plugin_at "v$lib_v")" = "$plugin_before" || ok=0
      check "$name: library pyproject carries $(pep440 "$lib_v")" test "$(lib_version_at "v$lib_v")" = "$(pep440 "$lib_v")" || ok=0
    fi
  else
    check "$name: no library release (got ${lib_v:-none})" test -z "$lib_v" || ok=0
    check "$name: library prediction none (got ${p_lib:-none})" test -z "$p_lib" || ok=0
  fi

  # Server line.
  case $want_mcp in
    none)
      check "$name: no server release (got ${mcp_v:-none}, exit $mcp_rc)" test -z "$mcp_v" -a "$mcp_rc" = 0 || ok=0
      check "$name: server prediction none (got ${p_mcp:-none})" test -z "$p_mcp" || ok=0
      check "$name: plugin unchanged without a server release" test "$(plugin_at HEAD)" = "$plugin_before" || ok=0
      ;;
    refused)
      check "$name: server step failed" test "$mcp_rc" != 0 || ok=0
      check "$name: failure names simtest-funnel $e_pin" grep -q "simtest-funnel $e_pin is neither released in this run" "$logs/$id.mcp.log" || ok=0
      check "$name: no new mcp-v tag" test "$(last_mcp)" = "$mcp_last" || ok=0
      check "$name: remote beta not moved by the server step" test "$(git --git-dir="$bare" rev-parse beta)" = "$lib_head" || ok=0
      mcp_v="REFUSED"
      ;;
    patch | minor)
      check "$name: server released $e_mcp (got ${mcp_v:-none}, exit $mcp_rc)" test "$mcp_v" = "$e_mcp" -a "$mcp_rc" = 0 || ok=0
      check "$name: server prediction ${p_mcp:-none} = $e_mcp" test "$p_mcp" = "$e_mcp" || ok=0
      check "$name: predicted pin ${p_pin:-none} = $e_pin" test "$p_pin" = "$e_pin" || ok=0
      if [ -n "$mcp_v" ] && [ "$mcp_rc" = 0 ]; then
        local t="mcp-v$mcp_v"
        check "$name: tag $t on the remote" test "$(remote_tags "$t")" = "$t" || ok=0
        check "$name: server pyproject version $mcp_v" test "$(mcp_version_at "$t")" = "$mcp_v" || ok=0
        check "$name: pin simtest-funnel==$e_pin (got $(pin_at "$t"))" test "$(pin_at "$t")" = "$e_pin" || ok=0
        local files
        files=$(files_of "$t" | sort | paste -sd ' ' -)
        # From the first commit that has the Claude Code plugin on, the
        # release commit also carries its three version lines.
        local want_files="python/simtest-funnel-mcp/CHANGELOG.md python/simtest-funnel-mcp/pyproject.toml uv.lock"
        local has_plugin=""
        if g cat-file -e "$t~1:plugins/simtest-funnel/.mcp.json" 2>/dev/null; then
          has_plugin=1
          want_files="plugins/simtest-funnel/.claude-plugin/plugin.json plugins/simtest-funnel/.mcp.json plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md $want_files"
        fi
        check "$name: server release commit touches only its assets ($files)" test "$files" = "$want_files" || ok=0
        if [ -n "$has_plugin" ]; then
          check "$name: plugin version, server pin and skill metadata.version $mcp_v (got $(plugin_at "$t"))" \
            test "$(plugin_at "$t")" = "$mcp_v/$mcp_v/$mcp_v" || ok=0
          local plugindiff
          plugindiff=$(g diff -U0 "$t~1" "$t" -- plugins/ | grep -Ev '^(\+\+\+|---) ' | grep -Ec '^[-+]' || true)
          check "$name: release commit changes one line per plugin file ($plugindiff lines)" test "$plugindiff" = 6 || ok=0
        fi
        local lockdiff
        lockdiff=$(g diff -U0 "$t~1" "$t" -- uv.lock | grep -E '^[-+]' | grep -Ev '^(\+\+\+|---) ' | paste -sd ' ' -)
        check "$name: uv.lock changes only the server's version line ($lockdiff)" \
          test "$lockdiff" = "-version = \"$(mcp_version_at "$t~1")\" +version = \"$mcp_v\"" || ok=0
        check "$name: server changelog keeps its header and lists $mcp_v" \
          changelog_lists "$(file_at "$t" python/simtest-funnel-mcp/CHANGELOG.md)" "$mcp_v" || ok=0
        if [ "$e_pin" != "$(pep440 "$pin_before")" ]; then
          check "$name: release notes name the new pin" \
            contains "$(g log -1 --format=%B "$t")" "Pins simtest-funnel $e_pin" || ok=0
        fi
      fi
      ;;
  esac
  if [ "$p_mcp_configured" != yes ]; then check "$name: server line configured on beta" false || ok=0; fi

  local result=pass
  [ "$ok" = 1 ] || result=FAIL
  local shown_pin="-"
  if [ -n "$mcp_v" ] && [ "$mcp_v" != REFUSED ]; then shown_pin=$(pin_at "mcp-v$mcp_v"); fi
  local upload_note=""
  if [ -n "$lib_v" ] && [ "$upload" = no ]; then upload_note=" (upload fails)"; fi
  rows+=("| $name | ${commits//|/\\|} | ${p_lib:-none} | ${lib_v:-none}$upload_note | ${p_mcp:-none} | ${mcp_v:-none} | $shown_pin | $result |")
  log "  -> library ${lib_v:-none}, server ${mcp_v:-none}: $result"
}

# Release what the starting commit has not released yet, unchecked. The
# rehearsal can start on a commit whose own release run is still going (a
# push to beta starts this workflow and the release together); without this
# the first scenario would also release those commits and miss its expected
# version.
settle() {
  local v="" rc=0
  log "settle: release what the starting commit has pending"
  # A commit only beta points at: the server step runs detached and takes
  # its branch name from the remote branches at that commit.
  g commit -q --allow-empty -m "ci(release): rehearsal start"
  g push -q origin HEAD:beta
  rm -f "$work/.release-version"
  sr "$work" library >"$logs/settle.library.log" 2>&1 || { cat "$logs/settle.library.log" >&2; die "settle: library release failed"; }
  [ -f "$work/.release-version" ] && v=$(cat "$work/.release-version")
  if [ -n "$v" ]; then publish_lib "$v"; fi
  mcp_checkout "$(g rev-parse HEAD)"
  rm -f "$mcpwork/.release-mcp-version"
  sr "$mcpwork" simtest-funnel-mcp LIB_RELEASED_VERSION="$v" >"$logs/settle.mcp.log" 2>&1 || rc=$?
  [ "$rc" = 0 ] || { cat "$logs/settle.mcp.log" >&2; die "settle: server release failed"; }
  g fetch -q origin '+refs/heads/*:refs/remotes/origin/*' '+refs/tags/*:refs/tags/*' '+refs/notes/*:refs/notes/*'
  g reset -q --hard origin/beta
  g clean -fdq
  log "  -> library ${v:-none}, server $(last_mcp)"
}

touch_line() { # <file> <text>: append a line (creating the file)
  mkdir -p "$(dirname "$work/$1")"
  printf '%s\n' "$2" >>"$work/$1"
}

commit() { # <message> <file...>
  local msg=$1
  shift
  local f
  for f in "$@"; do touch_line "$f" "<!-- dry-run: $msg -->"; done
  g add -A
  g commit -q -m "$msg"
}

rust_comment() { # <message>: change a comment in the Rust core (library file)
  printf '\n// dry-run: %s\n' "$1" >>"$work/crates/simtest-funnel-core/src/lib.rs"
  g add -A
  g commit -q -m "$1"
}

# --------------------------------------------------------------------------
# Set up the clone, the bare remote, the notes and the PyPI stand-in.
# --------------------------------------------------------------------------
head_rev=$(git -C "$repo" rev-parse HEAD)
if [ -n "$migration_base" ]; then
  start=$(git -C "$repo" rev-parse --verify "$migration_base^{commit}")
  fork=$(git -C "$repo" merge-base "$start" "$head_rev")
  mapfile -t replay < <(git -C "$repo" rev-list --reverse "$fork..$head_rev")
  [ "${#replay[@]}" -ge 2 ] || die "--migration: expected commit A and commit B in $fork..HEAD, found ${#replay[@]}"
else
  start=$head_rev
  replay=()
fi
log "temporary directory: $tmp"
git init -q --bare "$bare"
# The library configuration needs `main` on the remote as well.
main_rev=$(git -C "$repo" rev-parse -q --verify 'origin/main^{commit}' || git -C "$repo" rev-parse -q --verify 'main^{commit}' || echo "$start")
git -C "$repo" push -q "$bare" "$start:refs/heads/beta" "$main_rev:refs/heads/main" \
  "$head_rev:refs/heads/dry-run-source"
# Only the release tags reachable from the start (a tag of a later release
# elsewhere would collide with the versions the scenarios release), with
# their notes where the repository has them.
mapfile -t start_tags < <(git -C "$repo" tag -l 'v*' 'mcp-v*' --merged "$start")
if [ "${#start_tags[@]}" -gt 0 ]; then
  git -C "$repo" push -q "$bare" "${start_tags[@]/#/refs/tags/}"
fi
for tag in "${start_tags[@]}"; do
  ref="refs/notes/semantic-release-$tag"
  if git -C "$repo" rev-parse -q --verify "$ref" >/dev/null; then
    git -C "$repo" push -q "$bare" "$ref:$ref"
  fi
done
while read -r tag; do
  [ -n "$tag" ] || continue
  ref="refs/notes/semantic-release-$tag"
  git --git-dir="$bare" rev-parse -q --verify "$ref" >/dev/null && continue
  case $tag in
    v*-beta.*) note='{"channels":["beta"]}' ;;
    *) note='{"channels":[null]}' ;;
  esac
  git --git-dir="$bare" notes --ref "$ref" add -f -m "$note" "$tag"
done < <(git --git-dir="$bare" tag -l 'v*' 'mcp-v*')
git --git-dir="$bare" symbolic-ref HEAD refs/heads/beta
git clone -q "file://$bare" "$work" # a URL: the notes generator parses repositoryUrl
g config user.email dry-run@example.invalid
g config user.name "release dry run"
g config commit.gpgsign false
g config tag.gpgsign false
g fetch -q origin '+refs/notes/*:refs/notes/*'
for t in $(git --git-dir="$bare" tag -l 'v*'); do publish_lib "${t#v}"; done

# --------------------------------------------------------------------------
# Migration: commit A, bootstrap on A, push A, then commit B.
# --------------------------------------------------------------------------
bootstrap() { # <script> <commit>: tag + note on <commit>, pushed (no branch moves)
  local script=$1 at=$2
  log "bootstrap: mcp-v0.0.0 on $(g rev-parse --short "$at") with bootstrap-mcp-line.sh"
  (cd "$work" && bash "$script" "$at" --push origin) >"$logs/bootstrap.log" 2>&1 \
    || { cat "$logs/bootstrap.log" >&2; die "bootstrap failed"; }
  (cd "$work" && bash "$script" "$at") >>"$logs/bootstrap.log" 2>&1 \
    || { cat "$logs/bootstrap.log" >&2; die "bootstrap is not idempotent"; }
  if (cd "$work" && bash "$script" "$at~1") >>"$logs/bootstrap.log" 2>&1; then
    check "bootstrap refuses to move the tag" false || true
  fi
  check "bootstrap: tag and note on the remote" test "$(git --git-dir="$bare" for-each-ref --format='%(refname)' \
    'refs/tags/mcp-v0.0.0' 'refs/notes/semantic-release-mcp-v0.0.0' | wc -l)" = 2 || true
  check "bootstrap: note content" test "$(git --git-dir="$bare" notes --ref semantic-release-mcp-v0.0.0 show mcp-v0.0.0)" \
    = '{"channels":[null]}' || true
  check "bootstrap: remote beta not moved" test "$(git --git-dir="$bare" rev-parse beta)" = "$(g rev-parse origin/beta)" || true
}

if [ -n "$migration_base" ]; then
  boot="$tmp/bootstrap-mcp-line.sh"
  git -C "$repo" show "$head_rev:scripts/release/bootstrap-mcp-line.sh" >"$boot"
  n=0
  for c in "${replay[@]}"; do
    n=$((n + 1))
    subject=$(git -C "$repo" log -1 --format=%s "$c")
    if [ "$n" = 1 ] && [ -n "$(g tag --points-at HEAD)" ]; then
      # The base is a library release commit with a v-tag: refused.
      if (cd "$work" && bash "$boot" HEAD) >"$logs/bootstrap-refused.log" 2>&1; then
        check "bootstrap refuses a commit that carries a library tag" false || true
      fi
    fi
    g cherry-pick -X theirs "$c" >"$logs/cherry-pick-$n.log" 2>&1 || { cat "$logs/cherry-pick-$n.log" >&2; die "cherry-pick of $subject failed"; }
    (cd "$work" && scrub uv lock --check) >"$logs/uv-lock-check-$n.log" 2>&1 \
      || { cat "$logs/uv-lock-check-$n.log" >&2; die "uv lock --check fails after replaying $subject"; }
    ensure_tooling
    if [ "$n" = 1 ]; then bootstrap "$boot" HEAD; fi
    if [ "$n" -lt "${#replay[@]}" ] && [ -n "$together" ]; then
      continue
    elif [ "$n" -lt "${#replay[@]}" ]; then
      scenario "migration: commit $n ($subject)" none none yes
    else
      label="migration: commit $n ($subject)"
      if [ -n "$together" ]; then ROW_FROM="HEAD~$n" label="migration: commits 1-$n in one push"; fi
      scenario "$label" none minor yes
      check "first server release is 0.1.0" test "$(last_mcp)" = 0.1.0 || true
    fi
  done
else
  ensure_tooling
  if [ -z "$(g tag -l 'mcp-v*' --merged HEAD)" ]; then
    log "no mcp-v tag reachable: bootstrapping the server line on a new commit"
    g commit -q --allow-empty -m "ci(release): rehearsal base"
    bootstrap scripts/release/bootstrap-mcp-line.sh HEAD
    g push -q origin HEAD:beta
  fi
  settle
fi

# --------------------------------------------------------------------------
# Common scenarios.
# --------------------------------------------------------------------------
rust_comment "fix(core): library-only change"
scenario "library-only fix" release patch yes

commit "fix(mcp): server-only change" python/simtest-funnel-mcp/README.md
scenario "server-only fix" none patch yes

commit "feat: change touching both lines" crates/simtest-funnel-python/README.md python/simtest-funnel-mcp/README.md
scenario "feat touching both" release minor yes

commit "fix(skill): skill-only change" plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md
scenario "skill-only fix" none patch yes

commit "fix(plugin): marketplace-only change" .claude-plugin/marketplace.json
scenario "marketplace-only fix" none patch yes

printf '\n' >>"$work/uv.lock"
g commit -q -am "fix(deps): lockfile-only change"
scenario "uv.lock-only fix" none none yes

# Undo the lockfile edit inside the next (non-releasing) commit, so that the
# lockfile guard of later releases sees a lockfile `uv lock` keeps.
g checkout -q HEAD~1 -- uv.lock
commit "chore: housekeeping in both lines" Makefile python/simtest-funnel-mcp/README.md
scenario "chore touching both" none none yes

commit "feat(mcp)!: breaking server change" python/simtest-funnel-mcp/README.md
scenario "breaking server feat (0.x)" none minor yes

rust_comment "fix(core): library release whose wheels fail"
scenario "library fix, upload fails" release patch no
missing=$(pep440 "$(lib_version_at HEAD)")

commit "fix(mcp): server fix while the pinned library is missing" python/simtest-funnel-mcp/README.md
scenario "server fix, pin not on PyPI" none refused yes

log "recovery: simtest-funnel $missing uploaded (re-run of the failed jobs), then the release run re-run"
publish_lib "$missing"
ROW_FROM=HEAD
scenario "re-run after the library upload" none patch yes

log "scenario: server line on main"
g push -q -f origin HEAD:main
g checkout -q -B main origin/main
rm -f "$logs/main.mcp.json"
(cd "$work" && scrub RELEASE_LINE=simtest-funnel-mcp RELEASE_OFFLINE=1 RELEASE_REPORT="$logs/main.mcp.json" \
  "$work/scripts/release/node_modules/.bin/semantic-release" --dry-run --no-ci) >"$logs/main.mcp.log" 2>&1 \
  || { cat "$logs/main.mcp.log" >&2; die "server dry run on main failed"; }
main_ok=pass
check "main: server line not configured (no report)" test ! -f "$logs/main.mcp.json" || main_ok=FAIL
check "main: semantic-release says so" grep -q "configured to only publish from beta" "$logs/main.mcp.log" || main_ok=FAIL
rows+=("| server line on main | (beta merged into main) | - | - | not configured | none | - | $main_ok |")

# --------------------------------------------------------------------------
table=$(
  echo "| scenario | commits pushed | predicted library | released library | predicted server | released server | pin | result |"
  echo "| --- | --- | --- | --- | --- | --- | --- | --- |"
  printf '%s\n' "${rows[@]}"
)
echo
echo "$table"
echo
echo "tags on the rehearsal remote: $(git --git-dir="$bare" tag -l 'mcp-v*' --sort=v:refname | paste -sd ' ' -)"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  { echo "### Release rehearsal"; echo; echo "$table"; } >>"$GITHUB_STEP_SUMMARY"
fi
if [ -n "$keep" ]; then log "kept: $tmp (logs in $logs)"; fi
if [ "$failures" -gt 0 ]; then
  log "$failures check(s) failed; logs: $logs (re-run with --keep to inspect)"
  exit 1
fi
log "all checks passed"
