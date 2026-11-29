# simtest-funnel plugin for Claude Code

One install gives Claude Code the
[simtest-funnel MCP server](../../python/simtest-funnel-mcp/README.md)
(funnel, or tolerance-tube, comparison of signals in CSV files: describe,
compare, plot) and the `funnel-signal-comparison` skill, which teaches the
agent to choose tolerances on purpose, read where and by how much a signal
leaves the tube, plot only when it helps and turn a comparison into a
pytest regression test.

## Install

Requires [uv](https://docs.astral.sh/uv/) on `PATH` (the plugin starts the
server with `uvx`). In Claude Code:

```text
/plugin marketplace add Symoptia/simtest-funnel#beta
/plugin install simtest-funnel@symoptia
```

or from a shell:

```bash
claude plugin marketplace add Symoptia/simtest-funnel#beta
claude plugin install simtest-funnel@symoptia
```

The server's releases are made on the `beta` branch, so add the marketplace
with `#beta` until a stable release exists on `main`. Run `/reload-plugins`
or start a new session, then check `/mcp` (server `simtest-funnel`) and ask
something like "Is run.csv within 1 % of reference.csv?".

## Settings

Both are optional; set them under `/plugin` (the plugin's options), with
`claude plugin configure simtest-funnel@symoptia`, or at install time with
`--config KEY=VALUE`.

| Option | Default | Effect |
| --- | --- | --- |
| `allow_hosts` | empty: network access off | Comma-separated host names whose https URLs the server may read (`SIMTEST_FUNNEL_MCP_ALLOW_HOSTS`) |
| `output_dir` | empty: none | A directory outside the project where plot files may be written (`SIMTEST_FUNNEL_MCP_OUTPUT_DIR`) |

## Versions and updates

The plugin version is the version of `simtest-funnel-mcp` it starts
(`uvx --from simtest-funnel-mcp==<version>`); both change together with
each server release. Auto-update is off for third-party marketplaces: turn
it on under `/plugin` > Marketplaces > `symoptia`, or update by hand with
`/plugin marketplace update symoptia` (in a session) or, in a shell,
`claude plugin marketplace update symoptia` followed by
`claude plugin update simtest-funnel@symoptia`; then restart the session.

Registering the server yourself (`claude mcp add`, other clients) remains
possible; see the [server README](../../python/simtest-funnel-mcp/README.md#registering-the-server).
