// Unit tests of the path-filter semantic-release plugin on a temporary git
// repository: which commits count for which line, the server's pin patch
// and its note, breaking changes in 0.x, and the dry-run report.
// Run: node --test scripts/release/   (make test-release)

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { after, before, describe, test } from "node:test";
import {
  analyzeCommits,
  generateNotes,
  inScope,
  matches,
  pep440,
  verifyConditions,
} from "./path-filter.mjs";

const SERVER = ["python/simtest-funnel-mcp/", "plugins/simtest-funnel/", ".claude-plugin/"];
const LIB = { line: "library", exclude: [...SERVER, "uv.lock"] };
const MCP = {
  line: "simtest-funnel-mcp",
  include: SERVER,
  preset: "conventionalcommits",
  releaseRules: [{ breaking: true, release: "minor" }],
  pin: {
    package: "simtest-funnel",
    libraryFile: "crates/simtest-funnel-python/pyproject.toml",
    pinFile: "python/simtest-funnel-mcp/pyproject.toml",
  },
};

const silent = { log() {}, error() {}, success() {}, warn() {} };
let repo;

function git(...args) {
  return execFileSync("git", args, { cwd: repo, encoding: "utf8" }).trim();
}

function write(file, text) {
  mkdirSync(dirname(join(repo, file)), { recursive: true });
  writeFileSync(join(repo, file), text);
}

function versions(lib, pin) {
  write("crates/simtest-funnel-python/pyproject.toml", `[project]\nversion = "${lib}"\n`);
  write(
    "python/simtest-funnel-mcp/pyproject.toml",
    `[project]\nversion = "0.1.0"\ndependencies = [\n    "simtest-funnel==${pin}",\n]\n`,
  );
}

/** Commit `files` (each gets a new line) with `message`; return the commit. */
function commit(message, files) {
  for (const f of files) {
    write(f, `${readOr(f)}${Math.random()}\n`);
  }
  git("add", "-A");
  git("commit", "-q", "-m", message);
  const hash = git("rev-parse", "HEAD");
  return { hash, message, subject: message.split("\n")[0] };
}

function readOr(f) {
  try {
    return readFileSync(join(repo, f), "utf8");
  } catch {
    return "";
  }
}

function context(commits, extra = {}) {
  return {
    cwd: repo,
    env: {},
    logger: silent,
    commits,
    options: { repositoryUrl: "https://github.com/Symoptia/simtest-funnel", dryRun: false },
    lastRelease: { version: "0.1.0", gitTag: "mcp-v0.1.0", gitHead: "HEAD~1" },
    nextRelease: { version: "0.1.1", gitTag: "mcp-v0.1.1" },
    branch: { name: "beta" },
    ...extra,
  };
}

before(() => {
  repo = mkdtempSync(join(tmpdir(), "path-filter-"));
  git("init", "-q", "-b", "beta");
  git("config", "user.email", "test@example.invalid");
  git("config", "user.name", "test");
  git("config", "commit.gpgsign", "false");
  versions("1.0.0b22", "1.0.0b22");
  write("uv.lock", "version = 1\n");
  commit("chore: initial", ["README.md"]);
});

after(() => rmSync(repo, { recursive: true, force: true }));

describe("path entries", () => {
  test("directory prefixes, exact files and everything", () => {
    assert.ok(matches("python/simtest-funnel-mcp/src/a.py", "python/simtest-funnel-mcp/"));
    assert.ok(!matches("python/simtest-funnel-mcp-x/a.py", "python/simtest-funnel-mcp/"));
    assert.ok(matches("uv.lock", "uv.lock"));
    assert.ok(!matches("uv.lock.orig", "uv.lock"));
    assert.ok(matches("anything", ""));
  });

  test("a commit counts when one file is included and not excluded", () => {
    assert.ok(inScope(["crates/a.rs", "uv.lock"], [""], LIB.exclude));
    assert.ok(!inScope(["uv.lock"], [""], LIB.exclude));
    assert.ok(!inScope(["python/simtest-funnel-mcp/a.py"], [""], LIB.exclude));
    assert.ok(inScope(["plugins/simtest-funnel/skills/x/SKILL.md"], SERVER, []));
    assert.ok(!inScope(["plugins/other/x"], SERVER, []));
    assert.ok(inScope([".claude-plugin/marketplace.json"], SERVER, []));
    assert.ok(!inScope([".claude-plugin/marketplace.json"], [""], LIB.exclude));
  });

  test("PEP 440 forms", () => {
    assert.equal(pep440("1.0.0-beta.22"), "1.0.0b22");
    assert.equal(pep440("1.0.0-alpha.1"), "1.0.0a1");
    assert.equal(pep440("1.1.0-rc.2"), "1.1.0rc2");
    assert.equal(pep440("0.3.0"), "0.3.0");
    assert.equal(pep440("1.0.0b22"), "1.0.0b22");
  });
});

describe("commit assignment", () => {
  test("server-only fix releases a server patch and no library version", async () => {
    const c = commit("fix(mcp): handle empty files", ["python/simtest-funnel-mcp/src/a.py"]);
    assert.equal(await analyzeCommits(LIB, context([c])), null);
    assert.equal(await analyzeCommits(MCP, context([c])), "patch");
  });

  test("library-only fix releases a library patch and no server version", async () => {
    const c = commit("fix(core): rounding", ["crates/simtest-funnel-core/src/lib.rs"]);
    assert.equal(await analyzeCommits(LIB, context([c])), "patch");
    assert.equal(await analyzeCommits(MCP, context([c])), null);
  });

  test("the scope does not decide: a mis-scoped commit counts by its paths", async () => {
    const c = commit("fix(mcp): actually a core fix", ["crates/simtest-funnel-core/src/lib.rs"]);
    assert.equal(await analyzeCommits(LIB, context([c])), "patch");
    assert.equal(await analyzeCommits(MCP, context([c])), null);
  });

  test("a feat touching both releases both lines", async () => {
    const c = commit("feat: new option", [
      "crates/simtest-funnel-python/src/lib.rs",
      "python/simtest-funnel-mcp/src/b.py",
    ]);
    assert.equal(await analyzeCommits(LIB, context([c])), "minor");
    assert.equal(await analyzeCommits(MCP, context([c])), "minor");
  });

  test("a uv.lock-only fix releases neither line", async () => {
    const c = commit("fix(deps): refresh the lockfile", ["uv.lock"]);
    assert.equal(await analyzeCommits(LIB, context([c])), null);
    assert.equal(await analyzeCommits(MCP, context([c])), null);
  });

  test("a skill-only fix releases the server", async () => {
    const c = commit("fix(skill): clarify tolerances", [
      "plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md",
    ]);
    assert.equal(await analyzeCommits(LIB, context([c])), null);
    assert.equal(await analyzeCommits(MCP, context([c])), "patch");
  });

  test("a marketplace fix releases the server, not the library", async () => {
    const c = commit("fix(plugin): marketplace description", [".claude-plugin/marketplace.json"]);
    assert.equal(await analyzeCommits(LIB, context([c])), null);
    assert.equal(await analyzeCommits(MCP, context([c])), "patch");
  });

  test("the server release commit releases nothing", async () => {
    const c = commit("chore(release): simtest-funnel-mcp 0.2.0 [skip ci]", [
      "python/simtest-funnel-mcp/pyproject.toml",
      "plugins/simtest-funnel/.claude-plugin/plugin.json",
      "plugins/simtest-funnel/.mcp.json",
    ]);
    assert.equal(await analyzeCommits(LIB, context([c])), null);
    assert.equal(await analyzeCommits(MCP, context([c])), null);
  });

  test("a chore touching both releases neither line", async () => {
    const c = commit("chore: tidy", ["Makefile", "python/simtest-funnel-mcp/README.md"]);
    assert.equal(await analyzeCommits(LIB, context([c])), null);
    assert.equal(await analyzeCommits(MCP, context([c])), null);
  });
});

describe("server line in 0.x", () => {
  test("feat! bumps the minor version", async () => {
    const c = commit("feat(mcp)!: rename the pairs argument", ["python/simtest-funnel-mcp/c.py"]);
    assert.equal(await analyzeCommits(MCP, context([c])), "minor");
  });

  test("a BREAKING CHANGE footer on a fix bumps the minor version", async () => {
    const c = commit("fix(mcp): drop an option\n\nBREAKING CHANGE: --old is gone", [
      "python/simtest-funnel-mcp/c.py",
    ]);
    assert.equal(await analyzeCommits(MCP, context([c])), "minor");
  });

  test("the library line keeps the default preset (no `!` handling)", async () => {
    const c = commit("fix(core)!: subtle change", ["crates/simtest-funnel-core/src/x.rs"]);
    // The angular preset does not parse `!`; the commit is not even a fix
    // for it, exactly as before the split.
    assert.equal(await analyzeCommits(LIB, context([c])), null);
  });
});

describe("library pin", () => {
  test("a pin change without server commits releases a server patch with a note", async () => {
    versions("1.0.0b23", "1.0.0b22");
    const c = commit("chore(release): 1.0.0-beta.23 [skip ci]", [
      "crates/simtest-funnel-python/README.md",
    ]);
    assert.equal(await analyzeCommits(MCP, context([c])), "patch");
    const notes = await generateNotes(MCP, context([c]));
    assert.match(notes, /### Library\n\n\* Pins simtest-funnel 1\.0\.0b23\n$/);
    versions("1.0.0b22", "1.0.0b22");
    commit("chore: restore", []);
  });

  test("a minor server release keeps its type when the pin also changes", async () => {
    versions("1.0.0b23", "1.0.0b22");
    const c = commit("feat(mcp): new tool", ["python/simtest-funnel-mcp/d.py"]);
    assert.equal(await analyzeCommits(MCP, context([c])), "minor");
    const notes = await generateNotes(MCP, context([c]));
    assert.match(notes, /new tool/);
    assert.match(notes, /Pins simtest-funnel 1\.0\.0b23/);
    versions("1.0.0b22", "1.0.0b22");
    commit("chore: restore", []);
  });

  test("notes list only the line's commits", async () => {
    const a = commit("fix(mcp): server thing", ["python/simtest-funnel-mcp/e.py"]);
    const b = commit("fix(core): library thing", ["crates/simtest-funnel-core/e.rs"]);
    const notes = await generateNotes(MCP, context([b, a]));
    assert.match(notes, /server thing/);
    assert.doesNotMatch(notes, /library thing/);
    assert.doesNotMatch(notes, /Pins/);
  });

  test("RELEASE_LIB_VERSION is honoured in dry runs only", async () => {
    const c = commit("docs(mcp): typo", ["python/simtest-funnel-mcp/README.md"]);
    const env = { RELEASE_LIB_VERSION: "1.0.0-beta.23" };
    assert.equal(await analyzeCommits(MCP, context([c], { env })), null);
    const dry = context([c], { env, options: { dryRun: true, repositoryUrl: "https://github.com/Symoptia/simtest-funnel" } });
    assert.equal(await analyzeCommits(MCP, dry), "patch");
  });
});

describe("report", () => {
  test("verifyConditions, analyzeCommits and generateNotes fill RELEASE_REPORT", async () => {
    const file = join(repo, "..", `report-${process.pid}.json`);
    const c = commit("fix(mcp): reported", ["python/simtest-funnel-mcp/f.py"]);
    const env = { RELEASE_REPORT: file, RELEASE_LIB_VERSION: "1.0.0-beta.24" };
    const ctx = context([c], { env, options: { dryRun: true, repositoryUrl: "https://github.com/Symoptia/simtest-funnel" } });
    await verifyConditions(MCP, ctx);
    assert.equal(JSON.parse(readFileSync(file, "utf8")).release, null);
    await analyzeCommits(MCP, ctx);
    await generateNotes(MCP, ctx);
    const r = JSON.parse(readFileSync(file, "utf8"));
    rmSync(file);
    assert.equal(r.line, "simtest-funnel-mcp");
    assert.equal(r.branch, "beta");
    assert.equal(r.type, "patch");
    assert.equal(r.release, "0.1.1");
    assert.equal(r.pin, "1.0.0b24");
    assert.equal(r.pinChanged, true);
    assert.deepEqual(r.commits, ["fix(mcp): reported"]);
  });
});
