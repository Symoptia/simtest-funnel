// Tests of the release shell scripts (pep440.sh, python-version.sh,
// pin-library.sh, plugin-version.sh) on a scratch copy of the two Python projects, with a
// file:// stand-in for the PyPI JSON API, and of release.config.cjs.
// Run: node --test scripts/release/   (make test-release)

import assert from "node:assert/strict";
import { execFileSync, spawnSync } from "node:child_process";
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { after, before, describe, test } from "node:test";

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "..", "..");
const LIB = "crates/simtest-funnel-python/pyproject.toml";
const MCP = "python/simtest-funnel-mcp/pyproject.toml";
const PLUGIN_JSON = "plugins/simtest-funnel/.claude-plugin/plugin.json";
const MCP_JSON = "plugins/simtest-funnel/.mcp.json";
const SKILL_MD = "plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md";
let tmp;
let pypi;

function run(script, args = [], env = {}) {
  return spawnSync("bash", [join(tmp, "scripts", "release", script), ...args], {
    encoding: "utf8",
    env: { ...process.env, LIB_RELEASED_VERSION: "", ...env },
  });
}

const read = (f) => readFileSync(join(tmp, f), "utf8");
const version = (f) => read(f).match(/^version = "([^"]*)"/m)[1];
const pin = () => read(MCP).match(/"simtest-funnel==([^"]*)"/)[1];

function setLibVersion(v) {
  writeFileSync(join(tmp, LIB), read(LIB).replace(/^version = .*/m, `version = "${v}"`));
}

function setPin(v) {
  writeFileSync(join(tmp, MCP), read(MCP).replace(/"simtest-funnel==[^"]*"/, `"simtest-funnel==${v}"`));
}

/** Publish a fake simtest-funnel version (with or without files). */
function onPypi(v, files = 1) {
  const dir = join(pypi, "simtest-funnel", v);
  mkdirSync(dir, { recursive: true });
  const urls = Array.from({ length: files }, (_, i) => ({ filename: `f${i}` }));
  writeFileSync(join(dir, "json"), JSON.stringify({ info: { version: v }, urls }));
}

before(() => {
  tmp = mkdtempSync(join(tmpdir(), "release-scripts-"));
  pypi = join(tmp, "pypi");
  mkdirSync(join(tmp, "scripts", "release"), { recursive: true });
  for (const s of ["pep440.sh", "python-version.sh", "pin-library.sh", "plugin-version.sh"]) {
    copyFileSync(join(here, s), join(tmp, "scripts", "release", s));
  }
  for (const f of [LIB, MCP, PLUGIN_JSON, MCP_JSON, SKILL_MD]) {
    mkdirSync(dirname(join(tmp, f)), { recursive: true });
    copyFileSync(join(root, f), join(tmp, f));
  }
});

after(() => rmSync(tmp, { recursive: true, force: true }));

describe("pep440.sh", () => {
  for (const [semver, expected] of [
    ["1.0.0-beta.22", "1.0.0b22"],
    ["1.0.0", "1.0.0"],
    ["1.1.0-rc.2", "1.1.0rc2"],
    ["0.1.0-alpha.1", "0.1.0a1"],
    ["1.0.0b22", "1.0.0b22"],
  ]) {
    test(`${semver} -> ${expected}`, () => {
      const r = run("pep440.sh", [semver]);
      assert.equal(r.status, 0, r.stderr);
      assert.equal(r.stdout.trim(), expected);
    });
  }

  test("refuses other forms", () => {
    for (const bad of ["1.0", "1.0.0-next.1", "v1.0.0"]) {
      assert.notEqual(run("pep440.sh", [bad]).status, 0, bad);
    }
  });
});

describe("python-version.sh", () => {
  test("library release writes only the library project", () => {
    const before = read(MCP);
    const r = run("python-version.sh", ["simtest-funnel", "1.0.0-beta.30"]);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(version(LIB), "1.0.0b30");
    assert.equal(read(MCP), before, "server project unchanged (version and pin)");
  });

  test("server release writes only the server's version", () => {
    const before = read(LIB);
    const pinBefore = pin();
    const r = run("python-version.sh", ["simtest-funnel-mcp", "0.4.2"]);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(version(MCP), "0.4.2");
    assert.equal(pin(), pinBefore, "the pin is pin-library.sh's job");
    assert.equal(read(LIB), before);
  });

  test("refuses an unknown package or version", () => {
    assert.notEqual(run("python-version.sh", ["other", "1.0.0"]).status, 0);
    assert.notEqual(run("python-version.sh", ["simtest-funnel", "1.0"]).status, 0);
  });
});

describe("pin-library.sh", () => {
  const env = () => ({ SIMTEST_PYPI_JSON_URL: `file://${pypi}` });

  test("pins a library version that is on PyPI", () => {
    setLibVersion("1.0.0b31");
    setPin("1.0.0b30");
    onPypi("1.0.0b31");
    const r = run("pin-library.sh", [], env());
    assert.equal(r.status, 0, r.stderr);
    assert.equal(pin(), "1.0.0b31");
    assert.match(r.stdout, /on PyPI/);
  });

  test("pins the library version released in the same run without asking PyPI", () => {
    setLibVersion("1.0.0b32");
    const r = run("pin-library.sh", [], { ...env(), LIB_RELEASED_VERSION: "1.0.0-beta.32" });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(pin(), "1.0.0b32");
    assert.match(r.stdout, /released in this run/);
  });

  test("refuses a library version that is neither released now nor on PyPI", () => {
    setLibVersion("1.0.0b33");
    setPin("1.0.0b32");
    const before = read(MCP);
    const r = run("pin-library.sh", [], { ...env(), LIB_RELEASED_VERSION: "1.0.0-beta.32" });
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /simtest-funnel 1\.0\.0b33 is neither released in this run/);
    assert.equal(read(MCP), before, "pyproject.toml unchanged");
  });

  test("refuses a version PyPI lists without files", () => {
    onPypi("1.0.0b33", 0);
    const r = run("pin-library.sh", [], env());
    assert.notEqual(r.status, 0);
    assert.equal(pin(), "1.0.0b32");
  });

  test("checks the real PyPI by default (skipped offline)", (t) => {
    const lib = version(LIB);
    copyFileSync(join(root, LIB), join(tmp, LIB));
    const released = version(LIB);
    const probe = spawnSync("curl", ["-fsS", "-o", "/dev/null", `https://pypi.org/pypi/simtest-funnel/${released}/json`]);
    if (probe.status !== 0) {
      setLibVersion(lib);
      t.skip("pypi.org not reachable or the checkout's library version is not published yet");
      return;
    }
    const r = run("pin-library.sh");
    assert.equal(r.status, 0, r.stderr);
    assert.equal(pin(), released);
    setLibVersion("0.0.1b1");
    const bad = run("pin-library.sh");
    assert.notEqual(bad.status, 0);
    assert.match(bad.stderr, /simtest-funnel 0\.0\.1b1/);
  });
});

describe("plugin-version.sh", () => {
  const plugin = () => JSON.parse(read(PLUGIN_JSON)).version;
  const pinned = () => JSON.parse(read(MCP_JSON)).mcpServers["simtest-funnel"].args.join(" ");
  const skill = () => read(SKILL_MD).match(/^---\n[\s\S]*?\nmetadata:\n(?:  .*\n)*?  version: "([^"]*)"\n/)[1];

  test("copies the server version from pyproject.toml into the plugin", () => {
    run("python-version.sh", ["simtest-funnel-mcp", "0.7.1"]);
    const r = run("plugin-version.sh");
    assert.equal(r.status, 0, r.stderr);
    assert.equal(plugin(), "0.7.1");
    assert.equal(pinned(), "--from simtest-funnel-mcp==0.7.1 simtest-funnel-mcp");
    assert.equal(skill(), "0.7.1");
  });

  test("a second run is a no-op", () => {
    const before = [PLUGIN_JSON, MCP_JSON, SKILL_MD].map(read);
    const r = run("plugin-version.sh");
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual([PLUGIN_JSON, MCP_JSON, SKILL_MD].map(read), before);
  });

  test("an explicit version is written in PEP 440 form; nothing else changes", () => {
    const before = read(PLUGIN_JSON);
    const r = run("plugin-version.sh", ["0.8.0-rc.1"]);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(plugin(), "0.8.0rc1");
    assert.equal(read(PLUGIN_JSON), before.replace('"version": "0.7.1"', '"version": "0.8.0rc1"'));
    assert.match(pinned(), /simtest-funnel-mcp==0\.8\.0rc1 /);
  });

  test("refuses a version that is not a release version", () => {
    const before = read(PLUGIN_JSON);
    for (const bad of ["0.8", "latest", ">=0.1"]) {
      assert.notEqual(run("plugin-version.sh", [bad]).status, 0, bad);
    }
    assert.equal(read(PLUGIN_JSON), before);
  });

  test("refuses a manifest without exactly one version line", () => {
    const good = read(MCP_JSON);
    writeFileSync(join(tmp, MCP_JSON), good.replace(/simtest-funnel-mcp==[^"]*/, "simtest-funnel-mcp"));
    const r = run("plugin-version.sh", ["0.9.0"]);
    assert.notEqual(r.status, 0);
    assert.match(r.stderr, /expected exactly one simtest-funnel-mcp== pin/);
    writeFileSync(join(tmp, MCP_JSON), good);
  });
});

describe("release.config.cjs", () => {
  function load(line, offline = false) {
    const out = execFileSync(
      process.execPath,
      ["-e", `process.stdout.write(JSON.stringify(require(${JSON.stringify(join(root, "release.config.cjs"))})))`],
      {
        env: { ...process.env, RELEASE_LINE: line, RELEASE_OFFLINE: offline ? "1" : "" },
        encoding: "utf8",
        stdio: ["ignore", "pipe", "pipe"],
      },
    );
    return JSON.parse(out);
  }
  const names = (c) => c.plugins.map((p) => (Array.isArray(p) ? p[0] : p));
  const opts = (c, name) => c.plugins.find((p) => Array.isArray(p) && p[0].endsWith(name))[1];

  test("requires RELEASE_LINE", () => {
    assert.throws(() => load("both"), /set RELEASE_LINE to one of library, simtest-funnel-mcp/);
  });

  test("library line: v tags, beta pre-releases, no server files", () => {
    const c = load("library");
    assert.equal(c.tagFormat, "v${version}");
    assert.deepEqual(c.branches, ["main", { name: "beta", prerelease: true }]);
    const filter = opts(c, "path-filter.mjs");
    assert.deepEqual(filter.exclude, [
      "python/simtest-funnel-mcp/",
      "plugins/simtest-funnel/",
      ".claude-plugin/",
      "uv.lock",
    ]);
    assert.equal(filter.preset, undefined, "default preset as before the split");
    const assets = opts(c, "/git").assets;
    assert.ok(!assets.some((a) => a.startsWith("python/simtest-funnel-mcp/") || a.startsWith("plugins/")));
    assert.doesNotMatch(opts(c, "/exec").prepareCmd, /simtest-funnel-mcp|pin-library/);
    assert.ok(names(c).includes("@semantic-release/github"));
    assert.equal(opts(c, "/npm").npmPublish, undefined);
  });

  test("server line: mcp-v tags, beta only, final versions, own changelog and release name", () => {
    const c = load("simtest-funnel-mcp");
    assert.equal(c.tagFormat, "mcp-v${version}");
    assert.deepEqual(c.branches, ["beta"]);
    const filter = opts(c, "path-filter.mjs");
    assert.deepEqual(filter.include, ["python/simtest-funnel-mcp/", "plugins/simtest-funnel/", ".claude-plugin/"]);
    assert.equal(filter.preset, "conventionalcommits");
    assert.deepEqual(filter.releaseRules, [{ breaking: true, release: "minor" }]);
    assert.equal(opts(c, "/changelog").changelogFile, "python/simtest-funnel-mcp/CHANGELOG.md");
    const changelog = readFileSync(join(root, "python/simtest-funnel-mcp/CHANGELOG.md"), "utf8");
    assert.ok(changelog.startsWith(opts(c, "/changelog").changelogTitle), "changelog header matches");
    assert.match(opts(c, "/exec").prepareCmd, /^bash scripts\/release\/pin-library\.sh && /);
    // The plugin version is copied from the server's pyproject.toml after
    // python-version.sh has written it.
    assert.match(
      opts(c, "/exec").prepareCmd,
      /python-version\.sh simtest-funnel-mcp '\$\{nextRelease\.version\}' && bash scripts\/release\/plugin-version\.sh && /,
    );
    assert.deepEqual(opts(c, "/git").assets, [
      "python/simtest-funnel-mcp/pyproject.toml",
      "python/simtest-funnel-mcp/CHANGELOG.md",
      "uv.lock",
      "plugins/simtest-funnel/.claude-plugin/plugin.json",
      "plugins/simtest-funnel/.mcp.json",
      "plugins/simtest-funnel/skills/funnel-signal-comparison/SKILL.md",
    ]);
    assert.match(opts(c, "/git").message, /^chore\(release\): simtest-funnel-mcp \$\{nextRelease\.version\} \[skip ci\]/);
    assert.equal(opts(c, "/github").releaseNameTemplate, "simtest-funnel-mcp <%= nextRelease.version %>");
    assert.ok(!names(c).includes("@semantic-release/npm"));
  });

  test("offline mode drops GitHub and npm publishing", () => {
    const lib = load("library", true);
    assert.ok(!names(lib).includes("@semantic-release/github"));
    assert.equal(opts(lib, "/npm").npmPublish, false);
    assert.ok(!names(load("simtest-funnel-mcp", true)).some((n) => n.includes("github")));
  });
});
