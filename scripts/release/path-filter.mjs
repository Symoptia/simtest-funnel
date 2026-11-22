// Local semantic-release plugin: one version line per set of paths.
//
// semantic-release analyses every commit since the line's last tag; it has
// no path filter. This plugin wraps @semantic-release/commit-analyzer and
// @semantic-release/release-notes-generator and hands them only the commits
// whose changed files belong to the line (release.config.cjs):
//
//   include  path entries; a commit counts if it changes at least one file
//            that matches an include entry (default: every file) and no
//            exclude entry
//   exclude  path entries never counted for this line
//
// An entry ending in "/" matches every file below that directory, any other
// entry matches exactly that file. A commit changing files of two lines
// counts for both.
//
//   pin      (server line) { libraryFile, pinFile, package }: when the
//            library version in libraryFile differs from the exact pin
//            `<package>==<version>` in pinFile, release at least a patch and
//            add a "Pins <package> <version>" note. scripts/release/
//            pin-library.sh writes the pin in `prepare`.
//
// All other options (preset, releaseRules, parserOpts, writerOpts, ...) are
// passed on to the analyzer and the notes generator.
//
// Environment:
//   RELEASE_REPORT       path of a JSON file to write what this line would
//                        release (used by preview.sh and the dry-run
//                        harness); written in verifyConditions, so a missing
//                        file means the branch is not configured for the line
//   RELEASE_LIB_VERSION  in --dry-run mode only: the library version to
//                        assume instead of libraryFile (the library's own
//                        dry run cannot write its next version there)

import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { analyzeCommits as analyze } from "@semantic-release/commit-analyzer";
import { generateNotes as generate } from "@semantic-release/release-notes-generator";

const ORDER = [null, "patch", "minor", "major"];

/** Split our options from the ones passed on to the wrapped plugins. */
function split(pluginConfig) {
  const { include, exclude, pin, line, ...rest } = pluginConfig;
  return { own: { include: include ?? [""], exclude: exclude ?? [], pin, line }, rest };
}

/** Does `file` match a path entry ("dir/" prefix, "" everything, else exact)? */
export function matches(file, entry) {
  if (entry === "") return true;
  return entry.endsWith("/") ? file.startsWith(entry) : file === entry;
}

/** Is a commit changing `files` counted for a line with these entries? */
export function inScope(files, include, exclude) {
  return files.some(
    (f) => include.some((e) => matches(f, e)) && !exclude.some((e) => matches(f, e)),
  );
}

/** Files changed by a commit (against every parent; root commits included). */
export function changedFiles(hash, cwd) {
  const out = execFileSync(
    "git",
    ["diff-tree", "--no-commit-id", "--name-only", "-r", "-m", "--root", "-z", hash],
    { cwd, encoding: "utf8", maxBuffer: 64 * 1024 * 1024 },
  );
  return [...new Set(out.split("\0").filter(Boolean))];
}

function keep(own, context) {
  return context.commits.filter((c) =>
    inScope(changedFiles(c.hash, context.cwd), own.include, own.exclude),
  );
}

/** PEP 440 form of a SemVer or PEP 440 version (1.0.0-beta.2 -> 1.0.0b2). */
export function pep440(version) {
  const m = /^(\d+\.\d+\.\d+)(?:-(alpha|beta|rc)\.(\d+))?$/.exec(version);
  if (!m) return version;
  if (!m[2]) return m[1];
  return `${m[1]}${{ alpha: "a", beta: "b", rc: "rc" }[m[2]]}${m[3]}`;
}

/** { from, to } of the server's library pin, or null for a line without one. */
export function pinChange(pin, cwd, override) {
  if (!pin) return null;
  const lib = readFileSync(join(cwd, pin.libraryFile), "utf8").match(/^version = "([^"]*)"/m);
  if (!lib) throw new Error(`path-filter: no version line in ${pin.libraryFile}`);
  const escaped = pin.package.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const current = readFileSync(join(cwd, pin.pinFile), "utf8").match(
    new RegExp(`"${escaped}==([^"]*)"`),
  );
  if (!current) throw new Error(`path-filter: no "${pin.package}==..." in ${pin.pinFile}`);
  return { from: pep440(current[1]), to: pep440(override || lib[1]) };
}

const reports = new Map();

function report(context, fields) {
  const file = context.env?.RELEASE_REPORT ?? process.env.RELEASE_REPORT;
  if (!file) return;
  const merged = { ...(reports.get(file) ?? {}), ...fields };
  reports.set(file, merged);
  writeFileSync(file, `${JSON.stringify(merged, null, 2)}\n`);
}

function libOverride(context) {
  if (!context.options?.dryRun) return undefined;
  return (context.env?.RELEASE_LIB_VERSION ?? process.env.RELEASE_LIB_VERSION) || undefined;
}

export async function verifyConditions(pluginConfig, context) {
  const { own } = split(pluginConfig);
  reports.delete(context.env?.RELEASE_REPORT ?? process.env.RELEASE_REPORT);
  report(context, {
    line: own.line ?? null,
    branch: context.branch?.name ?? null,
    dryRun: Boolean(context.options?.dryRun),
    release: null,
  });
}

export async function analyzeCommits(pluginConfig, context) {
  const { own, rest } = split(pluginConfig);
  const commits = keep(own, context);
  context.logger.log(
    `path-filter: ${commits.length} of ${context.commits.length} commits count for this line`,
  );
  let type = await analyze(rest, { ...context, commits });
  const pin = pinChange(own.pin, context.cwd, libOverride(context));
  if (pin && pin.from !== pin.to) {
    context.logger.log(`path-filter: library pin ${pin.from} -> ${pin.to}`);
    if (ORDER.indexOf(type ?? null) < ORDER.indexOf("patch")) type = "patch";
  }
  report(context, {
    lastRelease: context.lastRelease?.version ?? null,
    type: type ?? null,
    pin: pin ? (pin.from !== pin.to ? pin.to : pin.from) : null,
    pinChanged: pin ? pin.from !== pin.to : false,
    commits: commits.map((c) => c.subject ?? c.message?.split("\n")[0]),
  });
  return type ?? null;
}

export async function generateNotes(pluginConfig, context) {
  const { own, rest } = split(pluginConfig);
  let notes = await generate(rest, { ...context, commits: keep(own, context) });
  const pin = pinChange(own.pin, context.cwd, libOverride(context));
  if (pin && pin.from !== pin.to) {
    notes = `${notes.trimEnd()}\n\n### Library\n\n* Pins ${own.pin.package} ${pin.to}\n`;
  }
  report(context, { release: context.nextRelease?.version ?? null });
  return notes;
}
