#!/usr/bin/env node
// The vendored canon mirror: pull it, check it, bump it.
//
// Usage:
//   node etc/sync-canon.mjs --check          diff mirror against canon@pin (CI)
//   node etc/sync-canon.mjs --pull           rewrite the mirror from canon@pin
//   node etc/sync-canon.mjs --bump <sha> [--ref <branch>]  repoint the pin, then pull
//   node etc/sync-canon.mjs --selftest       (also what CI runs)
//
// Exit: 0 clean · 1 findings · 2 usage · 3 canon unreachable at the pin
//
// --- what this is for --------------------------------------------------------
//
// `jl4/examples/legal/` is the language's regression corpus. Ruled 2026-09-15,
// a handful of directories in `legalese/canon` join it. They are VENDORED —
// copied into this tree at a pinned canon SHA — rather than checked out across
// a repo boundary in CI, because the cross-repo shape makes every
// output-changing compiler PR re-bless goldens in a second repo before it can
// merge (SPEC §5).
//
// A checked-in copy of somebody else's files is duplication. The pin plus this
// script's `--check` is what makes it DETECTED duplication rather than the
// silent kind: CI fails the moment a mirror SOURCE differs from canon at the
// pin, or any file is missing or extra (goldens included). A golden that
// merely DIFFERS is printed under "DIFFERING goldens" and is not fatal
// (`report`, below), so read the output of `--check`, not its exit code.
//
// --- a pin on a branch is allowed, and it is announced ------------------------
//
// `--check` and `--bump` print one NOTE line, and still exit 0, when the pinned
// sha is not an ancestor of `main` of the pin's repository, and `--check` also
// writes it to the GitHub job summary ($GITHUB_STEP_SUMMARY), so a branch pin
// that lingers is visible without blocking anything. A branch pin is how SPEC §5
// breaks the cross-repo cycle: the compiler PR's author re-blesses on a branch
// and pins it. A commit that lives only on a branch is lost if the branch is
// deleted or force-pushed, and then `--check` fails on every PR for a reason no
// PR caused, so the note says how to END a branch pin: push the re-bless to the
// repository's `main` as one commit, then `--bump <that sha> --ref main`. There
// is no deadline after which the note turns fatal; that is Meng's to set.
//
// --- the one place the mirror is not verbatim, and why ------------------------
//
// jl4/tests/Main.hs derives a golden's path as
// `takeDirectory inputFile </> "tests"`. Two blessed directories keep a cases
// file at `cases/x.l4` while its goldens sit in the directory-level `tests/` —
// so the harness would look in `cases/tests/`, and canon has no `cases/tests/`
// anywhere (measured at the pin). The mirror therefore HOISTS `cases/*.l4` to
// the directory root. That is the only layout in which canon's own goldens are
// the ones the harness reads.
//
// The hoist is applied by `pathInMirror` alone, so `--check` maps canon paths
// through the same function and is not fooled by it. A collision — two source
// files landing on one mirror path — is REFUSED rather than resolved, because
// silently keeping one of them would drop a corpus file and still look green.
//
// MEASURED, not assumed: both layouts pass `l4 check` (imports resolve either
// way at this pin), so the hoist is about goldens only. Recorded because the
// obvious guess — that a nested file cannot find its sibling imports — is wrong
// and would have justified the same change for the wrong reason.
//
// --- goldens: whose are they? ------------------------------------------------
//
// SPEC §6 leaves ownership open. This implementation reads canon's goldens and
// does not write them back (no `--push-goldens`; see the Not built list in the
// spec). `--check` therefore reports a golden difference SEPARATELY from a
// source difference, and the rule is:
//
//     a differing SOURCE file (.l4, encoding.json, SOURCE-LICENSE.md) is FATAL
//     a differing GOLDEN is reported and is NOT fatal
//
// because a golden that differs means the compiler's output moved since canon
// last blessed — which is ordinary, is the reason the pin exists, and must not
// block an l4-ide PR on a second repository's blessing cadence. A differing
// source means somebody hand-edited the mirror, which is the thing the mirror
// is not for.

import { execFileSync, spawnSync } from "node:child_process";
import {
  appendFileSync,
  chmodSync,
  copyFileSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  realpathSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = resolve(HERE, "..");
const PIN_PATH = resolve(HERE, "canon-pin.json");
const MIRROR = resolve(REPO, "jl4", "examples", "canon");

const EXIT = { CLEAN: 0, FINDING: 1, USAGE: 2, UNREACHABLE: 3 };

export function readPin(path = PIN_PATH) {
  const p = JSON.parse(readFileSync(path, "utf8"));
  if (!/^[0-9a-f]{40}$/.test(p.sha ?? ""))
    throw new Error(`canon-pin.json: 'sha' must be 40 hex characters`);
  if (!Array.isArray(p.blessed) || !p.blessed.length)
    throw new Error("canon-pin.json: 'blessed' must be a non-empty array");
  // Paths are validated as rigorously as the sha. The asymmetry was the finding:
  // a 40-hex regex on one field and nothing at all on the two that become
  // filesystem paths. A `to` of "../../../escaped" resolves OUTSIDE the mirror,
  // and doPull writes it AFTER rmSync(MIRROR) has already run.
  const seen = new Set();
  for (const b of p.blessed) {
    if (!b?.from || !b?.to)
      throw new Error("canon-pin.json: every blessed entry needs from and to");
    for (const [k, v] of [
      ["from", b.from],
      ["to", b.to],
    ])
      if (v.startsWith("/") || v.split("/").includes(".."))
        throw new Error(
          `canon-pin.json: blessed ${k} '${v}' must be a relative path with no '..' segment`,
        );
    // Two entries sharing a `to` merge two canon directories into one mirror
    // directory. Only FILENAME collisions were refused, so disjoint filenames
    // interleaved silently -- after which no single canon directory is the
    // thing the mirror is a copy of, and --check still says it matches.
    if (seen.has(b.to))
      throw new Error(
        `canon-pin.json: two blessed entries share to '${b.to}'. A mirror directory is a copy of ONE canon directory; merging two makes --check meaningless for both.`,
      );
    seen.add(b.to);
  }
  return p;
}

/** A file's classification. Goldens are reported apart from sources. */
export function classify(rel) {
  if (rel.endsWith(".golden")) return "golden";
  return "source";
}

/**
 * Which files of a blessed directory the mirror carries.
 *
 * An ALLOWLIST, not a denylist. The spec names what is in (.l4, tests/ goldens,
 * encoding.json, SOURCE-LICENSE.md) and what is out (source/raw, report/, app/)
 * — but canon directories also carry registers/, projections/, NOTES.md and
 * README.md, which the spec's out-list does not mention. A denylist would have
 * vendored those by silent default and grown the mirror every time canon grew a
 * new sibling directory. The cost is that a genuinely new kind of file needs an
 * edit here; that is the intended cost.
 *
 * `registers/*.json` was the first such edit, ruled 2026-09-23 (LODGER, M1):
 * the deposit registers are what etc/go reads — `natlang_sources`, `comparison`,
 * an explainer's fork register — so a subject whose encoding lives in canon
 * could not run p1-ingest, p2-sweep, p4-forks or p8-diff without them (the ofek
 * sidecar recorded exactly that loss). ONE LEVEL ONLY: canon `main` keeps
 * fetched source text under `registers/source-bundle/*.txt`, which is source,
 * not a register, and stays out.
 */
export function included(rel) {
  // `.l4` IS SCOPED BY DIRECTORY, not admitted at any depth.
  //
  // An unscoped `endsWith(".l4")` looks harmless and is not. Live at this pin:
  // `subjects/il/ofek-hadash-2008/encodings/legalese/source/_salary-table-tail.l4`
  // is a BUILD FRAGMENT, not a module — it opens with a bare `§§`, has no
  // `IMPORT prelude`, and is concatenated by a python script in the same
  // directory. Vendoring it would promote it to a top-level corpus file and
  // demand four goldens for something that cannot stand alone. `ofek` is
  // unblessed today, so this is latent rather than live — and the pin's header
  // says it is unblessed only "until they have goldens", which is precisely the
  // day this would fire.
  //
  // So: a module at the directory root, or under `cases/`. Those are the two
  // layouts canon actually uses for modules at this pin.
  if (rel.endsWith(".l4"))
    return !rel.includes("/") || rel.startsWith("cases/");
  if (rel.startsWith("tests/") && rel.endsWith(".golden")) return true;
  if (/^registers\/[^/]+\.json$/.test(rel)) return true;
  return rel === "encoding.json" || rel === "SOURCE-LICENSE.md";
}

/**
 * Where a file of a blessed directory lands in the mirror, relative to <to>.
 *
 * THE HOIST LIVES HERE AND NOWHERE ELSE, so pull and check cannot disagree
 * about it.
 */
export function pathInMirror(rel) {
  if (rel.endsWith(".l4")) return rel.slice(rel.lastIndexOf("/") + 1);
  return rel;
}

function walk(root, base = "", out = []) {
  for (const e of readdirSync(join(root, base), { withFileTypes: true }).sort(
    (a, b) => (a.name < b.name ? -1 : 1),
  )) {
    const rel = base ? `${base}/${e.name}` : e.name;
    if (e.isDirectory()) walk(root, rel, out);
    else out.push(rel);
  }
  return out;
}

/** The mirror as canon-at-the-pin says it should be: mirrorRel -> absolute source. */
export function plan(canonRoot, pin) {
  const want = new Map();
  const collisions = [];
  for (const b of pin.blessed) {
    const src = join(canonRoot, b.from);
    if (!existsSync(src))
      throw new Error(
        `blessed directory is not present at the pin: ${b.from}\n` +
          `  The pin is ${pin.sha} on ${pin.repo}${pin.ref ? ` (${pin.ref})` : ""}.\n` +
          `  A SHA on a person's shelf can be rebased away; re-pin with --bump <sha>.`,
      );
    for (const rel of walk(src)) {
      if (!included(rel)) continue;
      const to = `${b.to}/${pathInMirror(rel)}`;
      if (want.has(to))
        collisions.push(
          `${to} <- both ${b.from}/${rel} and ${relative(canonRoot, want.get(to))}`,
        );
      want.set(to, join(src, rel));
    }
  }
  if (collisions.length)
    throw new Error(
      `the hoist collides — two source files would land on one mirror path:\n` +
        collisions.map((c) => `  ${c}`).join("\n") +
        `\nRefusing rather than picking one: keeping either would drop a corpus file and still look green.`,
    );
  return want;
}

/** Fetch canon at the pin into a temp dir. Public repo, so no token. */
export function fetchCanon(pin, { quiet = true } = {}) {
  const dir = mkdtempSync(join(tmpdir(), "canon-pin-"));
  const url = `https://github.com/${pin.repo}.git`;
  const run = (args, cwd) =>
    execFileSync("git", args, {
      cwd,
      encoding: "utf8",
      stdio: quiet ? ["ignore", "pipe", "pipe"] : "inherit",
    });
  try {
    run(["init", "--quiet", dir], undefined);
    run(["remote", "add", "origin", url], dir);
    // One commit, no blobs we do not need. `fetch <sha>` works on GitHub
    // because uploadpack.allowReachableSHA1InWant is on for public repos; if it
    // ever is not, this is where it fails and it fails loudly.
    run(["fetch", "--quiet", "--depth", "1", "origin", pin.sha], dir);
    run(["checkout", "--quiet", "FETCH_HEAD"], dir);
  } catch (e) {
    rmSync(dir, { recursive: true, force: true });
    const err = new Error(
      `could not fetch ${pin.repo} at ${pin.sha}:\n  ${String(e.stderr || e.message).trim()}`,
    );
    err.exitCode = EXIT.UNREACHABLE;
    throw err;
  }
  return dir;
}

/**
 * Is `sha` a commit on `branch` of the repository at `url`?
 *
 * COMMITS ONLY: `--filter=tree:0` fetches the branch's history without a tree
 * or a blob, and `merge-base --is-ancestor` reads nothing else. Measured
 * 2026-12-02 against legalese/commons: 3,130 commits, 2.3 MB, 2 s.
 * `merge-base --is-ancestor` exits 1 for "not an ancestor" and 128 for "no such
 * commit"; a sha the branch's history does not hold can be either, and both mean
 * "not on the branch". Anything else is a failure to ASK, which throws rather
 * than answering.
 */
export function pinIsOnMain(url, sha, branch = "main") {
  const dir = mkdtempSync(join(tmpdir(), "canon-main-"));
  const git = (args) =>
    execFileSync("git", args, {
      cwd: dir,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
    });
  try {
    git(["init", "--quiet"]);
    git(["remote", "add", "origin", url]);
    try {
      git(["fetch", "--quiet", "--filter=tree:0", "origin", branch]);
    } catch (e) {
      const err = new Error(
        `could not fetch ${branch} of ${url}:\n  ${String(e.stderr || e.message).trim()}`,
      );
      err.exitCode = EXIT.UNREACHABLE;
      throw err;
    }
    try {
      git(["merge-base", "--is-ancestor", sha, "FETCH_HEAD"]);
      return true;
    } catch (e) {
      if (e.status === 1 || e.status === 128) return false;
      throw e;
    }
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** Whole days from the pin's UTC date (`pinned`, YYYY-MM-DD) to `now`; null if the date does not parse. */
export function daysSince(pinned, now = new Date()) {
  const t = Date.parse(`${pinned}T00:00:00Z`);
  if (Number.isNaN(t)) return null;
  return Math.max(0, Math.floor((now.getTime() - t) / 86400000));
}

/** The one line printed when the pin is a branch commit. */
export function branchPinNote(pin, now = new Date()) {
  const n = daysSince(pin.pinned, now);
  const when =
    n === null
      ? "pin date unknown"
      : `pinned ${pin.pinned}, ${n} day${n === 1 ? "" : "s"} ago`;
  return (
    `sync-canon: NOTE - the pin is a BRANCH commit, not on ${pin.repo} main (${when}); ` +
    `to end the branch pin, push the re-bless to ${pin.repo} main as one commit, then ` +
    `\`node etc/sync-canon.mjs --bump <that sha> --ref main\`.`
  );
}

/**
 * Print the note when the pin is not on main, and write it to the job summary
 * under GitHub Actions. NEVER changes the exit code: a branch pin is the flow
 * SPEC §5 designs, and failing to ask (no network, say) is itself only a note.
 */
function announceIfBranchPin(pin) {
  let onMain;
  try {
    onMain = pinIsOnMain(`https://github.com/${pin.repo}.git`, pin.sha);
  } catch (e) {
    process.stderr.write(
      `sync-canon: NOTE - could not tell whether the pin is on ${pin.repo} main: ${String(e.message).split("\n")[0]}\n`,
    );
    return;
  }
  if (onMain) return;
  const line = branchPinNote(pin);
  process.stderr.write(`${line}\n`);
  if (process.env.GITHUB_STEP_SUMMARY) {
    try {
      appendFileSync(
        process.env.GITHUB_STEP_SUMMARY,
        `### Canon Mirror\n\n${line}\n\n`,
      );
    } catch {
      // A summary that cannot be written is not worth failing a check over.
    }
  }
}

function readIf(p) {
  try {
    return readFileSync(p);
  } catch {
    return null;
  }
}

/**
 * Files under the mirror that git ignores, and which are therefore not part of
 * the mirror at all.
 *
 * `jl4-test` writes a `<stem>.actual` beside every golden it compares, and
 * `.gitignore` has ignored `*.actual` since long before this mirror existed. A
 * raw directory walk counts all sixty of them as EXTRA and fails — MEASURED,
 * the first time the suite was run in this worktree before `--check` was.
 *
 * That failure is the worst kind: it fires only for someone who has just run the
 * tests, never in CI (a fresh checkout has no build output), so the person who
 * sees it is the person least able to believe it, and the fix they would reach
 * for is to stop trusting the check.
 *
 * One `git check-ignore` call for the whole set, not one per file. A repository
 * where git is unavailable degrades to the raw walk rather than throwing,
 * because a mirror check is not the place to fail over a missing tool.
 */
function gitIgnored(paths) {
  if (!paths.length) return new Set();
  try {
    const out = execFileSync("git", ["check-ignore", "--stdin"], {
      cwd: REPO,
      input: paths.map((p) => join(MIRROR, p)).join("\n"),
      encoding: "utf8",
      stdio: ["pipe", "pipe", "ignore"],
    });
    return new Set(
      out
        .split("\n")
        .filter(Boolean)
        .map((abs) => relative(MIRROR, abs)),
    );
  } catch (e) {
    // exit 1 means "none of them are ignored", which is not an error.
    if (e.status === 1) return new Set();
    return new Set();
  }
}

/** Compare the mirror on disk against a plan. */
export function diffMirror(want) {
  const walked = existsSync(MIRROR) ? walk(MIRROR) : [];
  const ignored = gitIgnored(walked);
  const have = walked.filter((rel) => !ignored.has(rel));
  const haveSet = new Set(have);
  const findings = { missing: [], extra: [], differing: [] };
  for (const [rel, srcAbs] of want) {
    if (!haveSet.has(rel)) {
      findings.missing.push(rel);
      continue;
    }
    const a = readIf(join(MIRROR, rel));
    const b = readIf(srcAbs);
    if (!a || !b || !a.equals(b)) findings.differing.push(rel);
  }
  for (const rel of have) {
    // README.md is this repo's own, not canon's: it explains the mirror to a
    // reader who finds it. It is the one file here with no canon counterpart,
    // and exempting it by name keeps `--check` from demanding its deletion.
    if (rel === "README.md") continue;
    if (!want.has(rel)) findings.extra.push(rel);
  }
  return findings;
}

function report(findings) {
  const sources = [...findings.missing, ...findings.extra].concat(
    findings.differing.filter((f) => classify(f) === "source"),
  );
  const goldens = findings.differing.filter((f) => classify(f) === "golden");
  const out = [];
  if (findings.missing.length)
    out.push(
      `MISSING from the mirror (${findings.missing.length}):`,
      ...findings.missing.map((f) => `  ${f}`),
    );
  if (findings.extra.length)
    out.push(
      `EXTRA in the mirror, not in canon at the pin (${findings.extra.length}):`,
      ...findings.extra.map((f) => `  ${f}`),
    );
  const diffSrc = findings.differing.filter((f) => classify(f) === "source");
  if (diffSrc.length)
    out.push(
      `DIFFERING sources (${diffSrc.length}) — the mirror was hand-edited, or the pin moved without a pull:`,
      ...diffSrc.map((f) => `  ${f}`),
    );
  if (goldens.length)
    out.push(
      `DIFFERING goldens (${goldens.length}) — NOT fatal:`,
      ...goldens.map((f) => `  ${f}`),
      `  THIS SCRIPT CANNOT TELL WHY. Two causes produce the identical diff: the`,
      `  compiler's output moved since canon last blessed (ordinary, and the reason the`,
      `  pin exists), or somebody hand-edited the mirror to make a red suite green`,
      `  (which is the thing the mirror is not for). It is non-fatal because treating`,
      `  the first as fatal would block every l4-ide PR on canon's blessing cadence —`,
      `  not because the second has been ruled out. Check the diff before believing it.`,
      `  The legitimate route is: re-bless in canon, then --bump the pin.`,
    );
  return { text: out.join("\n"), fatal: sources.length > 0, goldens };
}

function doPull(pin, canonRoot) {
  const want = plan(canonRoot, pin);
  // The mirror is rewritten, not merged: a file canon dropped must disappear
  // here too, and a merge would leave it behind looking blessed.
  const keptReadme = readIf(join(MIRROR, "README.md"));
  rmSync(MIRROR, { recursive: true, force: true });
  for (const [rel, srcAbs] of want) {
    const dest = join(MIRROR, rel);
    mkdirSync(dirname(dest), { recursive: true });
    cpSync(srcAbs, dest);
  }
  if (keptReadme) writeFileSync(join(MIRROR, "README.md"), keptReadme);
  return want.size;
}

/**
 * Rewrite the pin AS DATA, and prove the write took.
 *
 * It was a regex over the raw text, replacing the FIRST `"sha": "<40hex>"` in
 * the file and never checking it hit the live field. MEASURED: with a sibling
 * object carrying its own `sha` key above `repo`, one bump printed
 * `pin -> <new>` and `mirror rewritten from ...@<OLD>` in the same breath, exit
 * 0, live sha untouched, `--check` clean forever after. Two lines of one command
 * contradicting each other is the worst shape this can fail in, because the
 * second line is the one nobody re-reads.
 *
 * `ref` and `pinned` move WITH the sha. They did not, and it had already gone
 * live once: the first pin bump left `ref` naming a branch the new commit was
 * not on, and `ref`'s only use in code is the failure message that tells
 * somebody where to look for it. A field that travels with the sha has to be
 * written by the code that writes the sha, or it is a stale claim waiting.
 */
export function writePin(sha, ref, path = PIN_PATH) {
  const doc = JSON.parse(readFileSync(path, "utf8"));
  doc.sha = sha;
  doc.pinned = new Date().toISOString().slice(0, 10);
  // An unnamed ref is recorded as null rather than left stale: a reader who
  // sees null knows nothing, a reader who sees the previous branch is misled.
  doc.ref = ref ?? null;
  writeFileSync(path, JSON.stringify(doc, null, 2) + "\n");
  const back = readPin(path);
  if (back.sha !== sha)
    throw new Error(
      `the pin did not take: asked for ${sha}, file now reads ${back.sha}`,
    );
  return back;
}

// ---------------------------------------------------------------- selftest ---
//
// Each case mutates a fake mirror and asserts the finding. The three GM named
// are the three that matter: a hand-edited mirror, a pin moved without a pull,
// and a stale-in-canon golden — and the third must NOT be fatal, which is the
// only one of the three where the interesting assertion is a negative.
function selftest() {
  let bad = 0;
  const ok = (name, cond) => {
    process.stdout.write(`${cond ? "ok  " : "FAIL"} ${name}\n`);
    if (!cond) bad++;
  };

  const root = mkdtempSync(join(tmpdir(), "sync-canon-st-"));
  // Removed on EVERY way out, a crash included: this file's own lesson is that a
  // cleanup after the work is skipped by anything that leaves early.
  process.on("exit", () => {
    try {
      rmSync(root, { recursive: true, force: true });
    } catch {
      // best effort; the temp directory is cleaned eventually
    }
  });
  const canon = join(root, "canon");
  const mk = (p, body) => {
    mkdirSync(dirname(p), { recursive: true });
    writeFileSync(p, body);
  };
  const from = "subjects/x/encodings/legalese";
  mk(join(canon, from, "a.l4"), "A\n");
  mk(join(canon, from, "cases", "c.l4"), "C\n");
  mk(join(canon, from, "tests", "a.golden"), "GA\n");
  mk(join(canon, from, "tests", "c.golden"), "GC\n");
  mk(join(canon, from, "encoding.json"), "{}\n");
  // `.l4`, NOT `.md`: a fixture that plants an extension the allowlist would
  // reject anyway tests nothing. This one fails against the unscoped rule.
  mk(join(canon, from, "report", "big.l4"), "ignored\n");
  mk(join(canon, from, "source", "_fragment.l4"), "ignored\n");
  mk(join(canon, from, "registers", "r.json"), "{}\n");
  // One level only, and JSON only: canon `main` keeps fetched text under
  // registers/source-bundle/, which is source, not a register.
  mk(join(canon, from, "registers", "source-bundle", "t.json"), "ignored\n");
  mk(join(canon, from, "registers", "appendix.txt"), "ignored\n");
  const pin = { repo: "r", sha: "0".repeat(40), blessed: [{ from, to: "x" }] };

  const want = plan(canon, pin);
  ok(
    "the allowlist keeps report/ out of the mirror",
    ![...want.keys()].some((k) => /report/.test(k)),
  );
  ok(
    "registers/*.json IS carried, at the path canon gave it (ruled 2026-09-23)",
    want.has("x/registers/r.json"),
  );
  ok(
    "...but only one level deep, and only .json",
    !want.has("x/registers/source-bundle/t.json") &&
      !want.has("x/registers/appendix.txt") &&
      ![...want.keys()].some((k) => /source-bundle|appendix/.test(k)),
  );
  ok(
    "...including a .l4 inside them — the extension alone does not admit a file",
    !want.has("x/big.l4") && !want.has("x/_fragment.l4"),
  );
  ok(
    "a cases/ file is HOISTED to the directory root, where its golden is",
    want.has("x/c.l4") && !want.has("x/cases/c.l4"),
  );
  ok(
    "and its golden keeps the path canon gave it",
    want.has("x/tests/c.golden"),
  );

  // "mirror hand-edited" — a source difference, fatal.
  {
    const f = { missing: [], extra: [], differing: ["x/a.l4"] };
    const r = report(f);
    ok("a hand-edited SOURCE file is fatal", r.fatal === true);
    ok("and is named in the output", /x\/a\.l4/.test(r.text));
  }
  // "pin moved without pull" — presents as missing/extra, fatal.
  {
    const r = report({
      missing: ["x/new.l4"],
      extra: ["x/gone.l4"],
      differing: [],
    });
    ok("a pin moved without a pull is fatal", r.fatal === true);
    ok(
      "and distinguishes what is missing from what is left over",
      /MISSING/.test(r.text) && /EXTRA/.test(r.text),
    );
  }
  // "canon golden stale" — reported, NOT fatal. The negative is the point.
  {
    const r = report({
      missing: [],
      extra: [],
      differing: ["x/tests/a.golden"],
    });
    ok("a differing GOLDEN is reported", /DIFFERING goldens/.test(r.text));
    ok("...and is NOT fatal", r.fatal === false);
    ok(
      "...and the output says why it is not fatal",
      /would block every l4-ide PR on canon's blessing cadence/.test(r.text),
    );
    ok(
      "...and refuses to claim it knows WHY the golden differs",
      /CANNOT TELL WHY/.test(r.text),
    );
  }
  // A golden and a source differing together: still fatal, both reported.
  {
    const r = report({
      missing: [],
      extra: [],
      differing: ["x/a.l4", "x/tests/a.golden"],
    });
    ok(
      "a golden difference does not mask a source difference",
      r.fatal === true && /DIFFERING goldens/.test(r.text),
    );
  }
  // The hoist must refuse a collision rather than silently drop a file.
  {
    mk(join(canon, from, "cases", "a.l4"), "COLLIDE\n");
    let threw = null;
    try {
      plan(canon, pin);
    } catch (e) {
      threw = e.message;
    }
    ok(
      "a hoist collision is REFUSED",
      threw !== null && /collides/.test(threw),
    );
    ok(
      "and names both sources so the fix is obvious",
      threw !== null && /cases\/a\.l4/.test(threw),
    );
    rmSync(join(canon, from, "cases", "a.l4"));
  }
  // A blessed dir absent at the pin is a loud failure, not an empty mirror.
  {
    let threw = null;
    try {
      plan(canon, { ...pin, blessed: [{ from: "subjects/nope", to: "n" }] });
    } catch (e) {
      threw = e.message;
    }
    ok(
      "a blessed directory missing at the pin fails loudly",
      threw !== null && /not present at the pin/.test(threw),
    );
    ok(
      "and says a shelf SHA can be rebased away",
      threw !== null && /rebased away/.test(threw),
    );
  }
  // The pin file itself is validated.
  {
    const p = join(root, "bad.json");
    writeFileSync(p, JSON.stringify({ sha: "nope", blessed: [{}] }));
    let threw = null;
    try {
      readPin(p);
    } catch (e) {
      threw = e.message;
    }
    ok("a malformed sha is refused", threw !== null && /40 hex/.test(threw));
  }

  // BUILD OUTPUT IN THE MIRROR MUST NOT READ AS A DIFFERENCE. This one runs
  // against the REAL mirror, because what it pins is the interaction between
  // this script and the repository's own .gitignore, and a fake tree would not
  // have one. It writes a single ignored file and removes it in `finally`.
  if (existsSync(MIRROR)) {
    const probe = join(MIRROR, "__selftest_probe.actual");
    try {
      writeFileSync(probe, "build output\n");
      ok(
        "a gitignored .actual beside a golden is NOT an EXTRA file",
        gitIgnored([relative(MIRROR, probe)]).size === 1,
      );
    } finally {
      rmSync(probe, { force: true });
    }
  } else {
    process.stdout.write("skip .actual probe — no mirror on disk\n");
  }

  // writePin edits DATA and verifies. The regex it replaced hit the first
  // `"sha"` in the file, which a sibling key could steal.
  {
    const pf = join(root, "pin.json");
    writeFileSync(
      pf,
      JSON.stringify(
        {
          previous: { sha: "a".repeat(40) },
          repo: "r",
          sha: "b".repeat(40),
          ref: "old/branch",
          pinned: "2000-01-01",
          blessed: [{ from: "f", to: "t" }],
        },
        null,
        2,
      ),
    );
    const back = writePin("c".repeat(40), "new/branch", pf);
    ok(
      "writePin moves the LIVE sha, not a sibling key's",
      back.sha === "c".repeat(40),
    );
    const doc = JSON.parse(readFileSync(pf, "utf8"));
    ok("...leaving the decoy untouched", doc.previous.sha === "a".repeat(40));
    ok("...and moves ref with it", doc.ref === "new/branch");
    ok("...and re-dates `pinned`", doc.pinned !== "2000-01-01");
    writePin("d".repeat(40), null, pf);
    ok(
      "an unnamed ref is recorded NULL, never left stale",
      JSON.parse(readFileSync(pf, "utf8")).ref === null,
    );
  }

  // Paths become filesystem writes, after rmSync(MIRROR). They are validated
  // as rigorously as the sha now.
  for (const bad of ["../../../escaped", "/abs", "a/../../b"]) {
    const pf = join(root, "badpath.json");
    writeFileSync(
      pf,
      JSON.stringify({
        repo: "r",
        sha: "e".repeat(40),
        blessed: [{ from: "f", to: bad }],
      }),
    );
    let threw = null;
    try {
      readPin(pf);
    } catch (e) {
      threw = e.message;
    }
    ok(`a blessed 'to' of '${bad}' is refused`, threw !== null);
  }
  {
    const pf = join(root, "dupto.json");
    writeFileSync(
      pf,
      JSON.stringify({
        repo: "r",
        sha: "e".repeat(40),
        blessed: [
          { from: "a", to: "same" },
          { from: "b", to: "same" },
        ],
      }),
    );
    let threw = null;
    try {
      readPin(pf);
    } catch (e) {
      threw = e.message;
    }
    ok(
      "two blessed entries sharing a 'to' are refused, not merged",
      threw !== null && /share to/.test(threw),
    );
  }

  // A pin on a branch is announced, never refused (SPEC §5 designs it).
  {
    const repo = join(root, "fixture-repo");
    mkdirSync(repo, { recursive: true });
    const g = (args) =>
      execFileSync(
        "git",
        [
          "-c",
          "user.name=t",
          "-c",
          "user.email=t@t",
          "-c",
          "commit.gpgsign=false",
          ...args,
        ],
        { cwd: repo, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] },
      );
    g(["init", "--quiet", "-b", "main"]);
    writeFileSync(join(repo, "f"), "1\n");
    g(["add", "f"]);
    g(["commit", "--quiet", "-m", "one"]);
    const onMain = g(["rev-parse", "HEAD"]).trim();
    g(["switch", "--quiet", "-c", "side"]);
    writeFileSync(join(repo, "f"), "2\n");
    g(["commit", "--quiet", "-am", "on a side branch only"]);
    const onSide = g(["rev-parse", "HEAD"]).trim();
    ok("a commit on main is on main", pinIsOnMain(repo, onMain) === true);
    ok(
      "a commit only on a side branch is NOT on main",
      pinIsOnMain(repo, onSide) === false,
    );
    ok(
      "a sha the repository does not have is NOT on main",
      pinIsOnMain(repo, "1".repeat(40)) === false,
    );
    let threw = null;
    try {
      pinIsOnMain(join(root, "no-such-repo"), onMain);
    } catch (e) {
      threw = e;
    }
    ok(
      "an unreachable repository throws UNREACHABLE; it does not answer 'not on main'",
      threw !== null && threw.exitCode === EXIT.UNREACHABLE,
    );
  }
  ok(
    "daysSince counts whole UTC days",
    daysSince("2026-12-01", new Date("2026-12-03T10:00:00Z")) === 2 &&
      daysSince("2026-12-03", new Date("2026-12-03T23:59:59Z")) === 0,
  );
  ok(
    "daysSince answers null for a date it cannot read, not NaN",
    daysSince("not a date") === null && daysSince(undefined) === null,
  );
  {
    const note = branchPinNote(
      { repo: "o/r", pinned: "2026-12-01" },
      new Date("2026-12-02T08:00:00Z"),
    );
    ok(
      "the branch-pin note is one line naming the pin date, its age and the way out",
      !note.includes("\n") &&
        /BRANCH commit, not on o\/r main/.test(note) &&
        /pinned 2026-12-01, 1 day ago/.test(note) &&
        /--bump <that sha> --ref main/.test(note),
    );
    ok(
      "...and it says 'unknown' rather than 'NaN days' for an unreadable date",
      /pin date unknown/.test(branchPinNote({ repo: "o/r", pinned: "?" })),
    );
  }

  // The CLI must not leave its canon checkout behind. It did, on every run:
  // `process.exit()` inside a `try` skips the `finally` that was meant to remove
  // it (see the CLI block below). Nothing about the run looked wrong -- the exit
  // code and the output were right -- so the only way to see it is to look in
  // the temp directory afterwards, which is what this does.
  //
  // Hermetic: a COPY of this script in a scratch tree (so MIRROR and the pin
  // are the scratch ones), a pin at a local fixture repo (git's `insteadOf`
  // maps https://github.com/ onto it, set through the environment so no config
  // file is touched), and TMPDIR pointed at a directory that starts empty, so
  // anything found there afterwards is this run's.
  {
    const cli = join(root, "cli");
    const gh = join(cli, "gh", "t");
    const work = join(cli, "canon-src");
    const scratchTmp = join(cli, "tmp");
    mkdirSync(join(cli, "etc"), { recursive: true });
    mkdirSync(scratchTmp, { recursive: true });
    mkdirSync(gh, { recursive: true });
    mkdirSync(work, { recursive: true });
    const g = (cwd, args) =>
      execFileSync(
        "git",
        [
          "-c",
          "user.name=t",
          "-c",
          "user.email=t@t",
          "-c",
          "commit.gpgsign=false",
          ...args,
        ],
        { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] },
      );
    const sub = "subjects/x/encodings/legalese";
    mkdirSync(join(work, sub), { recursive: true });
    writeFileSync(join(work, sub, "a.l4"), "A\n");
    writeFileSync(join(work, sub, "encoding.json"), "{}\n");
    g(work, ["init", "--quiet", "-b", "main"]);
    g(work, ["add", "."]);
    g(work, ["commit", "--quiet", "-m", "canon"]);
    const sha = g(work, ["rev-parse", "HEAD"]).trim();
    const bare = join(gh, "canon.git");
    g(cli, ["clone", "--quiet", "--bare", work, bare]);
    // `fetch <sha>` needs this on a server; GitHub has it on for public repos.
    g(bare, ["config", "uploadpack.allowAnySHA1InWant", "true"]);
    g(bare, ["config", "uploadpack.allowFilter", "true"]);
    writeFileSync(
      join(cli, "etc", "canon-pin.json"),
      JSON.stringify({
        repo: "t/canon",
        sha,
        ref: "main",
        pinned: new Date().toISOString().slice(0, 10),
        blessed: [{ from: sub, to: "x" }],
      }),
    );
    const script = join(cli, "etc", "sync-canon.mjs");
    copyFileSync(fileURLToPath(import.meta.url), script);
    const env = { ...process.env, TMPDIR: scratchTmp };
    delete env.GITHUB_STEP_SUMMARY;
    // A contributor's own config must not reach the fixture: a global
    // https->ssh rewrite ties with the rule below, and if it wins the fetch
    // goes to real GitHub.
    env.GIT_CONFIG_GLOBAL = "/dev/null";
    env.GIT_CONFIG_NOSYSTEM = "1";
    env.GIT_TERMINAL_PROMPT = "0";
    env.GIT_CONFIG_COUNT = "1";
    env.GIT_CONFIG_KEY_0 = `url.file://${join(cli, "gh")}/.insteadOf`;
    env.GIT_CONFIG_VALUE_0 = "https://github.com/";
    const runCli = (...args) =>
      spawnSync(process.execPath, [script, ...args], { env, encoding: "utf8" });
    // Everything, not just canon-pin-*: pinIsOnMain's canon-main-* is also made
    // and removed by a --check, and the directory starts empty. It is CLEARED as
    // it is read, so a path that leaks fails its own assertion and not every one
    // after it (a read-only entry needs its mode restored before it can go).
    const leftovers = () => {
      const found = readdirSync(scratchTmp);
      for (const n of found) {
        const d = join(scratchTmp, n);
        spawnSync("chmod", ["-R", "u+w", d]);
        rmSync(d, { recursive: true, force: true });
      }
      return found;
    };

    const pull = runCli("--pull");
    ok(
      "the CLI test ran --pull to completion, so the fetch path was taken",
      pull.status === EXIT.CLEAN && /mirror rewritten/.test(pull.stderr),
    );
    ok(
      "--pull leaves no canon checkout in the temp directory",
      leftovers().length === 0,
    );
    const chk = runCli("--check");
    ok(
      "the CLI test ran --check to a clean exit",
      chk.status === EXIT.CLEAN && /mirror matches/.test(chk.stderr),
    );
    ok(
      "--check (clean) leaves no canon checkout in the temp directory",
      leftovers().length === 0,
    );
    // Guarded: if the pull above failed there is no mirror to edit, and the
    // assertions below should say FAIL, not crash the selftest on a write.
    const mirrored = join(cli, "jl4", "examples", "canon", "x", "a.l4");
    if (existsSync(mirrored)) writeFileSync(mirrored, "EDITED\n");
    const bad1 = runCli("--check");
    ok(
      "the CLI test ran --check to a finding",
      bad1.status === EXIT.FINDING && /DIFFERING sources/.test(bad1.stderr),
    );
    ok(
      "--check (finding) leaves no canon checkout in the temp directory",
      leftovers().length === 0,
    );
    const bump = runCli("--bump", sha, "--ref", "main");
    ok(
      "the CLI test ran --bump to completion",
      bump.status === EXIT.CLEAN && /mirror rewritten/.test(bump.stderr),
    );
    ok(
      "--bump leaves no canon checkout in the temp directory",
      leftovers().length === 0,
    );
    // A removal that FAILS must not turn a good run into a crash. A `git` shim
    // plants a read-only directory in the clone after `checkout`, so removing the
    // clone throws. Skipped where it cannot fail: root ignores the mode bits, and
    // there is no chmod on Windows.
    if (process.platform !== "win32" && process.getuid?.() !== 0) {
      const shimDir = join(cli, "shim");
      mkdirSync(shimDir, { recursive: true });
      const realGit = execFileSync("sh", ["-c", "command -v git"], {
        encoding: "utf8",
      }).trim();
      const shim = join(shimDir, "git");
      writeFileSync(
        shim,
        `#!/bin/sh\n"${realGit}" "$@"\nrc=$?\n` +
          `if [ "$rc" = 0 ] && [ "$1" = checkout ]; then mkdir -p ro && : > ro/f && chmod 555 ro; fi\n` +
          `exit $rc\n`,
      );
      chmodSync(shim, 0o755);
      const shimmed = spawnSync(process.execPath, [script, "--check"], {
        env: { ...env, PATH: `${shimDir}:${env.PATH}` },
        encoding: "utf8",
      });
      ok(
        "a removal that fails keeps the run's own result and exit code, and says so",
        shimmed.status === EXIT.CLEAN &&
          /mirror matches/.test(shimmed.stderr) &&
          /NOTE - could not remove/.test(shimmed.stderr),
      );
      leftovers(); // the clone it could not remove: expected here, cleared for the next case
    }
    // The catch: canon at the pin has no such blessed directory, so plan() throws.
    const pinFile = join(cli, "etc", "canon-pin.json");
    const doc = JSON.parse(readFileSync(pinFile, "utf8"));
    doc.blessed = [{ from: "no/such/dir", to: "x" }];
    writeFileSync(pinFile, JSON.stringify(doc));
    const thrown = runCli("--check");
    ok(
      "the CLI test ran --check into the catch (a blessed directory canon does not have)",
      thrown.status === EXIT.FINDING &&
        /^sync-canon: blessed directory is not present at the pin: no\/such\/dir/m.test(
          thrown.stderr,
        ),
    );
    ok(
      "the catch leaves no canon checkout in the temp directory",
      leftovers().length === 0,
    );
  }

  // The entry-point guard. The check it replaced did nothing, silently and with
  // exit 0, for a path with a space or a `#` in it and for any path through a
  // symlink: no output and no work, `--check` and `--selftest` included. A bogus
  // mode is the probe, because the usage check runs before anything is read or
  // fetched: a run that got that far exits 2 with the usage line, and one that
  // did not exits 0 with nothing. Each case runs a COPY of this script by the
  // path under test.
  {
    // A real path, so that each case differs from the control in one way only
    // (the temp directory itself can be behind a symlink: /var on macOS).
    const guardDir = join(realpathSync(root), "guard");
    const place = (...parts) => {
      const dest = join(guardDir, ...parts);
      mkdirSync(dirname(dest), { recursive: true });
      copyFileSync(fileURLToPath(import.meta.url), dest);
      return dest;
    };
    const run = (script, flags = []) =>
      spawnSync(process.execPath, [...flags, script, "--nonsense"], {
        encoding: "utf8",
      });
    const reachedUsage = (r) =>
      r.status === EXIT.USAGE &&
      /^usage: sync-canon\.mjs --check/m.test(r.stderr);
    // For the import cases: the CLI did not run (it would have exited 2 with the
    // usage line) and nothing crashed. stderr need not be empty: a debugger
    // banner from NODE_OPTIONS=--inspect lands there.
    const notRun = (r) => r.status === EXIT.CLEAN && !/usage:/.test(r.stderr);
    const plainScript = place("plain", "sync-canon.mjs");

    ok(
      "the CLI runs from a plain path (the control for the cases below)",
      reachedUsage(run(plainScript)),
    );
    ok(
      "...from a path with a space in it",
      reachedUsage(run(place("a b", "sync-canon.mjs"))),
    );
    ok(
      "...from a path with a '#', a '%' and a non-ASCII letter in it",
      reachedUsage(run(place("x#1%é", "sync-canon.mjs"))),
    );
    // Linux CI's temp directory is not a symlink, so make the symlinks here.
    // Where they cannot be made (Windows without the privilege) say so, not
    // silence; any other error is a real failure and is not swallowed.
    let linked = true;
    try {
      symlinkSync(dirname(plainScript), join(guardDir, "link"), "dir");
      symlinkSync(plainScript, join(guardDir, "alias.mjs"));
    } catch (e) {
      if (!["EPERM", "EACCES", "ENOSYS"].includes(e.code)) throw e;
      linked = false;
      process.stdout.write(`skip the symlink cases: ${e.code}\n`);
    }
    if (linked) {
      const viaLink = join(guardDir, "link", "sync-canon.mjs");
      ok("...through a symlinked directory", reachedUsage(run(viaLink)));
      ok(
        "...through a symlink to the file",
        reachedUsage(run(join(guardDir, "alias.mjs"))),
      );
      // With this flag import.meta.url keeps the symlink, as argv[1] always does
      // (Node only makes it absolute), so a check that realpaths only ONE side
      // compares a real path with a symlink and fails here.
      ok(
        "...through a symlinked directory, under --preserve-symlinks-main",
        reachedUsage(run(viaLink, ["--preserve-symlinks-main"])),
      );
    }
    // The other direction: imported, it must not run.
    writeFileSync(
      join(guardDir, "importer.mjs"),
      `import "./plain/sync-canon.mjs";\n`,
    );
    ok(
      "imported from another script, it does not run the CLI",
      notRun(
        spawnSync(process.execPath, [join(guardDir, "importer.mjs")], {
          encoding: "utf8",
        }),
      ),
    );
    // `node -e` has no argv[1]: a guard that reads it unguarded crashes the import.
    ok(
      "imported under `node -e` (no argv[1]), it neither runs the CLI nor crashes",
      notRun(
        spawnSync(
          process.execPath,
          [
            "--input-type=module",
            "-e",
            `await import("./plain/sync-canon.mjs")`,
          ],
          { cwd: guardDir, encoding: "utf8" },
        ),
      ),
    );
  }

  rmSync(root, { recursive: true, force: true });
  process.stdout.write(
    bad
      ? `\nsync-canon selftest: ${bad} FAILED\n`
      : `\nsync-canon selftest: all checks passed\n`,
  );
  return bad ? EXIT.FINDING : EXIT.CLEAN;
}

// -------------------------------------------------------------------- CLI ---
// Is this file the program being run, or a module somebody imported? Both sides
// are made real paths and compared as paths. The check this replaced,
// `import.meta.url === \`file://${process.argv[1]}\``, set a percent-encoded URL
// of the REAL path against the path as typed, so a path with a space or a `#` in
// it, or any path through a symlink (macOS's /tmp and /var are two), made the
// whole CLI do nothing: no output, exit 0, `--check` and `--selftest` included.
// Anything that cannot be resolved (no argv[1] under `node -e`, a path that does
// not exist) counts as "not the entry point", as it did before. The one
// difference is a script moved after it was loaded, which only a loader hook can
// do: then this says "not the entry point" too, silently.
function isEntryPoint() {
  try {
    return (
      realpathSync(process.argv[1]) ===
      realpathSync(fileURLToPath(import.meta.url))
    );
  } catch {
    return false;
  }
}

if (isEntryPoint()) {
  const argv = process.argv.slice(2);
  const mode = argv[0];
  if (mode === "--selftest") process.exit(selftest());

  if (!["--check", "--pull", "--bump"].includes(mode)) {
    process.stderr.write(
      "usage: sync-canon.mjs --check | --pull | --bump <sha> | --selftest\n",
    );
    process.exit(EXIT.USAGE);
  }

  let pin;
  try {
    pin = readPin();
  } catch (e) {
    process.stderr.write(`sync-canon: ${e.message}\n`);
    process.exit(EXIT.USAGE);
  }

  // The pin file is written AFTER the fetch succeeds, not before. Writing first
  // left a mutated, TRACKED file behind on every failed fetch -- measured: a bad
  // sha printed "pin -> 1111...", failed with "not our ref", and exited non-zero
  // with the bogus sha still on disk.
  let bumpTo = null;
  let bumpRef = null;
  if (mode === "--bump") {
    bumpTo = argv[1];
    if (!/^[0-9a-f]{40}$/.test(bumpTo ?? "")) {
      process.stderr.write("sync-canon: --bump needs a 40-hex sha\n");
      process.exit(EXIT.USAGE);
    }
    const ri = argv.indexOf("--ref");
    bumpRef = ri >= 0 ? (argv[ri + 1] ?? null) : null;
    if (!bumpRef)
      process.stderr.write(
        "sync-canon: NOTE - no --ref given, so 'ref' will be recorded as null.\n" +
          `  Pass --ref <branch> to say where ${bumpTo.slice(0, 12)} lives; a stale ref is worse than none.\n`,
      );
    pin = { ...pin, sha: bumpTo }; // fetch at the NEW sha
  }

  let canonRoot;
  try {
    canonRoot = fetchCanon(pin);
  } catch (e) {
    process.stderr.write(`sync-canon: ${e.message}\n`);
    process.exit(e.exitCode ?? EXIT.FINDING);
  }

  // THE WORK RETURNS ITS EXIT CODE; `process.exit` IS CALLED ONCE, AFTER THE
  // `finally`. `process.exit()` ends the process on the spot and does not unwind
  // the stack, so a `finally` around it never runs. The cleanup below used to
  // sit in a `finally` whose `try` left through `process.exit(...)` on every
  // path (--check, --pull, --bump, and the catch), so it ran on none of them:
  // each run left its depth-1 checkout of canon behind in the temp directory.
  // Nothing failed and the exit code was right, which is why it went unseen
  // until a disk filled.
  const code = (() => {
    try {
      if (mode === "--check") {
        const findings = diffMirror(plan(canonRoot, pin));
        const r = report(findings);
        if (r.text) process.stderr.write(r.text + "\n");
        if (r.fatal) {
          process.stderr.write(
            `\nsync-canon: the mirror does not match ${pin.repo}@${pin.sha.slice(0, 12)}.\n` +
              `  Do not fix this by editing jl4/examples/canon/ — it is a copy.\n` +
              `  Edit in canon and \`node etc/sync-canon.mjs --bump <sha>\`, or \`--pull\` if the pin is right.\n`,
          );
          return EXIT.FINDING;
        }
        process.stderr.write(
          r.goldens.length
            ? `sync-canon: sources match ${pin.repo}@${pin.sha.slice(0, 12)}; ` +
                `${r.goldens.length} golden(s) DIFFER (listed above, not fatal)\n`
            : `sync-canon: mirror matches ${pin.repo}@${pin.sha.slice(0, 12)}\n`,
        );
        announceIfBranchPin(pin);
        return EXIT.CLEAN;
      }
      if (bumpTo !== null) writePin(bumpTo, bumpRef);
      const n = doPull(pin, canonRoot);
      process.stderr.write(
        `sync-canon: mirror rewritten from ${pin.repo}@${pin.sha.slice(0, 12)} — ${n} file(s)\n`,
      );
      if (bumpTo !== null) announceIfBranchPin(readPin());
      return EXIT.CLEAN;
    } catch (e) {
      process.stderr.write(`sync-canon: ${e.message}\n`);
      return EXIT.FINDING;
    } finally {
      // Best effort. This runs after the work succeeded or failed, and a
      // removal that throws (a read-only file inside the clone, say) must not
      // replace that result with a stack trace and exit 1.
      try {
        rmSync(canonRoot, { recursive: true, force: true });
      } catch (e) {
        process.stderr.write(
          `sync-canon: NOTE - could not remove ${canonRoot}: ${e.message}\n`,
        );
      }
    }
  })();
  process.exit(code);
}
