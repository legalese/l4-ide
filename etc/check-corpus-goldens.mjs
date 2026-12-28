#!/usr/bin/env node
// Every .l4 that jl4-test walks must ship its goldens in the same commit.
//
// Twice now a corpus has landed on `unstable` with its .l4 and without its
// `tests/` directory, turning the whole golden suite red for everyone: the BNA
// (repaired by PR #202) and the Jersey charities cleanroom (PR #212). Both times
// the offending PR's own CI was GREEN, because the paths filter that decides
// whether the Haskell job runs does not fire on a `.l4` under `examples/`. The
// failure therefore appears first on somebody else's branch, which is the worst
// possible place to discover it.
//
// This check needs no build, no GHC and no filter, so it runs on every event and
// fails the PR that introduces the gap rather than the next one to come along.
//
// The rule mirrors jl4/tests/Main.hs: every file its `globDir1 (compile "…")`
// lines pick up has goldens, each written to `<dir>/tests/<stem>.<suffix>`.
// GLOBS below holds those patterns as Main.hs writes them, and the script reads
// Main.hs and refuses to run when the two lists differ in either direction, so a
// glob added there and not here (or the reverse) is a loud failure, not a hole.
// A glob is matched the way Haskell's `globDir1` does: `**` stands for any number
// of directories, including none and including a directory named `tests`, and `*`
// stays inside one path segment. A `.l4` inside a `tests/` directory is therefore
// a corpus file, and its goldens sit in `tests/tests/` (legalese/l4-ide#963).
//
//   node etc/check-corpus-goldens.mjs              check this checkout
//   node etc/check-corpus-goldens.mjs --selftest   show that the check can fail
//   node etc/check-corpus-goldens.mjs --list      print every corpus file it checks, one a line
//
// Exit 0: every golden is present. 1: a golden is missing. 2: this script and
// Main.hs disagree, or a glob matched nothing (a glob that matches nothing passes
// every check it makes, which is why Main.hs asserts the same thing).

import {
  readdirSync,
  readFileSync,
  existsSync,
  statSync,
  realpathSync,
  mkdirSync,
  writeFileSync,
  rmSync,
  symlinkSync,
  mkdtempSync,
} from "node:fs";
import { join, dirname, basename, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { tmpdir } from "node:os";

const here = dirname(fileURLToPath(import.meta.url));

// The four goldens `tests` in Main.hs writes for each file it is handed.
const FOUR = ["golden", "ep.golden", "nlg.golden", "schema.golden"];

// One entry per `globDir1` in jl4/tests/Main.hs. `base` says what the pattern is
// relative to: "examples" is jl4/examples (Main.hs's `examplesRoot`), "libraries"
// is jl4-core/libraries (`dataDirCore </> "libraries"`). `suffixes` are the golden
// files each match must have in its own `tests/` directory.
const GLOBS = [
  { label: "ok", base: "examples", glob: "ok/**/*.l4", suffixes: FOUR },
  { label: "libraries", base: "libraries", glob: "*.l4", suffixes: FOUR },
  {
    // The "rendered documents" block also reads every legal file.
    label: "legal",
    base: "examples",
    glob: "legal/**/*.l4",
    suffixes: [...FOUR, "render.golden"],
  },
  {
    // The vendored canon mirror: a copy of legalese/canon at etc/canon-pin.json's
    // SHA. A missing golden here is fixed in canon and pulled, not written by hand.
    label: "canon",
    base: "examples",
    glob: "canon/**/*.l4",
    suffixes: FOUR,
  },
  {
    label: "tc-fails",
    base: "examples",
    glob: "not-ok/tc/**/*.l4",
    suffixes: FOUR,
  },
  {
    label: "nlg-fails",
    base: "examples",
    glob: "not-ok/nlg/**/*.l4",
    suffixes: FOUR,
  },
  {
    // The two LSP globs have their own golden, one file each: SemanticTokens.hs
    // and Hover.hs.
    label: "semantic-tokens",
    base: "examples",
    glob: "lsp/semantic-tokens/**/*.l4",
    suffixes: ["golden"],
  },
  {
    label: "hover",
    base: "examples",
    glob: "lsp/hover/**/*.l4",
    suffixes: ["hover.golden"],
  },
  {
    // What the Ontology view draws; `jl4OntologyGolden` in Main.hs.
    label: "ontology",
    base: "examples",
    glob: "ontology/*.l4",
    suffixes: ["ontology.golden"],
  },
  {
    // Only the importer is globbed; the library it imports has to sit beside it
    // (imports resolve importer-relative) and is deliberately in no glob, so it
    // ships no goldens. See Main.hs's "import refusal" describe.
    label: "import-refusal",
    base: "examples",
    glob: "not-ok/import/*-refused.l4",
    suffixes: FOUR,
  },
  {
    // The unresolvable-IMPORT fixtures (smucclaw/l4-ide#971): its own glob for
    // the same reason, since everything else in there is either an importer
    // meant to fail or a library deliberately in no glob at all.
    label: "import-unresolved",
    base: "examples",
    glob: "not-ok/import/unresolved-*.l4",
    suffixes: FOUR,
  },
];

// `globDir1 (compile "…") <base>` lines in Main.hs that are not a corpus: the
// block that reads every golden already written.
const NOT_A_CORPUS = new Set(["**/*.golden"]);

const BASES = (root) => ({
  examples: join(root, "jl4", "examples"),
  libraries: join(root, "jl4-core", "libraries"),
});

// "ok/**/*.l4" -> a regexp for the path relative to the base, `/`-separated.
function globToRegExp(glob) {
  const parts = glob.split("/");
  let re = "^";
  parts.forEach((seg, i) => {
    const last = i === parts.length - 1;
    if (seg === "**") {
      re += "(?:[^/]+/)*";
    } else {
      re +=
        seg
          .split("*")
          .map((s) => s.replace(/[.+?^${}()|[\]\\]/g, "\\$&"))
          .join("[^/]*") + (last ? "" : "/");
    }
  });
  return new RegExp(re + "$");
}

// The directory a glob starts in: its segments up to the first one with a `*`.
function literalPrefix(glob) {
  const out = [];
  for (const seg of glob.split("/").slice(0, -1)) {
    if (seg.includes("*")) break;
    out.push(seg);
  }
  return out;
}

// Every .l4 under `dir`, as a `/`-separated path relative to `dir`. Descends into
// everything, `tests` included, follows a symlink to a directory as globDir1's
// doesDirectoryExist does (each real directory once, so a cycle ends), and skips
// dot-FILES as `*` does. It does not skip dot-directories: Haskell's Glob skips
// only some of them, which was read from its source and not run, and demanding
// goldens for a file the suite turns out not to walk is a loud failure that is
// mended by moving the file, where skipping one it does walk is a silent hole.
function allL4(dir, prefix = "", out = [], seen = new Set()) {
  const real = realpathSync(dir);
  if (seen.has(real)) return out;
  seen.add(real);
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const rel = prefix + entry.name;
    const full = join(dir, entry.name);
    let isDir = entry.isDirectory();
    if (entry.isSymbolicLink()) {
      try {
        isDir = statSync(full).isDirectory();
      } catch {
        isDir = false; // a dangling link
      }
    }
    if (isDir) allL4(full, rel + "/", out, seen);
    else if (entry.name.endsWith(".l4") && !entry.name.startsWith("."))
      out.push(rel);
  }
  return out;
}

// Haskell source without its comments: `--` to the end of the line, and `{- -}`
// blocks. (A glob pattern holds neither, so a string is never cut.)
function withoutHaskellComments(src) {
  return src.replace(/\{-[\s\S]*?-\}/g, "").replace(/--.*$/gm, "");
}

// The `globDir1` calls of Main.hs, as {glob, base}; or an error text when the
// file holds a glob call written in a shape this script does not read, which would
// otherwise be a corpus it never learns of.
function mainGlobs(root) {
  const path = join(root, "jl4", "tests", "Main.hs");
  if (!existsSync(path))
    return { error: `${relative(root, path)} does not exist` };
  const src = withoutHaskellComments(readFileSync(path, "utf8"));
  const re =
    /globDir1\s+\(compile\s+"([^"]+)"\)\s+(examplesRoot|\(dataDirCore\s+<\/>\s+"libraries"\))/g;
  const all = [...src.matchAll(re)];
  // any call of a glob function, and any pattern handed to `compile`, must be one
  // of those just read
  const calls = (src.match(/\bglobDir\w*/g) ?? []).length;
  const patterns = (src.match(/\bcompile\s+"/g) ?? []).length;
  if (calls !== all.length || patterns !== all.length)
    return {
      error:
        `${relative(root, path)} has ${calls} glob call(s) and ${patterns} compiled pattern(s), and this script reads ${all.length} globDir1 call(s): ` +
        `a corpus is globbed in a shape the pattern in etc/check-corpus-goldens.mjs does not match. Teach the pattern, do not skip the call.`,
    };
  const found = all
    .filter((m) => !NOT_A_CORPUS.has(m[1]))
    .map((m) => ({
      glob: m[1],
      base: m[2] === "examplesRoot" ? "examples" : "libraries",
    }));
  return { found };
}

// The golden suffixes the Haskell tests write: every `goldenFile = ... -<.> "x"`
// of the three files that have one for the corpus. Read apart from GLOBS so that a
// suffix added in Haskell and not demanded here, or the reverse, is loud.
const GOLDEN_FILES = ["Main.hs", "Hover.hs", "SemanticTokens.hs"];
function harnessSuffixes(root) {
  const out = new Set();
  for (const f of GOLDEN_FILES) {
    const path = join(root, "jl4", "tests", f);
    if (!existsSync(path))
      return { error: `${relative(root, path)} does not exist` };
    const src = withoutHaskellComments(readFileSync(path, "utf8"));
    for (const m of src.matchAll(/goldenFile\s*=[^\n]*-<\.>\s*"([^"]+)"/g))
      out.add(m[1]);
  }
  return { found: out };
}

// Run the whole check on a checkout. Returns {status, lines, checked}; prints nothing.
function check(root, { list = false } = {}) {
  const lines = [];
  const bases = BASES(root);
  const main = mainGlobs(root);
  if (main.error)
    return {
      status: 2,
      lines: [`check-corpus-goldens: ${main.error}`],
      checked: 0,
    };

  const key = (g) => `${g.base}:${g.glob}`;
  const mine = new Set(GLOBS.map(key));
  const theirs = new Set(main.found.map(key));
  const onlyMain = [...theirs].filter((k) => !mine.has(k));
  const onlyMine = [...mine].filter((k) => !theirs.has(k));
  if (onlyMain.length || onlyMine.length) {
    for (const k of onlyMain)
      lines.push(`  in jl4/tests/Main.hs and not in GLOBS: ${k}`);
    for (const k of onlyMine)
      lines.push(`  in GLOBS and not in jl4/tests/Main.hs: ${k}`);
    return {
      status: 2,
      lines: [
        `check-corpus-goldens: this script's GLOBS and the globDir1 calls of jl4/tests/Main.hs have drifted apart.`,
        ...lines,
        `Make the same change in both (AGENTS.md §3.1). Do not delete the check.`,
      ],
      checked: 0,
    };
  }

  const harness = harnessSuffixes(root);
  if (harness.error)
    return {
      status: 2,
      lines: [`check-corpus-goldens: ${harness.error}`],
      checked: 0,
    };
  const demanded = new Set(GLOBS.flatMap((g) => g.suffixes));
  const notDemanded = [...harness.found].filter((x) => !demanded.has(x));
  const notWritten = [...demanded].filter((x) => !harness.found.has(x));
  if (notDemanded.length || notWritten.length)
    return {
      status: 2,
      lines: [
        `check-corpus-goldens: the golden suffixes this script demands and the \`goldenFile\` lines of jl4/tests/{${GOLDEN_FILES.join(",")}} have drifted apart.`,
        ...notDemanded.map(
          (x) => `  written by the tests and demanded by no glob: .${x}`,
        ),
        ...notWritten.map(
          (x) => `  demanded here and written by no test: .${x}`,
        ),
        `A suffix a corpus file's goldens need belongs in GLOBS; one for a file no corpus glob walks belongs in neither.`,
      ],
      checked: 0,
    };

  const missing = [];
  const listed = [];
  let checked = 0;
  const counts = [];
  for (const g of GLOBS) {
    const baseDir = bases[g.base];
    const startDir = join(baseDir, ...literalPrefix(g.glob));
    if (!existsSync(startDir) || !statSync(startDir).isDirectory())
      return {
        status: 2,
        lines: [
          `check-corpus-goldens: ${relative(root, startDir)} does not exist, so the "${g.label}" glob ` +
            `(${g.glob}) matches nothing. Either the tree moved or this script has drifted from jl4/tests/Main.hs.`,
        ],
        checked,
      };
    const re = globToRegExp(g.glob);
    const files = allL4(baseDir).filter((p) => re.test(p));
    if (files.length === 0)
      return {
        status: 2,
        lines: [
          `check-corpus-goldens: the "${g.label}" glob (${g.glob}) matched no .l4 files. A glob that ` +
            `matches nothing passes every check it makes, which is why Main.hs asserts the same thing.`,
        ],
        checked,
      };
    counts.push(`${g.label} ${files.length}`);
    for (const rel of files) {
      checked++;
      const file = join(baseDir, rel);
      listed.push(relative(root, file));
      const stem = basename(file, ".l4");
      const absent = g.suffixes
        .map((s) => join(dirname(file), "tests", `${stem}.${s}`))
        .filter((p) => !existsSync(p));
      if (absent.length) missing.push({ file, absent });
    }
  }

  if (list) return { status: 0, lines: listed, checked };
  if (missing.length) {
    lines.push(
      `check-corpus-goldens: ${missing.length} corpus file(s) have no goldens, so the golden suite is\n` +
        `red for everyone the moment this lands. jl4-test writes each file's goldens into <dir>/tests/.\n`,
    );
    for (const { file, absent } of missing) {
      lines.push(`  ${relative(root, file)}`);
      for (const p of absent) lines.push(`      missing: ${relative(root, p)}`);
    }
    lines.push(
      `\nTo generate them: run \`cabal test jl4-test\` once (it creates each golden and fails,\n` +
        `because failFirstTime is True), then run it again to prove the goldens hold, then commit\n` +
        `only the .golden files — .actual is gitignored. Read the new goldens before committing:\n` +
        `blessing output you have not looked at is how a wrong answer becomes the expected answer.`,
    );
    return { status: 1, lines, checked };
  }
  lines.push(
    `check-corpus-goldens: ${checked} corpus file(s) in ${GLOBS.length} globs, every golden present (${counts.join(", ")})`,
  );
  return { status: 0, lines, checked };
}

// ---------------------------------------------------------------------------
// --selftest: a green check means nothing until something has shown it can go red.
// Builds small checkouts in a temporary directory (removed before it returns, so
// nothing is left in /tmp), and runs `check` on each.

function sampleFor(g) {
  return g.glob.replace(/\*\*\//g, "").replace(/\*/g, "x");
}

function writeCheckout(
  root,
  { dropGolden, skipRoot, strays, mainEdit, after } = {},
) {
  const bases = BASES(root);
  mkdirSync(join(root, "jl4", "tests"), { recursive: true });
  const calls = GLOBS.map(
    (g, i) =>
      `  f${i} <- sort <$> globDir1 (compile "${g.glob}") ` +
      (g.base === "examples"
        ? "examplesRoot"
        : `(dataDirCore </> "libraries")`),
  );
  calls.push(
    `  goldens <- sort <$> globDir1 (compile "**/*.golden") examplesRoot`,
  );
  // the golden each kind of test writes: hover and semantic tokens from their
  // own files, the rest from Main.hs
  const goldenLines = (suffixes) =>
    suffixes
      .map((x) => `      , goldenFile = dir </> takeFileName f -<.> "${x}"`)
      .join("\n");
  const all = [...new Set(GLOBS.flatMap((g) => g.suffixes))];
  const own = { "Hover.hs": ["hover.golden"], "SemanticTokens.hs": ["golden"] };
  const mainText =
    calls.join("\n") +
    "\n" +
    goldenLines(all.filter((x) => x !== "hover.golden")) +
    "\n";
  writeFileSync(
    join(root, "jl4", "tests", "Main.hs"),
    mainEdit ? mainEdit(mainText) : mainText,
  );
  for (const [f, sx] of Object.entries(own))
    writeFileSync(join(root, "jl4", "tests", f), goldenLines(sx) + "\n");
  const put = (base, rel, suffixes) => {
    const file = join(bases[base], rel);
    mkdirSync(dirname(file), { recursive: true });
    writeFileSync(file, "");
    for (const s of suffixes) {
      const gold = join(
        dirname(file),
        "tests",
        `${basename(file, ".l4")}.${s}`,
      );
      if (dropGolden && gold === join(root, dropGolden)) continue;
      mkdirSync(dirname(gold), { recursive: true });
      writeFileSync(gold, "");
    }
  };
  for (const g of GLOBS) {
    if (g.label === skipRoot) {
      mkdirSync(join(bases[g.base], ...literalPrefix(g.glob)), {
        recursive: true,
      });
      continue;
    }
    put(g.base, sampleFor(g), g.suffixes);
  }
  for (const s of strays ?? []) put(s.base, s.rel, s.suffixes);
  if (after) after(root, bases, put);
}

function selftest() {
  const root = mkdtempSync(join(tmpdir(), "check-corpus-goldens-"));
  const cases = [];
  const expect = (name, opts, status, mention) => {
    const dir = join(root, String(cases.length));
    writeCheckout(dir, opts);
    const r = check(dir);
    const text = r.lines.join("\n");
    const ok = r.status === status && (!mention || text.includes(mention));
    cases.push({ name, ok, got: r.status, want: status, text });
  };
  const legal = GLOBS.find((g) => g.label === "legal");
  const stray = (rel, suffixes = []) => ({
    strays: [{ base: "examples", rel, suffixes }],
  });
  const minus = (line) => (t) =>
    t
      .split("\n")
      .filter((l) => !l.includes(line))
      .join("\n");
  try {
    expect("a complete checkout passes", {}, 0);
    expect(
      "a .l4 outside every glob needs no golden",
      stray("lsp/other/x.l4"),
      0,
    );
    expect(
      "a missing golden is reported",
      { dropGolden: "jl4/examples/ok/tests/x.nlg.golden" },
      1,
      "ok/tests/x.nlg.golden",
    );
    expect(
      "a .l4 inside a tests/ directory with no goldens is reported (#963)",
      stray("legal/tests/stray.l4"),
      1,
      "legal/tests/stray.l4",
    );
    expect(
      "a .l4 inside a tests/ directory with its goldens in tests/tests/ passes",
      stray("legal/tests/stray.l4", legal.suffixes),
      0,
    );
    expect(
      "a .l4 several directories down is reached by **",
      stray("ok/a/b/c/stray.l4"),
      1,
      "ok/a/b/c/stray.l4",
    );
    expect(
      "* stays inside one segment: ontology/*.l4 does not reach ontology/sub/",
      stray("ontology/sub/stray.l4"),
      0,
    );
    expect("a dot-file is not a corpus file", stray("ok/.stray.l4"), 0);
    expect(
      "a .l4 in a dot-directory is demanded, the loud side of what Glob does",
      stray("ok/.hidden/stray.l4"),
      1,
      "ok/.hidden/stray.l4",
    );
    expect(
      "a symlink to a directory is followed",
      {
        after: (root, bases) => {
          const real = join(root, "elsewhere");
          mkdirSync(real, { recursive: true });
          writeFileSync(join(real, "linked.l4"), "");
          symlinkSync(real, join(bases.examples, "ok", "link"));
        },
      },
      1,
      "ok/link/linked.l4",
    );
    expect(
      "a legal file without its rendered document is reported",
      { dropGolden: "jl4/examples/legal/tests/x.render.golden" },
      1,
      "x.render.golden",
    );
    expect(
      "an ontology file without its golden is reported",
      { dropGolden: "jl4/examples/ontology/tests/x.ontology.golden" },
      1,
      "x.ontology.golden",
    );
    expect(
      "a hover file without its golden is reported",
      { dropGolden: "jl4/examples/lsp/hover/tests/x.hover.golden" },
      1,
      "x.hover.golden",
    );
    expect(
      "a glob in Main.hs that the script does not list is a drift (exit 2)",
      {
        mainEdit: (t) =>
          t.replace(
            "  goldens <-",
            '  extra <- sort <$> globDir1 (compile "newcorpus/**/*.l4") examplesRoot\n  goldens <-',
          ),
      },
      2,
      "newcorpus/**/*.l4",
    );
    expect(
      "a glob the script lists and Main.hs does not is a drift (exit 2)",
      { mainEdit: minus('compile "ontology/*.l4"') },
      2,
      "ontology/*.l4",
    );
    expect(
      "a glob call in a shape the script cannot read is exit 2",
      {
        mainEdit: (t) =>
          t + '  other <- globDir [compile "newcorpus/*.l4"] examplesRoot\n',
      },
      2,
      "does not match",
    );
    expect(
      "a comment that mentions globDir1 is not a call",
      { mainEdit: (t) => '-- see globDir1 (compile "x") below\n' + t },
      0,
    );
    expect(
      "a call split over two lines is read",
      {
        mainEdit: (t) =>
          t.replace(
            '(compile "ok/**/*.l4") examplesRoot',
            '\n    (compile "ok/**/*.l4")\n    examplesRoot',
          ),
      },
      0,
    );
    expect(
      "a glob commented out of Main.hs is a drift (exit 2)",
      {
        mainEdit: (t) =>
          t.replace(
            '  f8 <- sort <$> globDir1 (compile "ontology/*.l4")',
            '  -- f8 <- sort <$> globDir1 (compile "ontology/*.l4")',
          ),
      },
      2,
      "ontology/*.l4",
    );
    expect(
      "a golden suffix the tests write and no glob demands is exit 2",
      {
        mainEdit: (t) =>
          t +
          '      , goldenFile = dir </> takeFileName f -<.> "bogus.golden"\n',
      },
      2,
      ".bogus.golden",
    );
    expect(
      "a golden suffix a glob demands and no test writes is exit 2",
      { mainEdit: minus('"schema.golden"') },
      2,
      ".schema.golden",
    );
    expect(
      "a glob that matches nothing is exit 2",
      { skipRoot: "ontology" },
      2,
      "ontology",
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
  let bad = 0;
  for (const c of cases) {
    console.log(
      `${c.ok ? "ok  " : "FAIL"} ${c.name}${c.ok ? "" : ` (exit ${c.got}, wanted ${c.want})\n${c.text}`}`,
    );
    if (!c.ok) bad++;
  }
  console.log(
    bad
      ? `check-corpus-goldens --selftest: ${bad} of ${cases.length} cases failed`
      : `check-corpus-goldens --selftest: ${cases.length} cases, the check goes red where it should`,
  );
  return bad ? 1 : 0;
}

const known = new Set(["--selftest", "--list"]);
const unknown = process.argv.slice(2).filter((a) => !known.has(a));
if (unknown.length) {
  console.error(
    `check-corpus-goldens: unknown argument ${unknown.join(" ")} (see the top of etc/check-corpus-goldens.mjs)`,
  );
  process.exit(2);
}
if (process.argv.includes("--selftest")) {
  process.exit(selftest());
}
const result = check(join(here, ".."), {
  list: process.argv.includes("--list"),
});
for (const l of result.lines)
  (result.status === 0 ? console.log : console.error)(l);
process.exit(result.status);
