// semantic-release configuration of the repository's two version lines.
// RELEASE_LINE selects one (MAINTAINER.md, "Release lines"):
//
//   library             Rust crate, Python library, npm SDK, docs site: one
//                       shared version, tags v<version>, pre-releases on beta,
//                       stable releases on main, root CHANGELOG.md
//   simtest-funnel-mcp  the MCP server: its own 0.x version, tags
//                       mcp-v<version>, final versions from beta only,
//                       python/simtest-funnel-mcp/CHANGELOG.md, exact library pin
//
// A commit counts for the server line when it changes a file below one of
// SERVER_PATHS (the server, the Claude Code plugin with its skill, and the
// plugin marketplace) and for the library line when it changes any other
// file except uv.lock (scripts/release/path-filter.mjs); the scope of the commit
// message does not matter. In one workflow run the library line is released
// first, then the server line (.github/workflows/release.yml).
//
// RELEASE_OFFLINE=1 leaves out the GitHub plugin and npm publishing, for dry
// runs and the local rehearsal (scripts/release/preview.sh, dry-run.sh).
//
// The plugins are installed at exact versions from scripts/release/
// package-lock.json (`npm ci --prefix scripts/release`).

const path = require("node:path");

const PATH_FILTER = path.join(__dirname, "scripts", "release", "path-filter.mjs");
const SERVER_PATHS = ["python/simtest-funnel-mcp/", "plugins/simtest-funnel/", ".claude-plugin/"];
const SERVER_PYPROJECT = "python/simtest-funnel-mcp/pyproject.toml";
// Plugin version = pinned server version = server version, written by
// scripts/release/plugin-version.sh into the server line's release commit.
const PLUGIN_FILES = [
  "plugins/simtest-funnel/.claude-plugin/plugin.json",
  "plugins/simtest-funnel/.mcp.json",
  "plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md",
];
const SERVER_CHANGELOG = "python/simtest-funnel-mcp/CHANGELOG.md";
// Kept on top of the server changelog; release notes are inserted below it.
const SERVER_CHANGELOG_TITLE = [
  "# Changelog: simtest-funnel-mcp",
  "",
  "The MCP server's own version line (tags `mcp-v<version>`). Releases",
  "before 0.1.0 shared the library's version and are listed in the",
  "[repository changelog](../../CHANGELOG.md) (`1.0.0-beta.N`, published to",
  "PyPI as `1.0.0bN`).",
].join("\n");

const offline = process.env.RELEASE_OFFLINE === "1";

function library() {
  return {
    branches: ["main", { name: "beta", prerelease: true }],
    tagFormat: "v${version}",
    plugins: [
      // Default (angular) preset, as before the split.
      [PATH_FILTER, { line: "library", exclude: [...SERVER_PATHS, "uv.lock"] }],
      ["@semantic-release/changelog", { changelogFile: "CHANGELOG.md" }],
      [
        "@semantic-release/exec",
        {
          prepareCmd:
            "sed -i 's/^version = .*/version = \"${nextRelease.version}\"/' Cargo.toml" +
            " && bash scripts/release/python-version.sh simtest-funnel '${nextRelease.version}'" +
            " && bash scripts/release/refresh-lockfiles.sh",
          successCmd: "echo '${nextRelease.version}' > .release-version",
        },
      ],
      [
        "@semantic-release/git",
        {
          assets: [
            "Cargo.toml",
            "crates/simtest-funnel-python/pyproject.toml",
            "Cargo.lock",
            "uv.lock",
            "packages/sdk/package.json",
            "CHANGELOG.md",
          ],
          message: "chore(release): ${nextRelease.version} [skip ci]\n\n${nextRelease.notes}",
        },
      ],
      ...(offline ? [] : ["@semantic-release/github"]),
      ["@semantic-release/npm", { pkgRoot: "packages/sdk", ...(offline ? { npmPublish: false } : {}) }],
    ],
  };
}

function server() {
  return {
    // Final versions only, from beta only (no pre-release channel); on main
    // semantic-release reports that the branch is not configured and exits
    // successfully.
    branches: ["beta"],
    tagFormat: "mcp-v${version}",
    plugins: [
      [
        PATH_FILTER,
        {
          line: "simtest-funnel-mcp",
          include: SERVER_PATHS,
          preset: "conventionalcommits",
          // 0.x: a breaking change bumps the minor version. Leaving 0.x
          // takes a configuration change, never a commit message.
          releaseRules: [{ breaking: true, release: "minor" }],
          pin: {
            package: "simtest-funnel",
            libraryFile: "crates/simtest-funnel-python/pyproject.toml",
            pinFile: SERVER_PYPROJECT,
          },
        },
      ],
      [
        "@semantic-release/changelog",
        { changelogFile: SERVER_CHANGELOG, changelogTitle: SERVER_CHANGELOG_TITLE },
      ],
      [
        "@semantic-release/exec",
        {
          // pin-library.sh fails (and stops the release before the commit,
          // the tag and the GitHub Release) unless the pinned library was
          // released in this run or is on PyPI. plugin-version.sh copies the
          // version python-version.sh wrote into the plugin (PLUGIN_FILES).
          prepareCmd:
            "bash scripts/release/pin-library.sh" +
            " && bash scripts/release/python-version.sh simtest-funnel-mcp '${nextRelease.version}'" +
            " && bash scripts/release/plugin-version.sh" +
            " && bash scripts/release/refresh-lockfiles.sh",
          successCmd: "echo '${nextRelease.version}' > .release-mcp-version",
        },
      ],
      [
        "@semantic-release/git",
        {
          assets: [SERVER_PYPROJECT, SERVER_CHANGELOG, "uv.lock", ...PLUGIN_FILES],
          message:
            "chore(release): simtest-funnel-mcp ${nextRelease.version} [skip ci]\n\n${nextRelease.notes}",
        },
      ],
      ...(offline
        ? []
        : [
            [
              "@semantic-release/github",
              { releaseNameTemplate: "simtest-funnel-mcp <%= nextRelease.version %>" },
            ],
          ]),
    ],
  };
}

const lines = { library, "simtest-funnel-mcp": server };
const line = process.env.RELEASE_LINE;
if (!Object.hasOwn(lines, line ?? "")) {
  throw new Error(
    `release.config.cjs: set RELEASE_LINE to one of ${Object.keys(lines).join(", ")} (got ${JSON.stringify(line)})`,
  );
}

module.exports = lines[line]();
