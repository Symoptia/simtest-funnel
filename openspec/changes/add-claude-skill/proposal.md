# Proposal

## Why

The MCP server gives an agent the tools for a funnel comparison, but not
the judgement around them. Agents can answer "is this signal close enough
to the reference?" only if they choose tolerances on purpose. They need to
know that there is no time tolerance unless they give one, that date-time
axes count in seconds, and that a single failed verdict tells them little
until they look at where the signal left the tube, by how much and in which
direction. They also need to try several tolerance sets, plot only when a
picture helps, and turn a comparison into a CI test. Today all of that
lives in a long README and in tool descriptions that say *what* each
argument does, not *when* to use it.

Installation is a second obstacle. A user has to register the server by
hand in each client, and nothing tells an agent how to work with it. The
owner wants local agents to use the server on local and CI result files
first and on public URLs second. That needs one install that gives an
agent both the tools and the workflow.

## What Changes

- **Agent skill** `funnel-signal-comparison` (Agent Skills format,
  portable frontmatter only) kept in this repository. Its `SKILL.md` covers
  the workflow and judgement: describe first, choose tolerances deliberately
  (absolute, range-relative or local-relative; time tolerance explicit;
  seconds on date-time axes), compare with several labelled tolerance sets
  in one call, read the violation summary and draw conclusions, plot only
  when useful, handle real-world files (`header_line`, `pairs`), zoom with
  `x_range`, use URLs only when the server allows them, and produce a pytest
  snippet for CI. It also lists what not to do. Reference files are loaded
  only when needed (tolerance strategies, reading results, CI tests, setup,
  a worked example). The skill points to the tool descriptions for exact
  semantics and does not copy them.
- **Consistency checks in CI**: every tool call example in the skill is
  validated against the server's live tool schemas, every start-up option
  it names must exist, and the skill and plugin layouts are validated.
- **Scenario evaluation**: a small suite of scenario prompts on bundled
  data with checkable expected behaviour. The cheap deterministic part
  (argument and tool-order graders) runs on demand with a real agent and a
  cost ceiling; it is not part of ordinary CI.
- **Claude Code plugin** `simtest-funnel` bundling the skill and the MCP
  server configuration (`uvx` with an exact server version, network access
  off, optional allow-listed hosts and output directory as user settings).
  It is published through a plugin marketplace `symoptia` in this
  repository. The server's final versions are released from `beta` only,
  so the marketplace is used from `beta` (`Symoptia/simtest-funnel#beta`)
  until a stable release exists on `main`.
- **Release mechanics**: the plugin belongs to the server's own version
  line (`simtest-funnel-mcp`, tags `mcp-v<version>`). Plugin version =
  pinned server version = server release version. The server line's
  release commit writes all three, so a tag never shows a plugin that
  points elsewhere, and no extra commit or push follows a release. After
  the PyPI upload the workflow checks that the pinned version installs and
  starts from PyPI.
- **Later, separately shippable steps** (planned in design.md, specified
  in their own changes): a Claude Desktop extension (`.mcpb`), the skill as
  an uploadable zip for claude.ai, an entry in the official MCP registry,
  and the shared `.agents/skills` layout for other agent frameworks.

Out of scope: changes to the server's tools or arguments; plotting
packaging (owner decision: matplotlib stays in the default install, so all
three tools are always available); the MCP server's own version line
(change `split-mcp-versioning`, implemented: `simtest-funnel-mcp 0.1.0` is
on PyPI); the later client steps listed above.

## Capabilities

### New Capabilities

- `funnel-agent-skill`: the agent skill for funnel comparisons: what it
  teaches, its structure and format limits, how it stays consistent with
  the server, and how its behaviour is evaluated.
- `claude-code-plugin`: the Claude Code plugin and its marketplace: the
  bundled server configuration, distribution channels, updates and
  release coupling with the server package.

### Modified Capabilities

<!-- none: the server's behaviour does not change -->

## Impact

- New files: `.claude-plugin/marketplace.json`, `plugins/simtest-funnel/`
  (plugin manifest, `.mcp.json`, the skill, the evaluation suite), a
  consistency test module, and documentation in the MCP server README and
  root README.
- `release.config.cjs` (server line): `prepareCmd` also runs
  `scripts/release/plugin-version.sh`, which copies the server version from
  `python/simtest-funnel-mcp/pyproject.toml` into the plugin manifest, the
  `.mcp.json` pin and the skill's `metadata.version`; those files join the
  line's `git` assets. `.claude-plugin/` joins the server line's paths.
  `release.yml`: `publish-pypi-mcp` ends with a check that the pinned
  version starts from PyPI. `scripts/release/dry-run.sh` and the node
  tests cover the new release-commit contents.
- CI: one more job (plugin and skill validation with `claude plugin
  validate --strict` and the agentskills.io validator); the consistency
  tests run in the existing Python job. The scenario evaluation is a
  manually triggered workflow that needs an API key secret.
