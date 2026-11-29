#!/usr/bin/env bash
# Create the base of the MCP server's version line: the tag mcp-v0.0.0 and
# its semantic-release note, so that the first server release is 0.1.0
# (MAINTAINER.md, "Bootstrap of the server line"). Run once, by a
# maintainer, before the first push of the split release configuration.
#
# semantic-release finds a line's previous release only through a tag of
# the line's tagFormat together with the git note
# refs/notes/semantic-release-<tag> that records its channels; for the
# server line (one release branch, beta, no channel) that is
# {"channels":[null]}. Nothing is published for 0.0.0.
#
# The tagged commit must carry no other tag: semantic-release 25 reads the
# notes per commit (`git log --notes=refs/notes/semantic-release*`), so two
# tags on one commit would share one channel list, and a library tag
# v1.0.0-beta.N would lose its "beta" channel. Tag commit A of the
# migration (MAINTAINER.md), which is not a release commit.
#
# Usage: scripts/release/bootstrap-mcp-line.sh <commit> [--push <remote>]
#   <commit>         the commit to tag (commit A, the first commit with the
#                    split release configuration)
#   --push <remote>  also push the tag and the note to <remote> (this
#                    uploads the commit, but moves no branch)
#
# Idempotent: re-running it with the same commit changes nothing; it refuses
# to move an existing tag to a different commit.
set -euo pipefail

tag=mcp-v0.0.0
note_ref=refs/notes/semantic-release-$tag
note='{"channels":[null]}'

if [ $# -ne 1 ] && { [ $# -ne 3 ] || [ "$2" != --push ]; }; then
  echo "usage: $0 <commit> [--push <remote>]" >&2
  exit 2
fi
commit=$(git rev-parse --verify "$1^{commit}")
remote=${3:-}

others=$(git tag --points-at "$commit" | grep -vx "$tag" || true)
if [ -n "$others" ]; then
  echo "bootstrap-mcp-line: $commit already carries the tag(s) $(echo "$others" | paste -sd ' ' -);" \
    "semantic-release would give $tag their channels. Tag another commit (commit A)." >&2
  exit 1
fi
if ! git cat-file -e "$commit:release.config.cjs" 2>/dev/null; then
  echo "bootstrap-mcp-line: $commit has no release.config.cjs; tag the first commit of the split configuration" >&2
  exit 1
fi

if existing=$(git rev-parse -q --verify "refs/tags/$tag^{commit}"); then
  if [ "$existing" != "$commit" ]; then
    echo "bootstrap-mcp-line: $tag already exists on $existing, not on $commit; not moving it" >&2
    exit 1
  fi
  echo "bootstrap-mcp-line: $tag already on $commit"
else
  git tag "$tag" "$commit"
  echo "bootstrap-mcp-line: created tag $tag on $commit"
fi
if [ "$(git notes --ref "$note_ref" show "$tag" 2>/dev/null || true)" = "$note" ]; then
  echo "bootstrap-mcp-line: note $note_ref already $note"
else
  git notes --ref "$note_ref" add -f -m "$note" "$tag"
  echo "bootstrap-mcp-line: note $note_ref = $(git notes --ref "$note_ref" show "$tag")"
fi

if [ -n "$remote" ]; then
  git push "$remote" "refs/tags/$tag" "$note_ref"
  git ls-remote "$remote" "refs/tags/$tag" "$note_ref"
else
  echo "bootstrap-mcp-line: not pushed; to push: git push <remote> refs/tags/$tag $note_ref"
fi
