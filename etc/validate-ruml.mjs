// Phase 0 harness for the RUML connector (specs/proposals/RUML-CONNECTOR-SPEC.md section 7 and rulings M4, M5).
//
// What it does, in order:
//   1. Gets the RUML conformance suite: from the checkout named by RUML_CONFORMANCE_DIR, or from a fresh
//      `git clone` of https://github.com/Law-as-Code-Institute/ruml into its own scratch directory.
//   2. Extracts the pinned commit with `git archive` (never `git checkout`, so a RUML_CONFORMANCE_DIR checkout is not touched)
//      and compares the git tree ids of tests/ and schemas/ with the two pins below.  A mismatch stops the run.
//   3. Runs every validation test whose layer is `schema` against schemas/ruml.schema.json with a standard JSON Schema 2020-12
//      validator (Ajv 8) and compares accept or reject with the test's `expect`.
//      It then runs two controls: a planted wrong expectation, and a planted wrong file; the comparison must catch both.
//   4. Cross-checks the two public parsers (pip `ruml-parser`, npm `@law-as-code/ruml-parser`) against every validation test, installed
//      from the registry into the scratch directory with no install scripts; prints each parser's name, version and commit, or NOT RUN.
//      A parser disagreement is a FINDING and never changes the exit code.
//
// Nothing third-party is committed: no suite copy, no fixture text, only the pins in this file.  Nothing is added to package.json.
// Posture of etc/validate-dmn.mjs: run when the tools are present, say SKIPPED when they are not, never a required CI step.
//
//   node etc/validate-ruml.mjs
//
// What is pinned and what is not.
//   Pinned, by hash, in this file: the suite (a commit and two git tree ids), the npm tarball of @law-as-code/ruml-parser (npm integrity),
//   and the wheel of ruml-parser (sha256).  A registry artefact that fails its pin is a FAILURE (exit 1), whether or not the parser is optional.
//   NOT pinned: the dependency closure of either parser.  It is resolved from the registry at run time and RECORDED in the scratch
//   directory after the run (npm/package-lock.json, py/closure.txt); no lock file is committed, and what the run recorded is a record of
//   that run and not a lock.  Whether to commit a hashed pip requirements file and an npm package-lock that holds names and hashes only
//   is a ruling for Meng (specs/proposals/RUML-CONNECTOR-SPEC.md section 10, M5).
//
// What the children see.  Every child process (git, tar, npm, pip, python, and the node and python runners that import the third-party
// parsers) gets a minimal environment and nothing else: PATH (the directory of this node first), HOME=<scratch>/home, TMPDIR=<scratch>/tmp,
// LANG, and for npm a cache, a prefix and config files inside the scratch directory.  Credentials, tokens, proxy settings and every other
// variable of the caller are NOT passed on, so a run on a machine that needs a proxy to reach GitHub or a registry is SKIPPED.  pip runs
// with --isolated --no-cache-dir; npm with --ignore-scripts.  The runners print the names of the variables they saw.  This removes the
// environment from the children; it is not a sandbox, and a child can still read files the user can read.
//
// The schema layer needs an Ajv 8 paired with ajv-formats 3 or later, tried from two places in this order.
//   1. The copy nested under ajv-formats in the repository's own node_modules, present after `npm ci` in the repository root.  It pairs
//      ajv 8.20.0 with ajv-formats 2.1.1 (package-lock.json), and 2.1.1 accepts a date-time with no offset, which the suite's test
//      datetime-without-offset rejects: measured, so it fails a schema-layer test.  It is therefore NOT used today, and the run prints
//      why.  The repository's top-level ajv is 6.x and has no draft 2020-12 build.  The order is kept so that a later lock with
//      ajv-formats 3 would be used with no network.
//   2. The Ajv 8 that arrives in the npm parser's closure in the scratch directory (ajv 8.20.0 with ajv-formats 3.0.1 when measured on
//      2026-11-30; the parser depends on ajv ^8.18.0 and ajv-formats ^3.0.1).  This is the validator in use.  The 74 of 74 agreement
//      reported for the schema layer is with ajv-formats 3.0.1.
//   With neither, the schema layer is SKIPPED, so a run with no npm reachable does not check the schema, even after `npm ci`.  Each
//   candidate passed over is printed with its reason, and the run says which Ajv and ajv-formats it used.
//
// Environment:
//   RUML_CONFORMANCE_DIR   a git checkout (or bare repository) of the RUML repository that holds the pinned commit
//   RUML_CHECK_REQUIRED=1  a SKIPPED run exits 1 (default: exits 0)
//   RUML_SCRATCH_DIR       a directory in which the harness keeps its own subdirectory `ruml-harness/`, reused between runs and not
//                          removed (default: a fresh temporary directory, removed at exit); nothing else in the directory is touched
//   RUML_PYTHON            the interpreter to try first for ruml-parser; then python3.15, python3.14, python3.16, python3 are tried.  A
//                          candidate is used only if it is Python 3.14 or later, `-I -m pip --version` runs, `-I -c "import pyexpat"`
//                          works and pip can start a download without crashing; each candidate that fails is named, with the reason
//   RUML_PARSERS=0         do not run the two parsers (they print NOT RUN); the controls use it to run the schema layer alone
//   RUML_HARNESS_PLANT=1   plant a wrong expectation in the real comparison; the run must then exit 1 (the control, by hand)
//
// Failures, sorted by how they show up.
//   LOUD, exit 1 always: a tree id that is not the pinned one; a descriptor the reader cannot read or whose counts are not the
//   pinned counts; no schema-layer test run; an accept/reject disagreement on a schema-layer test; a control that does not catch its plant;
//   a registry artefact whose integrity or sha256 is not its pin.
//   QUIET, exit 0 (exit 1 under RUML_CHECK_REQUIRED=1): git or the network is absent; the suite cannot be had; no Ajv 8 can be loaded.
//   QUIET, exit 0 always: a parser that is NOT RUN (npm or a usable Python is absent, the registry is unreachable), and a parser that
//   disagrees with the suite or with the other parser.
//   Silent by construction: the descriptors are read with a line reader for five scalar keys, not a YAML parser, because the repository
//   has none; the pinned counts below are the guard.  The semantic layer (16 tests) is reported and not asserted.

import { execFileSync, spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { createHash } from "node:crypto";
import { tmpdir } from "node:os";
import {
  delimiter,
  dirname,
  isAbsolute,
  join,
  relative,
  resolve,
} from "node:path";
import { fileURLToPath } from "node:url";

const PINS = {
  repo: "https://github.com/Law-as-Code-Institute/ruml",
  commit: "957ad4b730a91ba770fdad00de37269523f81452",
  trees: {
    tests: "1764e029f2b1d0a2f472e3a3e40fa49b04d54e04",
    schemas: "6f26a89e83ffae34b80f8199b72345c143f233e8",
  },
  // Counts of the pinned tests/ tree, from the layer and expect columns of the descriptors (spec section 2.6, recounted 2026-11-30).
  counts: {
    descriptors: 22,
    tests: 193,
    validation: 90,
    schemaAccept: 17,
    schemaReject: 57,
    semanticAccept: 4,
    semanticReject: 12,
  },
  npm: {
    name: "@law-as-code/ruml-parser",
    version: "1.0.0",
    integrity:
      "sha512-ETfOPQAQ8BWkWMZ0bN3eqDblulgSEIb+cmhv+emSRn7qZ5ayYpfWODZCZzUwWEeehl+Sd/P3XzZWuWafyxAjmg==",
  },
  pip: {
    name: "ruml-parser",
    version: "1.0.0",
    wheel: "ruml_parser-1.0.0-py3-none-any.whl",
    sha256: "1cbce1af85f07a41c4b6929305407b1093db851bda7f09cf0a29162760a81675",
  },
};

const required = process.env.RUML_CHECK_REQUIRED === "1";
const repoRoot = resolve(dirname(fileURLToPath(import.meta.url)), "..");
// Our own directory.  A caller's RUML_SCRATCH_DIR gets one subdirectory of ours and nothing else in it is read, written or removed.
const ownScratch = !process.env.RUML_SCRATCH_DIR;
const scratch = process.env.RUML_SCRATCH_DIR
  ? join(resolve(process.env.RUML_SCRATCH_DIR), "ruml-harness")
  : mkdtempSync(join(tmpdir(), "ruml-harness-"));
for (const d of ["home", "tmp", "npm-cache", "npm-prefix"])
  mkdirSync(join(scratch, d), { recursive: true });
const suite = mkdtempSync(join(scratch, "suite-"));
process.on("exit", () => {
  rmSync(suite, { recursive: true, force: true });
  if (ownScratch) rmSync(scratch, { recursive: true, force: true });
});

// The environment of every child: see the header.  Nothing of the caller's is forwarded except PATH's directories and LANG.
const childEnv = {
  PATH: [dirname(process.execPath), process.env.PATH ?? "/usr/bin:/bin"].join(
    delimiter,
  ),
  HOME: join(scratch, "home"),
  TMPDIR: join(scratch, "tmp"),
  LANG: process.env.LANG ?? "C",
  GIT_TERMINAL_PROMPT: "0",
  npm_config_cache: join(scratch, "npm-cache"),
  npm_config_prefix: join(scratch, "npm-prefix"),
  npm_config_userconfig: join(scratch, "home", ".npmrc"),
  npm_config_globalconfig: join(scratch, "home", ".npmrc-global"),
  npm_config_ignore_scripts: "true",
  npm_config_update_notifier: "false",
};

let failed = false;
const fail = (msg) => {
  failed = true;
  console.log(`FAIL: ${msg}`);
};
function skip(reason) {
  console.log(`SKIPPED: ${reason}`);
  process.exit(required ? 1 : 0);
}
function run(cmd, args, opts = {}) {
  const r = spawnSync(cmd, args, {
    encoding: "utf8",
    timeout: 180000,
    maxBuffer: 256 << 20,
    env: childEnv,
    ...opts,
  });
  return {
    ok: r.status === 0 && !r.error,
    out: r.stdout ?? "",
    err: ((r.stderr ?? "") + (r.error ? String(r.error.message) : ""))
      .trim()
      .split("\n")
      .pop(),
    all: (r.stdout ?? "") + (r.stderr ?? ""),
  };
}
const sha = (buf, alg, enc) => createHash(alg).update(buf).digest(enc);

// ---- 1. the suite, at the pinned commit, by git archive ------------------------------------------------------------------
if (!run("git", ["--version"]).ok) skip("git is not on PATH");
let gitDir =
  process.env.RUML_CONFORMANCE_DIR && resolve(process.env.RUML_CONFORMANCE_DIR);
if (gitDir) {
  if (!existsSync(gitDir))
    skip(`RUML_CONFORMANCE_DIR ${gitDir} does not exist`);
} else {
  gitDir = join(scratch, "clone");
  if (!existsSync(gitDir)) {
    const c = run("git", [
      "clone",
      "--quiet",
      "--no-checkout",
      PINS.repo,
      gitDir,
    ]);
    if (!c.ok) skip(`cannot clone ${PINS.repo} (${c.err})`);
  }
}
const hasCommit = run("git", [
  "-C",
  gitDir,
  "cat-file",
  "-e",
  `${PINS.commit}^{commit}`,
]);
if (!hasCommit.ok)
  skip(`${gitDir} does not hold commit ${PINS.commit} (${hasCommit.err})`);
for (const dir of ["tests", "schemas"]) {
  const got = run("git", ["-C", gitDir, "rev-parse", `${PINS.commit}:${dir}`]);
  if (!got.ok || got.out.trim() !== PINS.trees[dir]) {
    fail(
      `tree id of ${dir}/ at ${PINS.commit} is ${got.out.trim() || got.err}, pinned ${PINS.trees[dir]}; stopping`,
    );
    process.exit(1);
  }
  console.log(`tree ${dir}/ ${PINS.trees[dir]}  matches the pin`);
}
const tarball = execFileSync(
  "git",
  ["-C", gitDir, "archive", "--format=tar", PINS.commit, "tests", "schemas"],
  { maxBuffer: 256 << 20, env: childEnv },
);
execFileSync("tar", ["-x", "-C", suite], { input: tarball, env: childEnv });

// ---- the descriptors: a line reader for name, kind, ruml, layer, expect ------------------------------------------------
const tests = [];
const descriptors = readdirSync(join(suite, "tests"), { withFileTypes: true })
  .filter((d) => d.isDirectory() && d.name !== "schema")
  .flatMap((d) =>
    readdirSync(join(suite, "tests", d.name))
      .filter((f) => f.endsWith(".test.yaml"))
      .map((f) => join(suite, "tests", d.name, f)),
  );
for (const file of descriptors) {
  for (const block of readFileSync(file, "utf8")
    .split(/^  - name:/m)
    .slice(1)) {
    const key = (k) =>
      block.match(new RegExp(`^    ${k}:\\s*"([^"]*)"`, "m"))?.[1];
    const t = {
      file,
      name: block.match(/^\s*"([^"]*)"/)?.[1],
      kind: key("kind"),
      ruml: key("ruml"),
      layer: key("layer"),
      expect: key("expect"),
    };
    if (!t.name || !t.kind) {
      fail(`descriptor reader: ${file}: a test has no name or kind`);
      process.exit(1);
    }
    if (t.kind === "validation")
      for (const k of ["ruml", "layer", "expect"])
        if (!t[k]) {
          fail(`descriptor reader: ${t.name}: no ${k}`);
          process.exit(1);
        }
    tests.push(t);
  }
}
const validation = tests.filter((t) => t.kind === "validation");
const n = (layer, expect) =>
  validation.filter((t) => t.layer === layer && t.expect === expect).length;
const got = {
  descriptors: descriptors.length,
  tests: tests.length,
  validation: validation.length,
  schemaAccept: n("schema", "accept"),
  schemaReject: n("schema", "reject"),
  semanticAccept: n("semantic", "accept"),
  semanticReject: n("semantic", "reject"),
};
for (const k of Object.keys(PINS.counts))
  if (got[k] !== PINS.counts[k])
    fail(`descriptor counts: ${k} is ${got[k]}, pinned ${PINS.counts[k]}`);
console.log(
  `suite: ${got.descriptors} descriptors, ${got.tests} tests, ${got.validation} validation (schema layer ${got.schemaAccept} accept + ${got.schemaReject} reject; semantic layer ${got.semanticAccept} accept + ${got.semanticReject} reject)`,
);
if (failed) process.exit(1);
for (const t of validation) t.path = join(dirname(t.file), t.ruml);

// ---- 2. the parsers, installed from the registry into the scratch directory (before the validator, which may come with the npm one) ----
// A parser that cannot be installed is NOT RUN, quietly.  A registry artefact that downloads and is not the pinned one is a FAILURE.
const parsers = [];
const useParsers = process.env.RUML_PARSERS !== "0";
const npmDir = join(scratch, "npm");
let npmReason = useParsers ? null : "disabled by RUML_PARSERS=0";
if (!npmReason) {
  mkdirSync(npmDir, { recursive: true });
  writeFileSync(
    join(npmDir, "package.json"),
    '{"name":"ruml-harness-scratch","private":true,"version":"0.0.0"}\n',
  );
  const pack = run(
    "npm",
    [
      "pack",
      `${PINS.npm.name}@${PINS.npm.version}`,
      "--silent",
      "--ignore-scripts",
    ],
    { cwd: npmDir },
  );
  const tgz = pack.ok && pack.out.trim().split("\n").pop();
  if (!tgz) npmReason = `npm pack failed (${pack.err})`;
  else {
    const got512 = `sha512-${sha(readFileSync(join(npmDir, tgz)), "sha512", "base64")}`;
    if (got512 !== PINS.npm.integrity) {
      npmReason = `the registry tarball ${tgz} is not the pinned integrity (got ${got512}, pinned ${PINS.npm.integrity})`;
      fail(`npm parser: ${npmReason}`);
    } else {
      const inst = run(
        "npm",
        [
          "install",
          "--ignore-scripts",
          "--no-audit",
          "--no-fund",
          "--save-exact",
          join(npmDir, tgz),
        ],
        { cwd: npmDir },
      );
      if (!inst.ok) npmReason = `npm install failed (${inst.err})`;
    }
  }
}
let pyReason = useParsers ? null : "disabled by RUML_PARSERS=0";
const pyDir = join(scratch, "py");
let python = null;
// Python discovery: a candidate is used only if it is 3.14 or later, pip runs, pyexpat imports, and pip can start a download.
// The last probe is the one that matters on a machine with a Homebrew Python whose platform module returns nothing: it passes
// `-m pip --version` and crashes in `pip download`.  Every skipped candidate is printed with its reason.
function probePython(c) {
  const v = run(c, [
    "-I",
    "-c",
    "import sys; sys.exit(0 if sys.version_info >= (3, 14) else 3)",
  ]);
  if (!v.ok)
    return /ENOENT/.test(v.err) ? "not found" : "is not Python 3.14 or later";
  if (!run(c, ["-I", "-m", "pip", "--version"]).ok)
    return "`-m pip --version` fails";
  if (!run(c, ["-I", "-c", "import pyexpat"]).ok)
    return "`import pyexpat` fails";
  const d = run(c, [
    "-I",
    "-m",
    "pip",
    "--isolated",
    "download",
    "--no-index",
    "--no-deps",
    "--no-input",
    "--no-cache-dir",
    "-d",
    join(scratch, "tmp"),
    `${PINS.pip.name}==${PINS.pip.version}`,
  ]);
  if (/Traceback/.test(d.all))
    return `pip crashes when it starts a download (${d.err})`;
  return null;
}
if (!pyReason) {
  const skipped = [];
  for (const c of [
    ...new Set(
      [
        process.env.RUML_PYTHON,
        "python3.15",
        "python3.14",
        "python3.16",
        "python3",
      ].filter(Boolean),
    ),
  ]) {
    const why = probePython(c);
    if (!why) {
      python = c;
      break;
    }
    skipped.push(`${c}: ${why}`);
  }
  for (const m of skipped) console.log(`python candidate skipped: ${m}`);
  if (!python)
    pyReason = `no usable Python 3.14 or later (set RUML_PYTHON to one); skipped: ${skipped.join("; ") || "none tried"}`;
  else {
    mkdirSync(join(pyDir, "wheels"), { recursive: true });
    const pipArgs = ["-I", "-m", "pip", "--isolated", "--no-cache-dir"];
    const dl = run(python, [
      ...pipArgs,
      "download",
      "--only-binary=:all:",
      "--no-deps",
      "--no-input",
      `${PINS.pip.name}==${PINS.pip.version}`,
      "-d",
      join(pyDir, "wheels"),
    ]);
    const wheel = join(pyDir, "wheels", PINS.pip.wheel);
    if (!dl.ok || !existsSync(wheel))
      pyReason = `pip download failed (${dl.err})`;
    else if (sha(readFileSync(wheel), "sha256", "hex") !== PINS.pip.sha256) {
      pyReason = `the registry wheel is not the pinned sha256 (got ${sha(readFileSync(wheel), "sha256", "hex")}, pinned ${PINS.pip.sha256})`;
      fail(`python parser: ${pyReason}`);
    } else if (
      !run(python, [
        ...pipArgs,
        "install",
        "--only-binary=:all:",
        "--no-input",
        "--target",
        join(pyDir, "target"),
        wheel,
      ]).ok
    )
      pyReason = "pip install of the pinned wheel and its dependencies failed";
  }
}

// ---- 3. a JSON Schema 2020-12 validator: the Ajv 8 nested under ajv-formats in the repository's node_modules, else the one in the npm parser's closure -------
function inRepo(path) {
  const rel = relative(repoRoot, path);
  return rel !== "" && !rel.startsWith("..") && !isAbsolute(rel);
}
// A candidate is {lib} or {reason}.  ajv-formats must be version 3 or later: 2.1.1 accepts a date-time without an offset (measured).
function loadAjv(fromPackageJson) {
  const label = inRepo(fromPackageJson)
    ? "the repository's node_modules"
    : "the npm parser's closure";
  try {
    const r = createRequire(fromPackageJson);
    const Ajv = r("ajv/dist/2020");
    let version = "version unreadable";
    try {
      version = r("ajv/package.json").version;
    } catch {
      /* a damaged install has no package.json */
    }
    if (!/^8\./.test(version))
      return { reason: `${label}: ajv ${version} is not 8.x` };
    let fmtVersion = "version unreadable";
    try {
      fmtVersion = r("ajv-formats/package.json").version;
    } catch {
      /* as above */
    }
    if (!(parseInt(fmtVersion, 10) >= 3))
      return {
        reason: `${label}: ajv-formats ${fmtVersion} is not 3 or later (2.1.1 accepts a date-time without an offset, which the suite's test datetime-without-offset rejects)`,
      };
    return {
      lib: {
        Ajv: Ajv.default ?? Ajv,
        addFormats: r("ajv-formats").default ?? r("ajv-formats"),
        version,
        fmtVersion,
        from: fromPackageJson,
      },
    };
  } catch (e) {
    return {
      reason: `${label}: ${e.code === "MODULE_NOT_FOUND" ? "not installed" : String(e.message).split("\n")[0]}`,
    };
  }
}
const ajvCandidates = [
  join(repoRoot, "node_modules", "ajv-formats", "package.json"),
  join(npmDir, "package.json"),
].map(loadAjv);
for (const c of ajvCandidates)
  if (c.reason) console.log(`ajv candidate skipped: ${c.reason}`);
const ajvLib = ajvCandidates.find((c) => c.lib)?.lib;
let validate = null;
let skippedSchema = false;
if (!ajvLib) {
  skippedSchema = true;
  console.log(
    "SKIPPED: no usable Ajv 8 with ajv-formats 3 or later (reasons above); schema layer not run",
  );
} else {
  const ajv = new ajvLib.Ajv({ strict: false });
  ajvLib.addFormats(ajv);
  const compiled = ajv.compile(
    JSON.parse(
      readFileSync(join(suite, "schemas", "ruml.schema.json"), "utf8"),
    ),
  );
  // A file that cannot be read throws and stops the run; a file that is not JSON is a reject (FMT-01 and FMT-02 are such tests).
  validate = (path) => {
    const text =
      typeof path === "string"
        ? readFileSync(path, "utf8")
        : JSON.stringify(path);
    let doc;
    try {
      doc = JSON.parse(text);
    } catch {
      return "reject";
    }
    return compiled(doc) ? "accept" : "reject";
  };
  console.log(
    `validator: Ajv ${ajvLib.version} with ajv-formats ${ajvLib.fmtVersion} (draft 2020-12), ${inRepo(ajvLib.from) ? "nested under ajv-formats in the repository's node_modules" : "from the npm parser's closure in the scratch directory"}`,
  );
}

// ---- 4. the schema-layer comparison, and its controls ------------------------------------------------------------------
const compare = (list, verdict) => list.filter((t) => verdict(t) !== t.expect);
if (validate) {
  const schemaTests = validation.filter((t) => t.layer === "schema");
  if (schemaTests.length === 0) fail("no schema-layer test was run");
  const plant = process.env.RUML_HARNESS_PLANT === "1";
  const wrong = compare(schemaTests, (t) => {
    const v = validate(t.path);
    return plant && t === schemaTests[0]
      ? v === "accept"
        ? "reject"
        : "accept"
      : v;
  });
  for (const t of wrong)
    fail(
      `schema layer: ${t.name}: expected ${t.expect}, the schema says ${validate(t.path) === t.expect ? "the other thing (planted)" : validate(t.path)}`,
    );
  console.log(
    `schema layer: ${schemaTests.length - wrong.length} of ${schemaTests.length} agree with their expect${plant ? " (a wrong expectation was planted)" : ""}`,
  );
  const sem = validation.filter((t) => t.layer === "semantic");
  const semAgree = (e) =>
    sem.filter((t) => t.expect === e && validate(t.path) === e).length;
  console.log(
    `semantic layer (reported, not asserted): the schema alone accepts ${semAgree("accept")} of ${got.semanticAccept} accepts and rejects ${semAgree("reject")} of ${got.semanticReject} rejects`,
  );
  // Control 1: flip one expectation in memory; the comparison must report exactly that one.
  const flipped = schemaTests.map((t, i) =>
    i === 0 ? { ...t, expect: t.expect === "accept" ? "reject" : "accept" } : t,
  );
  const c1 = compare(flipped, (t) => validate(t.path)).length === 1;
  // Control 2: break an accepted file in memory ($format); the validator must reject it.
  const acc = schemaTests.find((t) => t.expect === "accept");
  const c2 =
    validate({
      ...JSON.parse(readFileSync(acc.path, "utf8")),
      $format: "NOT-RUML",
    }) === "reject" && validate(acc.path) === "accept";
  console.log(
    `control, planted wrong expectation is caught: ${c1 ? "OK" : "FAILED"}; control, planted wrong file is rejected: ${c2 ? "OK" : "FAILED"}`,
  );
  if (!c1 || !c2)
    fail(
      "a control did not catch its plant, so the comparison above means nothing",
    );
}

// ---- 5. the two parsers as cross-checks ---------------------------------------------------------------------------------
const listFile = join(scratch, "fixtures.json");
writeFileSync(
  listFile,
  JSON.stringify([...new Set(validation.map((t) => t.path))]),
);
const NODE_RUNNER = `import{readFileSync}from"node:fs";import{pathToFileURL}from"node:url";import{join}from"node:path";
const[dir,list]=process.argv.slice(1);const m=await import(pathToFileURL(join(dir,"node_modules/@law-as-code/ruml-parser/dist/index.js")).href);
const v=new m.RumlValidator();const out={};
for(const p of JSON.parse(readFileSync(list,"utf8"))){let d;try{d=JSON.parse(readFileSync(p,"utf8"))}catch{out[p]="reject";continue}
let r;try{r=v.validate(d)}catch{out[p]="reject";continue}out[p]=r.valid?"accept":"reject"}
out.__env=Object.keys(process.env).sort();console.log(JSON.stringify(out));`;
const PY_RUNNER = `import sys,json,os
target,lst=sys.argv[1],sys.argv[2]
sys.path.insert(0,target)
from ruml_parser import RumlParser
p=RumlParser();out={}
for f in json.load(open(lst)):
    try:
        p.parse_json(open(f,encoding="utf-8").read());out[f]="accept"
    except Exception:
        out[f]="reject"
out["__env"]=sorted(os.environ)
print(json.dumps(out))`;
function crossCheck(label, reason, nameLine, cmd, args, cwd) {
  if (reason) {
    console.log(`parser ${label}: NOT RUN (${reason})`);
    return;
  }
  const r = run(cmd, args, { cwd });
  let verdicts;
  try {
    verdicts = JSON.parse(r.out.trim().split("\n").pop());
  } catch {
    console.log(
      `parser ${label}: NOT RUN (the runner printed no result: ${r.err})`,
    );
    return;
  }
  console.log(`parser ${nameLine}`);
  console.log(
    `  runner's environment (a runtime may add variables of its own, for example __CF_USER_TEXT_ENCODING on macOS and, for Python in the C locale, LC_CTYPE): ${(verdicts.__env ?? []).join(", ")}`,
  );
  parsers.push({ label, verdicts });
  const bad = validation.filter((t) => verdicts[t.path] !== t.expect);
  const by = (layer) =>
    validation.filter((t) => t.layer === layer && verdicts[t.path] === t.expect)
      .length;
  console.log(
    `  agrees with expect on ${validation.length - bad.length} of ${validation.length} validation tests (schema layer ${by("schema")} of ${got.schemaAccept + got.schemaReject}, semantic layer ${by("semantic")} of ${got.semanticAccept + got.semanticReject})`,
  );
  for (const t of bad)
    console.log(
      `  FINDING ${label}: ${t.name} (${t.layer} layer): expect ${t.expect}, parser ${verdicts[t.path]}`,
    );
}
const installed = (file, key) => {
  try {
    return JSON.parse(readFileSync(file, "utf8"))[key];
  } catch {
    return undefined;
  }
};
const npmPkg = join(
  npmDir,
  "node_modules",
  "@law-as-code",
  "ruml-parser",
  "package.json",
);
crossCheck(
  "ruml-js",
  npmReason,
  `${PINS.npm.name} ${installed(npmPkg, "version")}, commit: ${installed(npmPkg, "gitHead") ?? "not stated by the package"}, npm integrity ${PINS.npm.integrity.slice(0, 19)}... (pinned, checked); closure NOT pinned: ${existsSync(join(npmDir, "package-lock.json")) ? Object.keys(installed(join(npmDir, "package-lock.json"), "packages") ?? {}).length - 1 : "?"} packages resolved at run time, recorded after the run in ${join(npmDir, "package-lock.json")}`,
  "node",
  ["--input-type=module", "-e", NODE_RUNNER, npmDir, listFile],
  scratch,
);
let pyLine = "";
if (!pyReason) {
  const meta = readdirSync(join(pyDir, "target")).find((d) =>
    /^ruml_parser-.*\.dist-info$/.test(d),
  );
  const frozen = readdirSync(join(pyDir, "target"))
    .filter((d) => d.endsWith(".dist-info"))
    .map((d) => d.replace(/\.dist-info$/, "").replace(/-([^-]*)$/, "==$1"))
    .sort();
  writeFileSync(join(pyDir, "closure.txt"), frozen.join("\n") + "\n");
  pyLine = `${PINS.pip.name} ${meta?.replace(/^ruml_parser-/, "").replace(/\.dist-info$/, "")}, commit: not stated by the package, wheel sha256 ${PINS.pip.sha256.slice(0, 12)}... (pinned, checked); closure NOT pinned: ${frozen.length} packages resolved at run time, recorded after the run in ${join(pyDir, "closure.txt")}`;
}
crossCheck(
  "ruml-python",
  pyReason,
  pyLine,
  python ?? "python3",
  ["-I", "-c", PY_RUNNER, join(pyDir, "target"), listFile],
  scratch,
);
if (parsers.length === 2) {
  const diff = validation.filter(
    (t) => parsers[0].verdicts[t.path] !== parsers[1].verdicts[t.path],
  );
  console.log(
    `the two parsers disagree with each other on ${diff.length} of ${validation.length} validation tests${diff.length ? `: ${diff.map((t) => t.name).join(", ")}` : ""}`,
  );
}
console.log(
  `Phase 1 gate counts a parser run only when both parsers printed a name and version above (run ${parsers.length} of 2).`,
);

console.log(
  failed
    ? "RESULT: FAILED"
    : validate
      ? "RESULT: the harness agrees with every schema-layer expectation in the pinned suite"
      : "RESULT: schema layer not run",
);
process.exit(failed || (skippedSchema && required) ? 1 : 0);
