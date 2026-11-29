# Maintainer Guide

This document covers secrets management, registry setup, release procedures, and
troubleshooting for the **simtest-funnel** repository.

---

## Required GitHub Secrets

All secrets must be configured in the repository settings at
`Settings → Secrets and variables → Actions → Repository secrets`.

### Registry Summary

| Registry | URL | Secret Name | Package / Project | Notes |
|----------|-----|-------------|-------------------|-------|
| PyPI | https://pypi.org | `PYPI_API_TOKEN` | `simtest-funnel`, `simtest-funnel-mcp` | Token valid for both projects |
| crates.io | https://crates.io | `CARGO_REGISTRY_TOKEN` | `simtest-funnel-core` | API token |
| NPM | https://www.npmjs.com | `NPM_TOKEN` | `@simtest-js/funnel` | Automation token with org publish |
| Cloudflare Pages | https://dash.cloudflare.com | `CLOUDFLARE_API_TOKEN` | `simtest-funnel` | Pages Edit API token |
| Cloudflare | https://dash.cloudflare.com | `CLOUDFLARE_ACCOUNT_ID` | — | Account ID |
| GitHub | https://github.com | `GH_TOKEN` | — | PAT with `repo` + `workflow` scopes |

### PYPI_API_TOKEN

- **Purpose:** Publish the Python distributions to PyPI as `simtest-funnel`
  and `simtest-funnel-mcp` (the `publish-pypi-lib` and `publish-pypi-mcp`
  jobs of `release.yml`).
- **Source:** https://pypi.org/manage/account/token/ → create a token that
  can upload to both projects (a project-scoped token covers only one).
- **Set:**
  ```bash
  gh secret set PYPI_API_TOKEN --body "pypi-..." --repo Symoptia/simtest-funnel
  ```
- **Verify:**
  ```bash
  gh secret list --repo Symoptia/simtest-funnel | grep PYPI_API_TOKEN
  ```

### CARGO_REGISTRY_TOKEN

- **Purpose:** Publish Rust crate to crates.io as `simtest-funnel-core`.
- **Source:** https://crates.io/settings/tokens → create a token with publish scope.
- **Set:**
  ```bash
  gh secret set CARGO_REGISTRY_TOKEN --body "..." --repo Symoptia/simtest-funnel
  ```
- **Verify:**
  ```bash
  gh secret list --repo Symoptia/simtest-funnel | grep CARGO_REGISTRY_TOKEN
  ```

### NPM_TOKEN

- **Purpose:** Publish `@simtest-js/funnel` to NPM under the `@simtest-js` org.
- **Source:** https://www.npmjs.com/settings → Access Tokens → create automation token
  with publish permissions for `@simtest-js/` scope.
- **Set:**
  ```bash
  gh secret set NPM_TOKEN --body "npm_..." --repo Symoptia/simtest-funnel
  ```
- **Verify:**
  ```bash
  gh secret list --repo Symoptia/simtest-funnel | grep NPM_TOKEN
  ```

### CLOUDFLARE_API_TOKEN

- **Purpose:** Deploy documentation to Cloudflare Pages (`simtest-funnel` project).
- **Source:** https://dash.cloudflare.com/profile/api-tokens → create token with
  `Cloudflare Pages:Edit` permission.
- **Set:**
  ```bash
  gh secret set CLOUDFLARE_API_TOKEN --body "..." --repo Symoptia/simtest-funnel
  ```
- **Verify:**
  ```bash
  gh secret list --repo Symoptia/simtest-funnel | grep CLOUDFLARE_API_TOKEN
  ```

### CLOUDFLARE_ACCOUNT_ID

- **Purpose:** Identify the Cloudflare account for Pages deployment.
- **Source:** https://dash.cloudflare.com → account overview → Account ID (right sidebar).
- **Set:**
  ```bash
  gh secret set CLOUDFLARE_ACCOUNT_ID --body "..." --repo Symoptia/simtest-funnel
  ```
- **Verify:**
  ```bash
  gh secret list --repo Symoptia/simtest-funnel | grep CLOUDFLARE_ACCOUNT_ID
  ```

### GH_TOKEN

- **Purpose:** GitHub PAT used by semantic-release to create releases, push tags,
  and commit version bumps.
- **Source:** https://github.com/settings/tokens → Fine-grained or classic PAT with
  `repo` and `workflow` scopes.
- **Set:**
  ```bash
  gh secret set GH_TOKEN --body "github_pat_..." --repo Symoptia/simtest-funnel
  ```
- **Verify:**
  ```bash
  gh secret list --repo Symoptia/simtest-funnel | grep GH_TOKEN
  ```

---

## `.env` File Pattern

- `.env` is git-ignored and contains local credentials.
- `.env.example` documents the required variable names with placeholder values.
- **Never commit `.env`.**
- To sync `.env` values to GitHub Secrets:
  ```bash
  bash scripts/setup-gh-secrets.sh
  ```

---

## Secrets Verification

Run at any time to validate both local `.env` and GitHub Secrets:

```bash
make check-secrets
```

This calls `scripts/check-secrets.sh` which checks all 6 required variables.

---

## Cloudflare Pages Setup

Before the first release, create the Cloudflare Pages project:

```bash
bash scripts/cloudflare-setup.sh
```

This is idempotent — safe to run multiple times.

---

## Release Procedures

### Release lines

The repository is released as two version lines, both by semantic-release
on every push to `beta` and `main` (`.github/workflows/release.yml`,
configuration in `release.config.cjs`, selected by `RELEASE_LINE`):

| | Library line | Server line |
| --- | --- | --- |
| Packages | `simtest-funnel-core` (crates.io), `simtest-funnel` (PyPI), `@simtest-js/funnel` (npm), docs site | `simtest-funnel-mcp` (PyPI), Claude Code plugin `simtest-funnel@symoptia` (marketplace on `beta`) |
| Version | shared, `1.0.0-beta.N` on `beta` (PyPI `1.0.0bN`), stable on `main` | own `0.x`, final versions only, from `beta` only |
| Tag / note | `v<version>`, note `{"channels":["beta"]}` on `beta`, `[null]` on `main` | `mcp-v<version>`, note `{"channels":[null]}` |
| Changelog | `CHANGELOG.md` | `python/simtest-funnel-mcp/CHANGELOG.md` |
| GitHub Release | `v<version>` (pre-release on `beta`) | `simtest-funnel-mcp <version>` (becomes "Latest") |
| Release commit | `chore(release): <version> [skip ci]` | `chore(release): simtest-funnel-mcp <version> [skip ci]`, also carrying the plugin version and server pin |
| Workflow jobs | `release-lib` → `wheels-lib`, `publish-pypi-lib`, `publish-crate`, `publish-docs` (npm inside `release-lib`) | `release-mcp` → `wheels-mcp`, `publish-pypi-mcp` |

**Which line a commit releases** depends only on the files it changes
(`scripts/release/path-filter.mjs`), never on the scope: a releasing
commit (`feat`, `fix`, `perf`, breaking) counts for the server line when it
changes a file in `python/simtest-funnel-mcp/`, `plugins/simtest-funnel/`
(the skill and plugin) or `.claude-plugin/` (the marketplace), and for the
library line when it changes any other
file except `uv.lock`. A commit touching both releases both. The library
line keeps the default (angular) commit preset; the server line uses the
`conventionalcommits` preset, where `!` and `BREAKING CHANGE` bump the
minor version while the line is in `0.x` (leaving `0.x` needs a change of
`releaseRules` in `release.config.cjs`).

**Exact library pin.** Every server release pins
`simtest-funnel==<V>`, where V is the `version` of
`crates/simtest-funnel-python/pyproject.toml` on `beta` at release time
(written by `scripts/release/pin-library.sh`). When V differs from the
current pin, the server line releases at least a patch ("Pins
simtest-funnel V" in its notes), so every library release on `beta` is
followed in the same run by a server patch release. In the uv workspace
the server always runs against the library at HEAD; the pin matters only
for the published package.

**Claude Code plugin.** Plugin version = pinned server version = server
release version. The server line's `prepareCmd` runs
`scripts/release/plugin-version.sh` after `python-version.sh`; it copies the
version from `python/simtest-funnel-mcp/pyproject.toml` into
`plugins/simtest-funnel/.claude-plugin/plugin.json`, the
`simtest-funnel-mcp==<V>` pin in `plugins/simtest-funnel/.mcp.json` and the
skill's `metadata.version`. The three files are git assets of the server
line, so they change only in its release commit (the commit `mcp-v<V>`
points to); never edit them by hand (`test_mcp_skill.py` fails when they
differ from the server's version). Users add the marketplace from `beta`
(`Symoptia/simtest-funnel#beta`), because only `beta` carries server
releases. From the release commit until `publish-pypi-mcp` has uploaded V,
the plugin on `beta` pins a version PyPI does not serve yet (minutes);
`publish-pypi-mcp` ends by starting `uvx --refresh --from
simtest-funnel-mcp==V simtest-funnel-mcp --version` from PyPI and fails if
that does not print V.

**Order and guards in one run** (push to `beta`):

1. `release-lib` releases the library line (or nothing).
2. `release-mcp` checks out the commit `release-lib` left and releases the
   server line. `pin-library.sh` stops it in `prepare` (no release commit,
   no tag, no GitHub Release) unless V was released by `release-lib` in
   this run or `https://pypi.org/pypi/simtest-funnel/<V>/json` lists files.
3. `wheels-lib` / `publish-pypi-lib` build, smoke-test and upload the
   library; `wheels-mcp` smoke-tests the server wheel with exactly V (this
   run's library wheels, or V from PyPI) on Linux, macOS and Windows;
   `publish-pypi-mcp` uploads the server only after its own checks and,
   when the library released too, after `publish-pypi-lib` succeeded.

A push that releases only the server publishes nothing to npm, crates.io,
the docs site or the library's PyPI project. A push to `main` never
releases the server: after a stable library release on `main`, merge
`main` back into `beta`; the next push to `beta` then releases a server
patch that pins the stable library version.

The release tooling (semantic-release 25.0.9 and its plugins, exact
versions in `scripts/release/package-lock.json`) is installed with
`npm ci --prefix scripts/release`; update it only together with a passing
`make test-release` and `make release-dry-run` (the `conventionalcommits`
preset and the release-notes generator must be of matching majors).

### Before pushing: dry run and rehearsal

- **Dry run on GitHub** (reads the real tags, publishes nothing):

  ```bash
  gh workflow run release.yml --repo Symoptia/simtest-funnel --ref beta
  gh run watch "$(gh run list --repo Symoptia/simtest-funnel --workflow release.yml --limit 1 --json databaseId -q '.[0].databaseId')" --repo Symoptia/simtest-funnel
  ```

  The `dry-run` job prints (and shows in the run summary), for example:

  ```
  library: no release (last 1.0.0-beta.22)
  simtest-funnel-mcp: 0.1.1 (patch after 0.1.0), pins simtest-funnel==1.0.0b22
  ```

  Locally the same report comes from `bash scripts/release/preview.sh`
  (needs push access to `origin`, which semantic-release checks even in a
  dry run).
- **Rehearsal** (`make release-dry-run`, or `bash scripts/release/dry-run.sh`):
  clones the repository into a temporary directory with a local bare
  remote and a stand-in for the PyPI JSON API, pushes scenario commits to
  `beta` and performs real release runs of both lines against that remote
  (GitHub and npm publishing left out), checking predictions, versions,
  pins, tags, release commits and the PyPI guard. It runs in CI
  (`release-tooling.yml`) whenever release files change.
  `--migration origin/beta [--together]` replays this branch's commits on
  top of `origin/beta` the way the first split release does (below).

### Pushing a release

1. Ensure all tests pass: `make test && make lint`.
2. Push to `beta` (pre-release of the library, final server version):
   ```bash
   git push origin HEAD:beta
   ```
3. Monitor the release workflow:
   ```bash
   gh run list --repo Symoptia/simtest-funnel --branch beta --limit 1
   gh run watch <RUN_ID> --repo Symoptia/simtest-funnel
   ```
4. Verify the tags and releases:
   ```bash
   git ls-remote --tags origin 'v*' 'mcp-v*' | tail
   gh release list --repo Symoptia/simtest-funnel --limit 5
   ```
5. Stable library release: merge `beta` into `main`
   (`git checkout main && git merge beta && git push origin main`), then
   merge `main` back into `beta` so the server pins the stable library.

### Python wheels

`.github/workflows/python-wheels.yml` builds the Python distributions of a
release from its tag, once per released line: for the library abi3 wheels
(CPython 3.11+) for manylinux and musllinux x86-64/aarch64, macOS
x86-64/arm64 and Windows x64/arm64 plus the sdist, each smoke-tested on its
own platform (`scripts/wheel_smoke.py`); for the server its wheel and
sdist, started over stdio on Linux x86-64, macOS arm64 and Windows x64
together with exactly the library version it pins
(`wheel_smoke.py --mcp --expect-library <pin>`).

To exercise the builds without publishing, run the workflow by hand
(`gh workflow run python-wheels.yml --repo Symoptia/simtest-funnel --ref beta -f lines=mcp`
for the server against its pinned library from PyPI, `lines=library` or
`lines=both`) and download the artifacts. Pull requests that change the
packaging files run it for both lines.

### Failure states and recovery

| What failed | State | Recovery |
| --- | --- | --- |
| `release-lib` before the tag (e.g. lockfile guard) | nothing released; `release-mcp` skipped | fix on `beta` with a `fix:` commit, or re-run the job if transient |
| `wheels-lib` or `publish-pypi-lib` | library tag, GitHub Release, npm and crates.io exist, nothing (or part) on PyPI; a server released in the same run is tagged but not uploaded (`publish-pypi-mcp` waits) | transient: `gh run rerun <RUN_ID> --failed --repo Symoptia/simtest-funnel` (builds from the tags; `--skip-existing` completes a partial upload), which uploads the library and then the server. Real defect: `fix:` commit; the next run releases a new library and server version, the failed versions stay absent from PyPI |
| `release-mcp`: `pin-library.sh` "simtest-funnel V is neither released in this run nor installable from PyPI" | no server commit, tag or release; the library of this run is unaffected | publish library V first (re-run the failed jobs of the run that released it), then re-run `release-mcp` (or push again) |
| `release-mcp` other (lockfile guard, push race: "local branch is behind") | no server tag | re-run the job; a push that arrived meanwhile is released by its own run |
| `wheels-mcp` or `publish-pypi-mcp` (including its final "plugin's pinned server starts from PyPI" step) | server tag and GitHub Release exist, server not on PyPI (or not installable); the plugin on `beta` pins that version, so plugin users whose update picked it up get a server that does not start; library unaffected | transient: re-run the failed jobs. Real defect: `fix(mcp):` commit; the next server release supersedes the missing version and moves the plugin pin with it |

Nothing on PyPI ever depends on a version that is absent there: the server
is uploaded only after its pinned library.

### Bootstrap of the server line (once)

semantic-release finds the server line's previous release through a tag
`mcp-v<version>` **and** its git note
`refs/notes/semantic-release-mcp-v<version>` (`{"channels":[null]}`).
Before the first push of the split configuration, the base tag
`mcp-v0.0.0` and its note are created on **commit A**, the first commit of
the split configuration (`ci(release): ...`), so that commit B
(`feat(mcp): ...`) releases `0.1.0`. Commit A must carry no other tag:
semantic-release 25 reads the notes per commit, so a tag on a library
release commit (`v1.0.0-beta.N`) would make both tags share one channel
list and break the library line. `scripts/release/bootstrap-mcp-line.sh`
refuses such a commit.

```bash
git fetch origin
git switch <branch with commits A and B>
git rebase -X theirs origin/beta      # version lines in the server's pyproject.toml / uv.lock: keep A's 0.0.0
uv lock --check                       # lockfile consistent after the rebase
bash scripts/release/dry-run.sh --migration origin/beta --together   # expect: no library release, server 0.1.0
A=$(git rev-parse HEAD~1)             # commit A (HEAD is commit B)
bash scripts/release/bootstrap-mcp-line.sh "$A"     # local tag + note
git push origin refs/tags/mcp-v0.0.0 refs/notes/semantic-release-mcp-v0.0.0   # uploads A, moves no branch
git ls-remote origin 'refs/tags/mcp-v0.0.0' 'refs/notes/semantic-release-mcp-v0.0.0'
git push origin HEAD:beta             # releases simtest-funnel-mcp 0.1.0
```

The run releases `mcp-v0.1.0` pinning the library version then on `beta`
and no library version. Check it from PyPI:
`uvx --refresh simtest-funnel-mcp@0.1.0 --version` prints
`simtest-funnel-mcp 0.1.0 (simtest-funnel <V>)`.

Rollback (before the manual owner step below): revert A and B on `beta`,
yank `simtest-funnel-mcp 0.1.0` on PyPI (otherwise plain installs keep
choosing the final `0.1.0` over any later `1.0.0bN`), and delete the tags
`mcp-v0.0.0` and `mcp-v0.1.0`, their notes and the GitHub Release
`simtest-funnel-mcp 0.1.0`. After the yank, also undo the yanks in the web
interface.

### Manual owner step: yank the superseded server releases

> **Owner, PyPI web interface, once, only after `simtest-funnel-mcp 0.1.0`
> is installable from PyPI** (`uvx --refresh simtest-funnel-mcp@0.1.0
> --version` works). Yanking before that leaves plain installs with no
> version at all.

On https://pypi.org/manage/project/simtest-funnel-mcp/releases/, for each
of these releases choose Options → Yank, with the reason
"Superseded by the 0.x line: simtest-funnel-mcp 0.1.0 and later":

`1.0.0b12`, `1.0.0b13`, `1.0.0b14`, `1.0.0b15`, `1.0.0b16`, `1.0.0b17`,
`1.0.0b18`, `1.0.0b19`, `1.0.0b20`, `1.0.0b21`, `1.0.0b22`

(eleven releases as of 2026-11-22, the last one published by the final
pre-split library release `1.0.0-beta.22`). If another library release
happened under the old configuration before the split was pushed, yank its
`1.0.0bN` server release too; the complete list of what to yank is every
`1.0.0b*` version printed by

```bash
curl -s https://pypi.org/pypi/simtest-funnel-mcp/json | jq -r '.releases | keys[]' | sort -V
```

Yank, do not delete (deletion is irreversible and breaks exact pins; a
yanked release still installs when requested exactly, with a warning).
Do not yank any `simtest-funnel` (library) release. The server's version
numbers `1.0.0bN` stay used: a future server 1.0 pre-release must not be
`1.0.0bN` (use `1.0.0rc1` or none). Afterwards check:

```bash
uv pip compile --no-header - <<<'simtest-funnel-mcp'                       # -> 0.1.0 or later
uv pip compile --no-header --prerelease allow - <<<'simtest-funnel-mcp'    # -> 0.1.0 or later, not a 1.0.0bN
curl -s https://pypi.org/pypi/simtest-funnel-mcp/json | jq '[.releases | to_entries[] | select(.value[0].yanked) | .key]'
```

Users who ran `uvx simtest-funnel-mcp` before keep their cached
`1.0.0bN` until they run `uvx simtest-funnel-mcp@latest` once (the
server README says so).

---

## Secrets Rotation

Rotate all secrets every **90 days**. Procedure:

1. Generate new tokens from each registry's dashboard.
2. Update `.env` locally.
3. Run `bash scripts/setup-gh-secrets.sh` to sync to GitHub.
4. Verify: `make check-secrets`.
5. Trigger a beta release to confirm the new tokens work.

---

## Troubleshooting

### PyPI publish fails

- Verify token scope: it must be allowed to upload to both `simtest-funnel`
  and `simtest-funnel-mcp`.
- Check token hasn't expired: re-create at https://pypi.org/manage/account/token/.
- Ensure the package name isn't taken by another owner.

### crates.io publish fails

- Verify token has publish scope.
- Ensure `simtest-funnel-core` crate name is available (first publish claims it).
- Check `Cargo.toml` version isn't already published.

### NPM publish fails

- Verify token is an automation token (not granular) with publish scope.
- Ensure `@simtest-js` org exists and your token has permissions.
- Check the `packages/sdk/package.json` version hasn't been published yet.

### Cloudflare Pages deploy fails

- Verify `CLOUDFLARE_API_TOKEN` has `Cloudflare Pages:Edit` permission.
- Verify `CLOUDFLARE_ACCOUNT_ID` matches the account with the project.
- Run `bash scripts/cloudflare-setup.sh` to ensure the project exists.

### GitHub Release fails

- Verify `GH_TOKEN` has `repo` + `workflow` scopes.
- Check semantic-release can access the repository (token not expired).
- Ensure commit messages follow Conventional Commits format.

### CI container image not found

- The CI jobs use `ghcr.io/symoptia/simtest-funnel-devcontainer:latest`.
- If the image doesn't exist, trigger the `Build Devcontainer` workflow manually:
  ```bash
  gh workflow run build-devcontainer.yml --repo Symoptia/simtest-funnel
  ```
