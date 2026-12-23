#!/usr/bin/env node
// Build the distributable L4 plugin bundle: every skill under `skills/` plus
// every file those skills cite, and nothing else.
//
// WHICH SKILLS. Every directory under `skills/`, read from disk. The pipeline
// skill, `running-the-l4-pipeline`, is not among them and is never bundled:
// Meng ruled on 2026-09-26 that it does not ship with this plugin
// (specs/todo/PLUGIN-DISTRIBUTION-PROPOSAL.md on ci/skills-layout), and since
// 2026-09-29 it lives with the pipeline in the private legalese/l4-pipeline,
// which ships it as a plugin of its own. A skill meant to travel goes under
// `skills/`.
//
// WHY THIS IS COMPUTED RATHER THAN A LIST. The skill teaches by example: it
// names ~46 files it does not carry (`jl4/examples/canon/us/regcf/regcf.l4` alone
// is cited 20 times) and almost all of those citations are prose, not markdown
// links -- so shipping the skill alone does not produce broken links, it
// produces an agent told "see how regcf.l4 handles this" with no regcf.l4 on
// disk. A hand-maintained include list would go stale the first time someone
// cites a new example, and would go stale silently, for exactly that reason.
// Extracting the citations from the skill text is a rule; a list is a promise.
//
// Cited files are copied to their ORIGINAL repo-relative paths under the
// bundle root, so every citation string in the skill stays literally correct
// -- relative to the bundle root the way it is relative to the repo root. That
// is why no skill text is rewritten here.
//
// Usage: node etc/build-plugin-bundle.mjs <outdir> [--quiet]
//          [--l4-release <tag>|latest] [--project-layout]
//          [--marketplace-root <dir>]
//
// The plugin is published from a subdirectory of the repository that holds its
// marketplace (legalese/legal-formalization-resources, plugins/l4-computational-law/),
// so <outdir> is that subdirectory and --marketplace-root is the repository
// root. Only <outdir> is emptied; the marketplace files are merged into, never
// replaced. Without --marketplace-root no marketplace file is written.
//
// <outdir> is emptied (see "preflight" below), so the generator refuses, with
// exit 2 and before it deletes or writes anything, an <outdir> that is a
// symbolic link, that does not lie inside --marketplace-root once both are
// resolved, or that holds files without being an earlier bundle.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
// Read from `skills/`, the TRACKED location, and resolve each entry to its real
// path. Where Claude Code looks for a project skill, `.claude/skills/<name>`,
// is a git symlink (mode 120000) to `skills/<name>` at a DIFFERENT DEPTH from
// the repo root -- five segments versus four. The link-rewrite pass below does
// `../` arithmetic against the skill's path, so reading it as the symlink makes
// every skill-relative link off by one. That is exactly the arithmetic its own
// comment warns a human gets wrong, applied to itself: measured on `unstable`
// 2026-09-11, four correct `../../../../doc/...` links were rewritten to
// `../../../../.claude/doc/...`, which resolves nowhere. Resolving to the real
// location does the arithmetic where the files are, whatever links point there.
const SKILLS = fs
  .readdirSync(path.join(REPO, "skills"), { withFileTypes: true })
  .filter((e) => e.isDirectory() || e.isSymbolicLink())
  .map((e) => {
    const dir = fs.realpathSync(path.join(REPO, "skills", e.name));
    return { name: e.name, dir, rel: path.relative(REPO, dir) };
  })
  .sort((a, b) => a.name.localeCompare(b.name));
// A path inside ANY bundled skill is internal to the bundle: the skills are
// copied whole, to the same relative place, so links between them already work.
const inSomeSkill = (rel) =>
  SKILLS.some((s) => rel === s.rel || rel.startsWith(s.rel + "/"));

// --- preflight --------------------------------------------------------------
// Everything in this section decides whether to proceed, and runs before the
// first write or delete. A refusal exits 2 and leaves the disk as it found it.
//
// WHY. The copy step below empties <outdir> except for a top-level `.git`. In
// the layout this generator now has, <outdir> is one directory inside a clone
// of a repository that other people write to, so naming the wrong directory
// (the clone's root, `plugins/`, `.github/`, a symlink that leads out of the
// clone, the directory above it) would delete someone else's files. A reviewer
// reproduced each of those against the previous version of this file.
const outArg = process.argv[2];
const quiet = process.argv.includes("--quiet");
const usage =
  "usage: node etc/build-plugin-bundle.mjs <outdir> [--quiet] [--l4-release <tag>|latest] [--project-layout] [--marketplace-root <dir>]";
function refuse(message) {
  console.error(`build-plugin-bundle: refused -- ${message}`);
  process.exit(2);
}
// A flag in the <outdir> position is the mistake of putting the flags first:
// the generator would write a bundle into a directory called `--quiet`.
if (!outArg || outArg.startsWith("--")) {
  console.error(usage);
  process.exit(2);
}

// A `..` segment in the output path is refused outright. `lstat` of
// `<dir>/missing/..` fails, so a check made on the path as typed finds nothing
// there and passes, and the path is then normalised to `<dir>` and emptied: the
// wrong directory, unchecked. A `..` after a symbolic link is the same trap
// read two ways (a shell and a path library fold it differently). Nobody needs
// one in an output path, so there is no case to get right.
const hasDotDot = (p) => p.split(/[\\/]/).includes("..");
if (hasDotDot(outArg))
  refuse(
    `<outdir> ${outArg} contains a ".." segment; give a path without "..".`,
  );

// The real path of `p`, for a path that may not exist yet: the real path of its
// deepest existing ancestor, then the missing tail. Symbolic links are resolved
// by the operating system. `p` has no `..` in it by the time this is called, so
// folding the missing tail cannot change which directory it names.
function realPathOf(p) {
  if (fs.existsSync(p)) return fs.realpathSync.native(p);
  let head = path.resolve(p);
  const tail = [];
  while (!fs.existsSync(head)) {
    const up = path.dirname(head);
    if (up === head) break;
    tail.unshift(path.basename(head));
    head = up;
  }
  return path.join(fs.realpathSync.native(head), ...tail);
}

// Every check below is made on the directory that will be emptied, the final
// resolved absolute path, and never on the string that was typed. The one
// exception is the symbolic-link test, which needs the typed path's last
// component before the operating system follows it (and `path.resolve` has
// already dropped a trailing slash, which would make `lstat` follow it too).
const outAbs = path.resolve(outArg);
let typedStat = null;
try {
  typedStat = fs.lstatSync(outAbs);
} catch {}
if (typedStat?.isSymbolicLink())
  refuse(
    `<outdir> ${outArg} is a symbolic link; name the real directory. ` +
      `The generator empties <outdir>, and through a link that can be somewhere else entirely.`,
  );
const OUT = realPathOf(outAbs);
let outStat = null;
try {
  outStat = fs.lstatSync(OUT);
} catch {}
if (outStat && !outStat.isDirectory())
  refuse(`<outdir> ${OUT} exists and is not a directory.`);

// The marketplace root is the repository root the bundle is published from, and
// the bundle must sit strictly inside it. Compared by real path: a root or a
// parent of <outdir> that is a link would otherwise make the string comparison
// say "inside" for a directory that is somewhere else, or "outside" for one
// that is not. A root equal to <outdir> would have its contents deleted by the
// copy step below, and one outside it would give the marketplace entry a `..`
// path, which Claude Code's validator rejects. Only a relative path that is
// exactly `..` or starts with `../` leaves the root: a directory that is merely
// named `..x` is inside it.
const mrootAt = process.argv.indexOf("--marketplace-root");
let MROOT = null;
let PLUGIN_SOURCE = null;
if (mrootAt >= 0) {
  const v = process.argv[mrootAt + 1];
  if (!v || v.startsWith("--")) {
    console.error(`--marketplace-root needs a directory\n${usage}`);
    process.exit(2);
  }
  if (hasDotDot(v))
    refuse(
      `--marketplace-root ${v} contains a ".." segment; give a path without "..".`,
    );
  MROOT = realPathOf(path.resolve(v));
  const rel = path.relative(MROOT, OUT);
  if (
    !rel ||
    rel === ".." ||
    rel.startsWith(".." + path.sep) ||
    path.isAbsolute(rel)
  )
    refuse(
      `--marketplace-root ${MROOT} must be a directory that contains <outdir> ${OUT}, ` +
        `strictly inside it: the plugin is published from a subdirectory of its marketplace.`,
    );
  PLUGIN_SOURCE = "./" + rel.split(path.sep).join("/");
}

// legalese/legal-formalization-resources no longer carries a bundle: its
// marketplace lists l4-computational-law from legalese/l4-ide `main`
// (plugins/l4-computational-law; its PR #24), and Thomas ruled on 2026-12-18
// that this generator must not update it. An <outdir> or a --marketplace-root in
// a git clone of that repository, under any folder name, is refused before
// anything is written. The test reads the clone's remotes, so a fork of it is
// refused too; a copy that is not a git clone is not recognised.
const RETIRED_HOST = "legal-formalization-resources";
function inCloneOfRetiredHost(p) {
  let dir = p;
  while (!fs.existsSync(dir) && path.dirname(dir) !== dir)
    dir = path.dirname(dir);
  try {
    return execFileSync("git", ["-C", dir, "remote", "-v"], {
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    }).includes(RETIRED_HOST);
  } catch {
    return false;
  }
}
for (const [what, dir] of [
  ["<outdir>", OUT],
  ["--marketplace-root", MROOT],
])
  if (dir && inCloneOfRetiredHost(dir))
    refuse(
      `${what} ${dir} is in a clone of legalese/${RETIRED_HOST}, which lists ` +
        `l4-computational-law from legalese/l4-ide main and no longer carries a bundle; nothing was changed. ` +
        `Change the plugin in legalese/l4-ide, under plugins/l4-computational-law on main.`,
    );

// An <outdir> that holds files is emptied only if it is a bundle this generator
// wrote. "Looks like one" needs ALL THREE of: a plugin.json (either manifest)
// whose `name` is the plugin's; a README.md whose first line is exactly the
// title line the README template writes; and a line in it that starts with the
// notice the template writes ("This directory is generated ..."). Each alone is
// something other directories have: a host repository's root can hold a
// plugin.json with this name, and a README can begin with these words. The two
// README strings are the template's own constants, so the test and the text it
// recognises cannot drift apart. A missing directory, an empty one, and one
// that holds nothing but `.git` (a fresh clone of an empty repository) have
// nothing to lose and are accepted.
//
// An l4-ide checkout carries the same plugin.json, so that test alone would
// take one for a bundle; it also holds this file, which a bundle does not
// (nothing cites it), so that is what rules it out.
const BUNDLE_NAME = "l4-computational-law";
const BUNDLE_TITLE = "# L4 Computational Law — plugin bundle";
const BUNDLE_NOTICE =
  "**This directory is generated. Do not edit it by hand.**";
function looksLikeEarlierBundle(dir) {
  const named = ["plugin.json", ".claude-plugin/plugin.json"].some((f) => {
    try {
      return (
        JSON.parse(fs.readFileSync(path.join(dir, f), "utf8")).name ===
        BUNDLE_NAME
      );
    } catch {
      return false;
    }
  });
  let titled = false;
  let noticed = false;
  let fd;
  try {
    fd = fs.openSync(path.join(dir, "README.md"), "r");
    const buf = Buffer.alloc(8192);
    const n = fs.readSync(fd, buf, 0, buf.length, 0);
    const lines = buf.toString("utf8", 0, n).split("\n");
    titled = lines[0] === BUNDLE_TITLE;
    noticed = lines.some((l) => l.startsWith(BUNDLE_NOTICE));
  } catch {
  } finally {
    if (fd !== undefined) fs.closeSync(fd);
  }
  return named && titled && noticed;
}
if (outStat) {
  const held = fs.readdirSync(OUT).filter((e) => e !== ".git");
  const sourceTree = fs.existsSync(
    path.join(OUT, "etc", "build-plugin-bundle.mjs"),
  );
  if (held.length && (sourceTree || !looksLikeEarlierBundle(OUT)))
    refuse(
      `<outdir> ${OUT} holds ${held.length} entr${held.length === 1 ? "y" : "ies"} (${held.slice(0, 4).join(", ")}${held.length > 4 ? ", ..." : ""}) ` +
        (sourceTree
          ? `and is an l4-ide checkout (it holds etc/build-plugin-bundle.mjs), not a bundle. `
          : `and is not a bundle this generator wrote: that needs a plugin.json named ${BUNDLE_NAME}, ` +
            `a README.md whose first line is "${BUNDLE_TITLE}", and a line there starting "${BUNDLE_NOTICE}". `) +
        `The generator empties <outdir> and keeps nothing in it but .git. Name an empty or missing directory, or a bundle it generated.`,
    );
}

// The marketplace files are read, parsed and merged here, not where they are
// written: a malformed file must stop the run before <outdir> is emptied, not
// after it and after the first marketplace file has been replaced. The merged
// text is written later, in the manifests section.
function mergeMarketplace(file, ours) {
  let stat = null;
  try {
    stat = fs.statSync(file);
  } catch {}
  if (!stat) return ours;
  if (!stat.isFile())
    refuse(
      `${file} is a ${stat.isDirectory() ? "directory" : "special file"}, not a marketplace file; nothing was changed.`,
    );
  let text;
  try {
    text = fs.readFileSync(file, "utf8");
  } catch (e) {
    refuse(`${file} cannot be read (${e.message}); nothing was changed.`);
  }
  let existing;
  try {
    existing = JSON.parse(text);
  } catch (e) {
    refuse(`${file} is not valid JSON (${e.message}); nothing was changed.`);
  }
  if (!existing || typeof existing !== "object" || Array.isArray(existing))
    refuse(`${file} does not hold a JSON object; nothing was changed.`);
  if (existing.plugins !== undefined && !Array.isArray(existing.plugins))
    refuse(
      `${file} has a "plugins" value that is not a list; nothing was changed.`,
    );
  if (
    (existing.plugins ?? []).some(
      (p) => !p || typeof p !== "object" || Array.isArray(p),
    )
  )
    refuse(
      `${file} has an entry in "plugins" that is not an object; nothing was changed.`,
    );
  const placed = new Set();
  const plugins = (existing.plugins ?? []).map((p) => {
    const m = ours.plugins.find((q) => q.name === p.name);
    if (m) placed.add(m.name);
    return m ?? p;
  });
  for (const m of ours.plugins) if (!placed.has(m.name)) plugins.push(m);
  return { ...existing, plugins };
}
const marketplaceWrites = []; // [file, text], written in the manifests section
if (MROOT) {
  const mkt = JSON.parse(
    fs.readFileSync(path.join(REPO, ".claude-plugin/marketplace.json"), "utf8"),
  );
  const mine = {
    ...mkt,
    plugins: (mkt.plugins ?? []).map(({ version, ...entry }) =>
      entry.name === BUNDLE_NAME ? { ...entry, source: PLUGIN_SOURCE } : entry,
    ),
  };
  for (const dest of [
    ".claude-plugin/marketplace.json",
    ".github/plugin/marketplace.json",
  ]) {
    const file = path.join(MROOT, dest);
    marketplaceWrites.push([
      file,
      JSON.stringify(mergeMarketplace(file, mine), null, 2) + "\n",
    ]);
  }
}

if (!SKILLS.some((s) => s.name === "writing-l4-rules")) {
  throw new Error(
    `writing-l4-rules not found under ${path.join(REPO, "skills")} -- did it move again?`,
  );
}

// The prefixes a citation can start with are the repo's own top-level entries,
// read from disk rather than hardcoded, so a new top-level directory does not
// silently stop being recognised.
const TOP = fs
  .readdirSync(REPO, { withFileTypes: true })
  .filter(
    (e) =>
      e.isDirectory() && !e.name.startsWith(".") && e.name !== "node_modules",
  )
  .map((e) => e.name)
  .sort();

const CITATION = new RegExp(
  String.raw`(?:^|[\s(\[\`'"~])((?:${TOP.join("|")})/[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.[a-z0-9]{1,6})`,
  "g",
);

function walk(dir) {
  const out = [];
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...walk(p));
    else out.push(p);
  }
  return out;
}

// --- gather citations -------------------------------------------------------
const skillFiles = SKILLS.flatMap((s) => walk(s.dir));
const cited = new Map(); // relpath -> Set of skill files citing it
for (const f of skillFiles) {
  if (!/\.(md|l4|sh)$/.test(f)) continue;
  const text = fs.readFileSync(f, "utf8");
  for (const m of text.matchAll(CITATION)) {
    const rel = m[1];
    if (inSomeSkill(rel)) continue; // self-reference
    if (!cited.has(rel)) cited.set(rel, new Set());
    cited.get(rel).add(path.relative(REPO, f));
  }
  // Markdown links that climb out of the skill with `../` are citations too,
  // and the bare-prefix regex above cannot see them -- the character before
  // the top-level directory name is a `/`, not a delimiter. Missing these is
  // how a link to doc/tutorials/ shipped dangling in the first build.
  for (const m of text.matchAll(/\]\((\.\.\/[^)\s]+)\)/g)) {
    const abs = path.resolve(path.dirname(f), m[1]);
    const rel = path.relative(REPO, abs);
    if (rel.startsWith("..") || inSomeSkill(rel)) continue;
    if (!cited.has(rel)) cited.set(rel, new Set());
    cited.get(rel).add(path.relative(REPO, f));
  }
}

// --- copy -------------------------------------------------------------------
// Clear the bundle's CONTENTS but keep `.git`. The bundle was once a published
// repository of its own, whose history is the record of what shipped when, and
// an earlier version of this line removed the directory whole -- silently
// deleting that history on the next build, which is how the first bundle repo
// lost its initial commit. Preserving it is what makes "regenerate, then
// commit the diff" a workable publish model. Only <outdir> is cleared, never
// the marketplace root above it.
fs.mkdirSync(OUT, { recursive: true });
for (const e of fs.readdirSync(OUT)) {
  if (e === ".git") continue;
  fs.rmSync(path.join(OUT, e), { recursive: true, force: true });
}

// `dereference: true` is load-bearing, not tidiness. In this repo
// `.claude/skills/writing-l4-rules` is a git symlink to `skills/writing-l4-rules`
// (mode 120000), and cpSync's default is `dereference: false` -- so without this
// the "bundle" is a single symlink pointing back at the source checkout. Two
// things then go wrong at once, both silently: the published bundle carries no
// skill files at all and dangles on anyone else's machine, and the link-rewrite
// pass below walks *through* the symlink and writes its rewritten output into
// the TRACKED SOURCE, corrupting the skill it was asked to package. Measured on
// `unstable` 2026-09-11: one run turned four correct `../../../../doc/...` links
// into `../../../../.claude/doc/...` and left two files modified in git status.
function copyInto(relSrc, relDest) {
  const src = path.join(REPO, relSrc);
  const dest = path.join(OUT, relDest);
  fs.mkdirSync(path.dirname(dest), { recursive: true });
  fs.cpSync(src, dest, { recursive: true, dereference: true });
}

// The skill itself goes to the Agent Plugins 1.0 fixed location, `skills/`,
// which is where a plugin client looks -- NOT to `.claude/skills/`, which is
// this repo's project-skill location and means nothing to an installed plugin.
for (const s of SKILLS) copyInto(s.rel, `skills/${s.name}`);

// The skill sits at a different depth in the bundle than in the repo
// (`skills/x` vs `.claude/skills/x`), so a `../`-relative link that is correct
// in one is off-by-one in the other. Recompute each from the actual depths
// rather than assuming either layout -- this is precisely the arithmetic a
// human gets wrong, and it fails silently because nothing link-checks a skill.
const bundled = (s) => path.join(OUT, "skills", s.name);
for (const s of SKILLS)
  for (const f of walk(bundled(s))) {
    if (!f.endsWith(".md")) continue;
    const origin = path.join(s.dir, path.relative(bundled(s), f));
    const before = fs.readFileSync(f, "utf8");
    const after = before.replace(/\]\((\.\.\/[^)\s]+)\)/g, (whole, link) => {
      const target = path.relative(
        REPO,
        path.resolve(path.dirname(origin), link),
      );
      if (target.startsWith("..")) return whole; // points outside the repo; leave it
      // A link that stays inside the skill needs no rewriting: the skill's own
      // tree is copied verbatim, so its internal relative links are already
      // correct. Rewriting them pointed them at `.claude/skills/...` inside the
      // bundle, where nothing lives -- 100 broken links, all self-inflicted.
      if (inSomeSkill(target)) return whole;
      let out = path.relative(path.dirname(f), path.join(OUT, target));
      if (!out.startsWith(".")) out = "./" + out;
      return `](${out})`;
    });
    if (after !== before) fs.writeFileSync(f, after);
  }

// The standard library is compiled INTO the `l4` binary, wholesale: the
// Template Haskell splice in jl4-core/src/L4/API/EmbeddedLibraries.hs embeds
// the .l4 files it names, which jl4-core's tests check are every .l4 under
// jl4-core/libraries/, and the resolver reaches them under the
// `jl4-embedded` scheme with no file on disk.
//
// So copying them here would not add a missing file, it would add a SECOND
// copy at a path the skill cites -- and a second copy is worse than none.
// CLAUDE.md 3.1: pointing an `l4` at a prelude NEWER than itself does not
// report a version mismatch, it fails as cascading "could not find a
// definition" errors for setFromList and every other prelude name, which reads
// as a broken spec. A bundle that ages past the user's binary would manufacture
// exactly that. The embedded copy is correct by construction, always.
const RUNTIME_PROVIDED = /^jl4-core\/libraries\//;

const carried = [];
const skippedDirs = [];
const fromRuntime = [];
const unresolved = [];
for (const [rel, whom] of [...cited].sort()) {
  const abs = path.join(REPO, rel);
  if (!fs.existsSync(abs)) {
    unresolved.push([rel, [...whom]]);
    continue;
  }
  if (fs.statSync(abs).isDirectory()) {
    // A bare directory mention ("everything under jl4/examples/legal/") is a
    // gesture, not a citation; copying the tree would drag in megabytes the
    // skill never names. Recorded, not carried.
    skippedDirs.push(rel);
    continue;
  }
  if (RUNTIME_PROVIDED.test(rel)) {
    fromRuntime.push(rel);
    continue;
  }
  copyInto(rel, rel);
  carried.push([rel, fs.statSync(abs).size]);
}

// --- optional: an installer for the l4 binary --------------------------------
//
// The skill invokes `l4` in 60-odd places (32 x `l4 run`, 10 x `l4 check`), and
// scripts/validate.sh resolves PATH -> `cabal run l4` -> an error telling you to
// install from VS Code. So a bundle with no route to a binary hands a user a
// skill whose every validation step is a dead letter -- the same shape of defect
// as shipping it without the worked examples.
//
// The binaries are NOT committed. `legalese/prereleases` publishes three
// platform archives totalling 150 MB per release, and a plugin install is a git
// clone: committed binaries would sit in history forever, so the "small plugin
// repo" would pass the 289 MB monorepo it exists to escape after two releases,
// recoverable only by rewriting history. Fetching costs the user one archive
// for their own platform instead of all three, once.
//
// WHY THE CHECKSUMS ARE EMBEDDED HERE rather than fetched by the script. A
// download verified against a checksum pulled from the same host at the same
// moment proves the bytes did not corrode in transit and almost nothing else.
// Embedded at generation time, the digest travels inside the reviewed, committed
// bundle, so it is checkable against a release anyone can inspect. That is a
// weaker guarantee than signing and a much stronger one than self-certification.
async function shelfRelease(spec) {
  const API = "https://api.github.com/repos/legalese/prereleases/releases";
  const h = { accept: "application/vnd.github+json" };
  let tag = spec;
  if (spec === "latest") {
    // NOT /releases/latest: that endpoint excludes prereleases, and every
    // release on this shelf is one, so it answers 404 forever.
    //
    // NOR the listing's first entry: the listing is not ordered by date. On
    // 2026-10-14 it began unstable-20261013-c53e743 (published 14:44Z), with
    // the newer unstable-20261013-72964e7 (20:13Z) second, and a bundle built
    // with "latest" pinned the older one without a word. So sort by
    // published_at here, newest first; a draft has none and is skipped.
    const r = await fetch(`${API}?per_page=100`, { headers: h });
    if (!r.ok) throw new Error(`shelf listing: HTTP ${r.status}`);
    const list = (await r.json())
      .filter((rel) => !rel.draft && rel.published_at)
      .sort((a, b) => Date.parse(b.published_at) - Date.parse(a.published_at));
    if (!list.length) throw new Error("the shelf has published no releases");
    tag = list[0].tag_name;
  }
  const sums = await fetch(
    `https://github.com/legalese/prereleases/releases/download/${tag}/SHA256SUMS`,
  );
  if (!sums.ok) throw new Error(`SHA256SUMS for ${tag}: HTTP ${sums.status}`);
  const checksums = {};
  for (const line of (await sums.text()).split("\n")) {
    const m = line
      .trim()
      .match(
        /^([0-9a-f]{64})\s+l4-.*-(darwin-arm64|linux-x64|win32-x64)\.tar\.gz$/,
      );
    if (m) checksums[m[2]] = m[1];
  }
  if (Object.keys(checksums).length === 0)
    throw new Error(`no recognisable archive lines in ${tag}'s SHA256SUMS`);
  return { tag, checksums };
}

function installerScript({ tag, checksums }) {
  return `#!/usr/bin/env bash
# Install the l4 CLI and jl4-lsp for this plugin's skill.
#
# GENERATED. The release tag and the digests below were embedded when this
# bundle was built, so they travel with a bundle you can inspect rather than
# being fetched from the same host as the download at the same moment.
#
# Installs to ~/.local/lib/l4-<tag>/ and links ~/.local/bin/{l4,jl4-lsp}.
set -euo pipefail

TAG="${tag}"
REPO="legalese/prereleases"
${Object.entries(checksums)
  .map(([k, v]) => `SHA_${k.replace(/-/g, "_")}="${v}"`)
  .join("\n")}

os="$(uname -s)"; arch="$(uname -m)"
case "$os/$arch" in
  Darwin/arm64)        plat="darwin-arm64"; sha="$SHA_darwin_arm64" ;;
  Linux/x86_64|Linux/amd64) plat="linux-x64"; sha="$SHA_linux_x64" ;;
  *)
    echo "No prebuilt l4 for $os/$arch." >&2
    echo "Windows x64 builds are published at:" >&2
    echo "  https://github.com/$REPO/releases/tag/$TAG" >&2
    echo "Otherwise build from source: https://github.com/legalese/l4-ide" >&2
    exit 1 ;;
esac

ARCHIVE="l4-$TAG-$plat.tar.gz"
URL="https://github.com/$REPO/releases/download/$TAG/$ARCHIVE"
PREFIX="\${L4_PREFIX:-$HOME/.local}"
LIBDIR="$PREFIX/lib/l4-$TAG"
BINDIR="$PREFIX/bin"

if [ -x "$LIBDIR/l4" ]; then
  echo "Already installed: $LIBDIR/l4"
else
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading $ARCHIVE ..."
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$tmp/$ARCHIVE" "$URL"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$tmp/$ARCHIVE" "$URL"
  else
    echo "Need curl or wget to download the archive." >&2; exit 1
  fi

  # Verify BEFORE unpacking. An archive is unpacked by code that trusts it.
  echo "Verifying ..."
  if command -v sha256sum >/dev/null 2>&1; then
    got="$(sha256sum "$tmp/$ARCHIVE" | cut -d' ' -f1)"
  elif command -v shasum >/dev/null 2>&1; then
    got="$(shasum -a 256 "$tmp/$ARCHIVE" | cut -d' ' -f1)"
  else
    echo "Need sha256sum or shasum to verify the download; refusing to install unverified." >&2
    exit 1
  fi
  if [ "$got" != "$sha" ]; then
    echo "CHECKSUM MISMATCH -- refusing to install." >&2
    echo "  expected \$sha" >&2
    echo "  got      \$got" >&2
    echo "This means the archive is not the one this bundle was built against." >&2
    exit 1
  fi

  mkdir -p "$LIBDIR"
  tar -xzf "$tmp/$ARCHIVE" -C "$tmp"
  # The archive unpacks to a single directory named for the build; move its
  # contents up so the layout here does not depend on that name.
  src="$tmp/l4-$TAG-$plat"
  [ -d "$src" ] || { echo "Unexpected archive layout: $src is missing." >&2; exit 1; }
  cp -R "$src/." "$LIBDIR/"
  chmod +x "$LIBDIR/l4" "$LIBDIR/jl4-lsp" 2>/dev/null || true
fi

mkdir -p "$BINDIR"
ln -sf "$LIBDIR/l4" "$BINDIR/l4"
ln -sf "$LIBDIR/jl4-lsp" "$BINDIR/jl4-lsp"

echo
echo "Installed:"
echo "  $BINDIR/l4"
echo "  $BINDIR/jl4-lsp   (language server: diagnostics and hovers)"
echo
# The standard library ships INSIDE the archive, beside the binary, and is also
# compiled into it. Both are version-matched to this binary by construction,
# which is why this bundle deliberately carries no copy of its own: an l4 aimed
# at a prelude newer than itself does not report a version mismatch, it fails as
# cascading "could not find a definition" errors that read as a broken program.
echo "The standard library is version-matched inside the install; do not set"
echo "JL4_LIBRARY_PATH at anything else."
case ":$PATH:" in
  *":$BINDIR:"*) ;;
  *) echo; echo "NOTE: $BINDIR is not on your PATH." ;;
esac
`;
}

// Claude Code starts a language server from `.lsp.json` at the plugin root.
// Each server config is a strict object: an unknown key, or a missing
// `extensionToLanguage`, and no server is loaded, which `claude plugin
// validate` does not report (measured on Claude Code 2.1.352, 2026-12-17).
// The command is a launcher and not a bare `jl4-lsp`, because the installer
// links the binary into ~/.local/bin and leaves PATH alone, and Claude Code
// answered "Executable not found in $PATH" for the bare name without it.
const LSP_CONFIG = {
  l4: {
    command: "${CLAUDE_PLUGIN_ROOT}/scripts/jl4-lsp.sh",
    extensionToLanguage: { ".l4": "l4" },
  },
};

const LSP_LAUNCHER = `#!/bin/sh
# Start jl4-lsp for this plugin's .lsp.json.
#
# GENERATED. install-l4.sh links jl4-lsp into ~/.local/bin (or $L4_PREFIX/bin)
# and leaves PATH alone, so look there first and on PATH second.
lsp="\${L4_PREFIX:-$HOME/.local}/bin/jl4-lsp"
[ -x "$lsp" ] || lsp=$(command -v jl4-lsp) || {
  echo "jl4-lsp was not found in \${L4_PREFIX:-~/.local}/bin or on PATH: run scripts/install-l4.sh from this plugin." >&2
  exit 127
}
exec "$lsp" "$@"
`;

const relSpec = process.argv.includes("--l4-release")
  ? process.argv[process.argv.indexOf("--l4-release") + 1] || "latest"
  : null;
if (relSpec) {
  try {
    const rel = await shelfRelease(relSpec);
    const dest = path.join(OUT, "scripts/install-l4.sh");
    fs.mkdirSync(path.dirname(dest), { recursive: true });
    fs.writeFileSync(dest, installerScript(rel));
    fs.chmodSync(dest, 0o755);
    const launcher = path.join(OUT, "scripts/jl4-lsp.sh");
    fs.writeFileSync(launcher, LSP_LAUNCHER);
    fs.chmodSync(launcher, 0o755);
    fs.writeFileSync(
      path.join(OUT, ".lsp.json"),
      JSON.stringify(LSP_CONFIG, null, 2) + "\n",
    );
    if (!quiet)
      console.log(
        `l4 binary   : scripts/install-l4.sh pinned to ${rel.tag} (${Object.keys(rel.checksums).length} platform digests embedded)`,
      );
  } catch (e) {
    // Loud, and NOT fatal. A bundle without an installer is honest; a bundle
    // with an installer pinned to a release nobody verified is not.
    console.error(
      `build-plugin-bundle: NO INSTALLER EMITTED -- ${e.message}\n` +
        `  The bundle is complete otherwise. Re-run with network access to pin one.`,
    );
  }
}

// --- optional: make the bundle openable as a Claude Code project ------------
// `--project-layout` additionally writes the skill to `.claude/skills/`, so the
// bundle can be opened as a working directory and the skill auto-loads as a
// project skill, with every example it cites sitting at the path it names.
// OFF by default: an installed plugin reads `skills/`, ignores `.claude/`, and
// the published artifact should not carry the skill twice. This exists so the
// bundle can be exercised outside an l4-ide checkout before anything is
// published -- which is the only way to find out whether the skill still works
// when its examples travel with it.
if (process.argv.includes("--project-layout")) {
  for (const s of SKILLS) copyInto(s.rel, `.claude/skills/${s.name}`);
  if (!quiet)
    console.log(
      "project     : also written to .claude/skills/ (--project-layout)",
    );
}

// --- totals (needed by both the bundle README and the report) ---------------
const bytes = carried.reduce((a, [, n]) => a + n, 0);
const skillBytes = skillFiles.reduce((a, f) => a + fs.statSync(f).size, 0);
const mb = (n) => (n / 1024 / 1024).toFixed(2);

// --- manifests --------------------------------------------------------------
// Carried from the repo rather than written here, so the plugin's identity has
// exactly one author. Two things are rewritten on the way: the marketplace
// entry's `source`, and the plugin's `version`, which is dropped from both
// plugin manifests and from the marketplace entry.
//
// `source`: the bundle is published from a subdirectory of the repository that
// holds its marketplace (--marketplace-root), so this plugin's entry gets the
// relative path from that root as its source,
// "./plugins/l4-computational-law" for instance,
// and Claude Code installs from the clone it already made to read the
// marketplace. A `github` source made it clone a second time, over SSH with no
// HTTPS retry (Claude Code 2.1.345), so by default anyone without a GitHub SSH
// key could not install. Claude Code's marketplace reference gives a relative
// path as the source for a plugin inside the marketplace's own repository
// (https://code.claude.com/docs/en/plugins/marketplace-reference.md#relative-path-plugin-source).
// This plugin's entry is found by its name. l4-ide's own entry fetches the
// published bundle from legal-formalization-resources, so its source is not
// one the published repository's marketplace can use.
// .github/plugin/marketplace.json, which Copilot CLI reads in preference, is
// written beside it with the same relative source: GitHub's page on creating a
// plugin marketplace gives `./plugins/frontend-design` as an example source.
// Nobody has run Copilot CLI against it.
//
// The marketplace files are MERGED: an entry whose `name` matches is replaced
// where it stands, other entries and the file's own `name`, `owner` and
// `metadata` are kept, so a second plugin added to the marketplace later
// survives a regeneration of this one. A file that does not exist yet is
// written whole from l4-ide's .claude-plugin/marketplace.json.
//
// `version`: Claude Code detects an update by comparing versions: the
// manifest's, else the marketplace entry's, else the commit
// (https://code.claude.com/docs/en/plugins/loading.md#versions-and-updates).
// Publishing the bundle does not bump the field, so while it said "0.2.0",
// `claude plugin update` answered "already at the latest version" and installs
// kept their old skill text. This fails silently, so do not add it back. The
// manifests in this repo keep theirs, because main-tag.yml reads it to version
// the release zip.
for (const f of [
  "plugin.json",
  ".claude-plugin/plugin.json",
  "PLUGIN.md",
  // The manifests declare Apache-2.0. A public repository that declares a
  // licence and does not ship its text has not actually granted one.
  "LICENSE",
]) {
  if (fs.existsSync(path.join(REPO, f))) copyInto(f, f);
}

for (const f of ["plugin.json", ".claude-plugin/plugin.json"]) {
  const dest = path.join(OUT, f);
  if (!fs.existsSync(dest)) continue;
  const { version, ...manifest } = JSON.parse(fs.readFileSync(dest, "utf8"));
  fs.writeFileSync(dest, JSON.stringify(manifest, null, 2) + "\n");
}

// PLUGIN.md describes the PLUGIN, in which the skill sits at `skills/`. In
// this repo it sits at `.claude/skills/`, so its links are written that way
// and have to be mapped back on the way in -- otherwise the bundle's own front
// page links into a `.claude/` directory the bundle does not have.
const pluginMd = path.join(OUT, "PLUGIN.md");
if (fs.existsSync(pluginMd)) {
  fs.writeFileSync(
    pluginMd,
    SKILLS.reduce(
      (text, s) => text.split(s.rel).join(`skills/${s.name}`),
      fs.readFileSync(pluginMd, "utf8"),
    ),
  );
}

const marketplaceFiles = [];
for (const [file, text] of marketplaceWrites) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
  marketplaceFiles.push(file);
}

let headSha = "unknown";
try {
  headSha = execFileSync("git", ["-C", REPO, "rev-parse", "HEAD"], {
    encoding: "utf8",
  }).trim();
} catch {}

fs.writeFileSync(
  path.join(OUT, "README.md"),
  `${BUNDLE_TITLE}

> ## ⚠️ Experimental prototype
>
> This directory is an experiment in packaging the L4 authoring skill so it can
> be used **outside** the [l4-ide](https://github.com/legalese/l4-ide) monorepo,
> whose plugin install otherwise resolves to a clone of the whole l4-ide
> monorepo to deliver the skills and the files they cite.
>
> It has **not been through architectural review**. It is not a supported
> product, it carries no compatibility promise, and it may be **moved, renamed,
> restructured or deleted without notice or deprecation period**. It is
> published from the \`plugins/l4-computational-law/\` directory of
> [legalese/legal-formalization-resources](https://github.com/legalese/legal-formalization-resources),
> not from a repository of its own.
>
> If you depend on anything here, vendor it: take a copy, pin a commit, and do
> not assume this URL resolves next month. The skill itself is stable and lives
> in l4-ide; it is only this *packaging* that is provisional.

${BUNDLE_NOTICE} Every file here was
copied out of [legalese/l4-ide](https://github.com/legalese/l4-ide) by
\`etc/build-plugin-bundle.mjs\`; edits made here are lost on the next build.
Change a skill in l4-ide under \`skills/\` and rebuild.

Generated from l4-ide \`${headSha.slice(0, 12)}\`.

## What is here, and why

${SKILLS.map((s) => `\`skills/${s.name}/\``).join(" and ")} ${SKILLS.length === 1 ? "is the skill" : "are the skills"}:
\`writing-l4-rules\` teaches the language, and \`encoding-a-subject\`, where present, is
the workflow for encoding a whole body of law and filing it in legalese/commons.
Everything else is the material the skills **cite**: they teach by worked example,
naming files like \`jl4/examples/canon/us/regcf/regcf.l4\` in prose rather than
restating them.
Those citations are carried at their original repo-relative paths, so each one
resolves against this bundle root exactly as it resolves against the l4-ide
root. Nothing in the skill text was rewritten.

The set is computed from the skills' own text, not from a maintained list, so
citing a new example carries that example on the next build.

One class is deliberately **not** carried: \`jl4-core/libraries/*.l4\`, the
standard library. The \`l4\` binary embeds it at compile time and resolves it
under the \`jl4-embedded\` scheme, so a copy here would be a second copy of
something the runtime already has -- and a second copy that ages past the
user's binary is worse than none, because an \`l4\` pointed at a prelude newer
than itself does not report a version mismatch; it fails as cascading
\`could not find a definition\` errors that read as a broken program.

| | |
|---|---|
| skills | ${SKILLS.length} (${skillFiles.length} files) |
| cited material | ${carried.length} files |
| cited but NOT carried | ${fromRuntime.length} standard-library files |
| bundle | ${mb(skillBytes + bytes)} MB |
| the repo it came from | the whole l4-ide monorepo |

That last row is the reason this bundle exists: installing the plugin used to
mean cloning the whole monorepo to deliver the skills and the files they cite.
`,
);

// --- report -----------------------------------------------------------------
if (!quiet) {
  console.log(`bundle root : ${OUT}`);
  if (MROOT)
    console.log(
      `marketplace : ${marketplaceFiles.length} manifest(s) under ${MROOT}, plugin source ${PLUGIN_SOURCE}`,
    );
  else
    console.log(
      `marketplace : none written (no --marketplace-root); the bundle has no marketplace file`,
    );
  console.log(`skill       : ${skillFiles.length} files, ${mb(skillBytes)} MB`);
  console.log(`cited files : ${carried.length} carried, ${mb(bytes)} MB`);
  if (fromRuntime.length)
    console.log(
      `runtime     : ${fromRuntime.length} cited file(s) NOT carried — the l4 binary embeds them`,
    );
  console.log(`total       : ${mb(skillBytes + bytes)} MB`);
  if (skippedDirs.length) {
    console.log(`\ndirectory mentions, recorded but not carried:`);
    for (const d of skippedDirs) console.log(`  ${d}/`);
  }
  if (unresolved.length) {
    console.log(
      `\nUNRESOLVED citations (the skill names these; they do not exist):`,
    );
    for (const [rel, whom] of unresolved) {
      console.log(`  ${rel}`);
      for (const w of whom.slice(0, 3)) console.log(`      cited by ${w}`);
    }
  }
}

// --- self-check -------------------------------------------------------------
// Verify the bundle from the outside, the way a plugin user meets it: every
// path the bundled skill names must exist in the bundle, and every markdown
// link must resolve. The first build of this bundle passed every internal
// check and still shipped one dangling link, because the generator only ever
// checked its own bookkeeping. This checks the artifact instead.
const dangling = [];
for (const f of SKILLS.flatMap((s) => walk(bundled(s)))) {
  if (!/\.(md|l4|sh)$/.test(f)) continue;
  const text = fs.readFileSync(f, "utf8");
  const who = path.relative(OUT, f);
  for (const m of text.matchAll(CITATION)) {
    // A citation the `l4` binary answers is satisfied, not dangling. It has no
    // file in the bundle by design -- see RUNTIME_PROVIDED above.
    if (RUNTIME_PROVIDED.test(m[1])) continue;
    if (!fs.existsSync(path.join(OUT, m[1])))
      dangling.push([m[1], who, "citation"]);
  }
  for (const m of text.matchAll(/\]\(([^)\s#][^)\s]*)\)/g)) {
    const link = m[1];
    if (/^[a-z]+:/.test(link)) continue; // external URL
    if (!fs.existsSync(path.resolve(path.dirname(f), link.split("#")[0])))
      dangling.push([link, who, "link"]);
  }
}
if (dangling.length && !quiet) {
  console.log(`\nBUNDLE SELF-CHECK FAILED — ${dangling.length} unresolved:`);
  for (const [what, who, kind] of dangling.slice(0, 20))
    console.log(`  ${kind.padEnd(9)} ${what}\n      named by ${who}`);
} else if (!quiet) {
  console.log(
    `\nself-check  : every citation and link in the bundled skill resolves`,
  );
}

// Unresolved citations are a defect in the skill, not in this script: the skill
// is telling a reader to open something that is not there. Surface it as a
// non-zero exit so CI can refuse to publish a bundle with dangling advice.
process.exit(unresolved.length || dangling.length ? 1 : 0);
