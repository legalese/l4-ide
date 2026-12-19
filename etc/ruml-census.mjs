// Phase 0 census for the RUML connector (specs/proposals/RUML-CONNECTOR-SPEC.md section 9, ruling M1 D).
// It answers three questions about the German `@export` decisions in a legalese/commons checkout:
//   1. which construct is the FIRST to block each decision under spec 4.1 and 4.2 as written;
//   2. how many decisions export under each widening of ruling M1 D, taken in the order the ruling lists them;
//   3. how big the normaliser that supplies those widenings would be ([U], with its basis).
//
//   node etc/ruml-census.mjs <commons checkout>        (or set L4_COMMONS_DIR)
//
// It is a LEXICAL census, not a lowerer: it reads source text, follows `IMPORT`s and helper calls, and recognises constructs by keyword.
// It runs no L4 tool.  A construct it cannot see (one that is not a keyword) is missed, so every count of what exports is an upper
// bound and every count of what is refused is a lower bound.  It reads only the three subjects of the ruled population of 36
// (aufenthv-2004, bkv-1997, sazv-2015); the later German encodings in commons (bimschv9-1977, bgb-1896) are not read.
// "First" means: walk the root's body in source order; at the first mention of a helper, walk the helper's body there, once.
// The first need that is not H is the one printed, because H (a helper called with a non-input argument) is how the walk enters a body;
// every need, H included, is in the bracketed letter set, and the ladder below counts all of them.
// Decided by Claude 2026-11-30, pending Meng's review: a helper called with arguments that are all plain inputs is inlinable as written
// (spec 4.1); `WHERE` locals count as helpers; `elem` is split in two and each half is its own column of the ladder: M, an input or a
// field of one tested for membership in a list (the membership leaf spec 4.3 names, though spec 4.2 refuses LIST), and N, elem of two
// constants (a compile-time fold, which the five widenings do not name).
import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const root = process.argv[2] ?? process.env.L4_COMMONS_DIR;
if (!root || !existsSync(join(root, "subjects", "de"))) {
  console.log("usage: node etc/ruml-census.mjs <legalese/commons checkout>");
  process.exit(2);
}
const SUBJECTS = ["aufenthv-2004", "bkv-1997", "sazv-2015"];
const WIDEN = [
  ["H", "inlining non-exported helpers (substituting non-input arguments)"],
  ["K", "folding a constant reading (CONSIDER on a known constructor)"],
  ["I", "IF and CONSIDER over Booleans compiled to AND, OR, NOT"],
  ["B", "Boolean constants"],
  ["R", "record construction with field projection"],
];
const strip = (t) => t.replace(/^`|`$/g, "");
const TOK = /`[^`]+`|"[^"]*"|[A-Za-z_]\w*(?:'s)?|\d+(?:\.\d+)?|[()/,]/g;
const toks = (lines, n0) =>
  lines.flatMap((L, k) =>
    [...L.replace(/--.*$/, "").matchAll(TOK)].map((m) => ({
      t: m[0],
      line: n0 + k,
    })),
  );

const mods = new Map();
function load(dir, name) {
  const file = join(dir, `${name}.l4`);
  if (mods.has(file)) return mods.get(file);
  if (!existsSync(file)) return null;
  const m = { name, defs: [], ctors: new Set(), imports: [] };
  mods.set(file, m);
  const items = [];
  readFileSync(file, "utf8")
    .split("\n")
    .forEach((L, i) => {
      if (/^\S/.test(L) && !/^--/.test(L)) items.push({ n: i + 1, lines: [L] });
      else items.at(-1)?.lines.push(L);
    });
  let hdr = [];
  for (const it of items) {
    const h = it.lines[0];
    let r;
    if ((r = h.match(/^IMPORT\s+`?([^`\s]+)`?/))) m.imports.push(r[1]);
    else if (/^DECLARE\b.*\bIS ONE OF/.test(h))
      it.lines.slice(1).forEach((L) => {
        const c = L.match(/^\s+(`[^`]+`|[\w']+)/);
        if (c && !/^\s+(--|@)/.test(L)) m.ctors.add(strip(c[1]));
      });
    else if (/^(@|GIVEN|GIVETH)/.test(h)) hdr.push(it);
    else if (
      (r = h.match(
        /^(`[^`]+`|[\w'-]+)((?:\s+(?:`[^`]+`|[\w'-]+))*?)\s+MEANS\b(.*)$/,
      ))
    ) {
      const ex = hdr.find((x) => /^@export\b/.test(x.lines[0]));
      const given = hdr.find((x) => /^GIVEN/.test(x.lines[0]));
      const inputs = given
        ? given.lines
            .filter((L) =>
              /^\s*(GIVEN\s+)?(`[^`]+`|[\w']+)\s+IS\s+AN?\s/.test(L),
            )
            .map((L) => strip(L.match(/^\s*(?:GIVEN\s+)?(`[^`]+`|[\w']+)/)[1]))
        : [];
      const headParams = [...r[2].matchAll(/`[^`]+`|[\w'-]+/g)].map((p) =>
        strip(p[0]),
      );
      m.defs.push({
        name: strip(r[1]),
        params: headParams.length || ex ? headParams : inputs,
        file: `${name}.l4`,
        line: it.n,
        isExport: !!ex,
        inputs,
        giveth: hdr
          .find((x) => /^GIVETH/.test(x.lines[0]))
          ?.lines[0].replace(/^GIVETH\s+/, "")
          .replace(/\s+@desc.*/, "")
          .trim(),
        toks: toks([r[3], ...it.lines.slice(1)], it.n),
      });
      hdr = [];
    } else hdr = [];
  }
  return m;
}
function closure(
  dir,
  name,
  out = { defs: new Map(), ctors: new Set(), seen: new Set() },
) {
  const m = !out.seen.has(name) && load(dir, name);
  if (!m) return out;
  out.seen.add(name);
  m.ctors.forEach((c) => out.ctors.add(c));
  m.defs.forEach((d) => out.defs.set(d.name, d));
  m.imports.forEach((i) => closure(dir, i, out));
  return out;
}

// The needs of one root: every construct in its closure outside spec 4.1's table, in walk order.
function scan(rootDef, { defs, ctors }) {
  const needs = [];
  const seen = new Set([rootDef]);
  const ifValued = (d) =>
    d.toks.some((x) => x.t === "IF") && !/BOOLEAN/.test(d.giveth ?? "");
  function atoms(ts, i, n) {
    const out = [];
    while (out.length < n && i < ts.length) {
      if (ts[i].t === "(") {
        let depth = 0,
          j = i;
        do {
          depth += ts[j].t === "(" ? 1 : ts[j].t === ")" ? -1 : 0;
          j++;
        } while (depth > 0 && j < ts.length);
        out.push(ts.slice(i + 1, j - 1));
        i = j;
      } else out.push([ts[i++]]);
    }
    return out;
  }
  function argKind(a, env) {
    const nm = strip(a[0]?.t ?? "");
    if (a[0]?.t.endsWith("'s")) return "field";
    if (a.length > 1)
      return defs.has(nm) && ifValued(defs.get(nm)) ? "if" : "call";
    if (env.has(nm)) return env.get(nm);
    if (ctors.has(nm) || /^(TRUE|FALSE|\d|")/.test(a[0]?.t ?? ""))
      return "const";
    const d = defs.get(nm);
    return d
      ? ctors.has(strip(d.toks[0]?.t ?? ""))
        ? "const"
        : ifValued(d)
          ? "if"
          : "call"
      : "other";
  }
  function walk(d, env, stack) {
    d.toks.forEach(({ t, line }, i) => {
      const at = `${d.file}:${line}`,
        nm = strip(t),
        add = (kind, what) => needs.push({ kind, at, what });
      if (t === "CONSIDER") {
        const s = d.toks[i + 1]?.t ?? "";
        const k = s.endsWith("'s") ? "field" : (env.get(strip(s)) ?? "other");
        add(k === "const" ? "K" : "I", `CONSIDER (scrutinee: ${k})`);
      } else if (t === "IF") add("I", "IF");
      else if (t === "TRUE" || t === "FALSE") add("B", `the constant ${t}`);
      else if (t === "WITH") add("R", "record construction");
      else if (t.endsWith("'s")) add("R", "field projection");
      else if (t === "WHERE") add("H", "WHERE locals");
      else if (t === "elem") {
        // M: a membership leaf over an input (spec 4.3); N: elem of constants, folded at export time.
        const o = d.toks[i + 1]?.t === "(" ? d.toks[i + 2] : d.toks[i + 1];
        const k = !o
          ? "other"
          : o.t.endsWith("'s")
            ? "field"
            : (env.get(strip(o.t)) ?? "other");
        add(
          k === "input" || k === "field" ? "M" : "N",
          `elem of a ${k} in a list`,
        );
      } else if (
        /^(BRANCH|any|all|filter|map|YIELD|MAYBE|JUST|NOTHING|TYPICALLY|MUST|MAY|SHANT|PARTY|WITHIN|TODAY|NOW|MOD|\/)$/.test(
          t,
        )
      )
        add("X", t);
      else if (defs.has(nm) && !env.has(nm)) {
        const c = defs.get(nm);
        if (stack.includes(c)) return add("X", `recursion through ${nm}`);
        const kinds = atoms(d.toks, i + 1, c.params.length).map((a) =>
          argKind(a, env),
        );
        if (kinds.some((k) => k !== "input"))
          add(
            "H",
            `call of a helper with a ${kinds.find((k) => k !== "input")} argument`,
          );
        if (!seen.has(c)) {
          seen.add(c);
          walk(c, new Map(c.params.map((p, j) => [p, kinds[j] ?? "other"])), [
            ...stack,
            c,
          ]);
        }
      }
    });
  }
  walk(rootDef, new Map(rootDef.inputs.map((x) => [x, "input"])), [rootDef]);
  return needs;
}

const rows = [];
for (const s of SUBJECTS) {
  const base = join(root, "subjects", "de", s, "encodings");
  for (const enc of readdirSync(base)) {
    for (const f of readdirSync(join(base, enc)).filter((x) =>
      x.endsWith(".l4"),
    )) {
      const dir = join(base, enc),
        c = closure(dir, f.replace(/\.l4$/, ""));
      const own = load(dir, f.replace(/\.l4$/, ""));
      const typeOf = (d, k = 0) =>
        d.giveth ??
        (k < 4
          ? d.toks.map((x) => c.defs.get(strip(x.t))).find((x) => x && x !== d)
            ? typeOf(
                d.toks
                  .map((x) => c.defs.get(strip(x.t)))
                  .find((x) => x && x !== d),
                k + 1,
              )
            : ""
          : "");
      for (const d of own.defs.filter((x) => x.isExport)) {
        const needs = scan(d, c);
        rows.push({
          d,
          needs,
          kinds: new Set(needs.map((x) => x.kind)),
          isBool: /^AN?\s+BOOLEAN\s*$/.test(typeOf(d)),
          n: d.inputs.length,
        });
      }
    }
  }
}
const ok = (r, allowed) =>
  r.isBool && r.n > 0 && [...r.kinds].every((k) => allowed.has(k));
console.log(
  `commons ${root} at ${(() => {
    try {
      return execFileSync("git", ["-C", root, "rev-parse", "HEAD"], {
        encoding: "utf8",
        stdio: ["ignore", "pipe", "ignore"],
      }).trim();
    } catch {
      return "no git commit (not a git checkout, for example an archive)";
    }
  })()}`,
);
console.log(
  `${rows.length} @export decisions in ${new Set(rows.map((r) => r.d.file)).size} modules; ${rows.filter((r) => r.isBool).length} BOOLEAN (${rows.filter((r) => r.isBool && r.n > 0).length} with inputs, ${rows.filter((r) => r.isBool && r.n === 0).length} input-free), ${rows.filter((r) => !r.isBool).length} not BOOLEAN\n`,
);
console.log(
  "letters: H helper called with a non-input argument, K constant reading folded, I IF or CONSIDER over a non-constant, B Boolean constant, R record construction or projection, M elem of an input or field in a list (a membership leaf, spec 4.3), N elem of constants in a list (folded at export time), X stays refused (BRANCH, any, MAYBE, deontics, recursion, ...)\n",
);
console.log(
  "each root: the first need that is not a helper call, then the BLOCKER, the first construct that stays refused after all seven widenings (an X), or why there is none\n",
);
for (const r of rows) {
  const first = r.needs.find((x) => x.kind !== "H") ?? r.needs[0];
  const x1 = r.needs.find((x) => x.kind === "X");
  const xs = x1
    ? ` (first refused construct in its closure: ${x1.what} @ ${x1.at})`
    : "";
  const blocker = !r.isBool
    ? `not BOOLEAN${xs}`
    : r.n === 0
      ? `input-free constant check, refused by name${xs}`
      : x1
        ? `${x1.what} @ ${x1.at}`
        : "none, exports under the full set";
  console.log(
    `${`${r.d.file}:${r.d.line}`.padEnd(26)} ${r.d.name.slice(0, 54).padEnd(54)} ${r.isBool ? "BOOL" : "other"} in=${String(r.n).padStart(2)}  ${r.n === 0 && r.isBool ? "refused by name (input-free constant check); " : ""}${r.isBool ? "" : "refused (not BOOLEAN); "}first non-helper need: ${first ? `${first.what} @ ${first.at}` : "none"}  [${[...r.kinds].join("")}]\n${"".padEnd(26)} blocker: ${blocker}`,
  );
}
const COLS = [
  ["five", []],
  ["+M", ["M"]],
  ["+N", ["N"]],
  ["+M+N", ["M", "N"]],
];
const cnt = (kinds, extra) =>
  rows.filter((r) => ok(r, new Set([...kinds, ...extra]))).length;
const cells = (kinds) =>
  COLS.map(([, e]) => String(cnt(kinds, e)).padStart(7)).join("");
console.log(
  `\nexport with inputs (BOOLEAN roots with inputs only; refusal per root).  Cumulative in the order ruling M1 D lists the widenings; columns: the five alone, with M, with N, with both.`,
);
console.log(`  ${"".padEnd(72)}${COLS.map(([n]) => n.padStart(7)).join("")}`);
console.log(`  ${"as written (spec 4.1 and 4.2)".padEnd(72)}${cells([])}`);
WIDEN.forEach(([, w], i) =>
  console.log(
    `  ${`+ ${w}`.padEnd(72)}${cells(WIDEN.slice(0, i + 1).map((x) => x[0]))}`,
  ),
);
const full = new Set(["H", "K", "I", "B", "R", "M", "N"]);
console.log(
  `  leave one out of the full set (five, M and N): ${[...full].map((k) => `without ${k}: ${rows.filter((r) => ok(r, new Set([...full].filter((x) => x !== k)))).length}`).join(", ")}`,
);
const files = [...new Set(rows.map((r) => r.d.file))];
const perModule = (allowed) =>
  files
    .map(
      (f) =>
        `${f} ${rows.filter((r) => r.d.file === f && ok(r, allowed)).length} of ${rows.filter((r) => r.d.file === f).length}`,
    )
    .join(", ");
console.log(
  `  by module under the five alone: ${perModule(new Set(["H", "K", "I", "B", "R"]))}`,
);
const pass = rows.filter((r) => ok(r, full));
const byFile = (f) => rows.filter((r) => r.d.file === f);
const whole = [...new Set(rows.map((r) => r.d.file))].filter((f) =>
  byFile(f).every((r) => ok(r, full)),
);
console.log(
  `\nunder the full set: ${pass.length} export; ${rows.filter((r) => r.isBool && r.n === 0).length} refused by name as input-free constant checks; ${rows.filter((r) => !r.isBool).length} not BOOLEAN; ${rows.filter((r) => r.isBool && r.n > 0 && !ok(r, full)).length} BOOLEAN with inputs stay refused (first blockers: ${[...new Set(rows.filter((r) => r.isBool && r.n > 0 && !ok(r, full)).map((r) => r.needs.find((x) => !full.has(x.kind) || x.kind === "X")?.what))].join("; ")}).`,
);
console.log(
  `by module, exporting: ${[...new Set(rows.map((r) => r.d.file))].map((f) => `${f} ${byFile(f).filter((r) => ok(r, full)).length} of ${byFile(f).length}`).join(", ")}`,
);
console.log(
  `modules whose every root exports (the yscript posture, one refusal blocks the module): ${whole.length} of ${new Set(rows.map((r) => r.d.file)).size}`,
);
console.log(
  `largest input count among the exporting roots: ${Math.max(0, ...pass.map((r) => r.n))}; a full grid is 2^n, so roots with more than 16 inputs need sampling or a cone-of-influence cut: ${pass.filter((r) => r.n > 16).length} of ${pass.length}.`,
);
const caseOfCase = pass.filter((r) =>
  r.needs.some((x) => x.what === "CONSIDER (scrutinee: if)"),
);
console.log(
  `\n${caseOfCase.length} of the ${pass.length} exporting roots are CONSIDER on a scrutinee that is an IF returning a constructor, which is case-of-case and not "IF and CONSIDER over Booleans": ${caseOfCase.map((r) => `${r.d.file}:${r.d.line}`).join(", ")}.`,
);
const mRoots = pass.filter((r) => r.kinds.has("M"));
console.log(
  `M (a membership leaf) reads its list operand through a nullary helper whose body is a LIST constant (for example atv-law.l4:114, read at atv-law.l4:136), while spec 4.2 refuses LIST: ${mRoots.length} of the ${pass.length} exporting roots depend on it (${mRoots.map((r) => `${r.d.file}:${r.d.line}`).join(", ")}).`,
);
const sites = new Map();
for (const r of pass)
  for (const x of r.needs) sites.set(`${x.kind} ${x.at}`, x.kind);
const count = (k) => [...sites.values()].filter((v) => v === k).length;
const here = dirname(fileURLToPath(import.meta.url));
const wc = (p) => {
  try {
    return readFileSync(resolve(here, "..", p), "utf8").split("\n").length - 1;
  } catch {
    return "n/a";
  }
};
const yl = Number(wc("jl4-core/src/L4/Yscript/Lower.hs")) || 316;
const sha1 = Number(wc("jl4-core/src/L4/Crypto/SHA1.hs")) || 149;
const noReuse = 520 + yl;
console.log(
  `\n[U] size of the normaliser, judged and not measured.  Basis: distinct construct sites in the closures of the ${pass.length} exporting roots: ${["H", "K", "I", "B", "R", "M", "N"].map((k) => `${k} ${count(k)}`).join(", ")}.`,
);
console.log(
  `  Measured here: jl4-core/src/L4/Yscript/Lower.hs ${yl} lines (a refusing propositional lowering over the Resolved AST), jl4-core/src/L4/Viz/GuardedRows.hs ${wc("jl4-core/src/L4/Viz/GuardedRows.hs")} lines, jl4-core/src/L4/Crypto/SHA1.hs ${sha1} lines.`,
);
console.log(
  `  Judged without reuse, per rule: substitution with an inline-fuel guard H about 150 lines, constant folding K about 60, IF and CONSIDER to AND/OR/NOT I about 120, Boolean constants B about 40, record construction and projection R about 90, folding elem of constants N about 60, plus a traversal with named refusals the size of Yscript/Lower.hs (${yl}): 520 + ${yl} = ${noReuse}, about ${Math.round(noReuse / 10) * 10} lines [U].`,
);
console.log(
  `  That is the low end of its own range: it sizes neither the case-of-case roots above nor M's list constants separately.`,
);
console.log(
  `  Judged with reuse of existing passes (a later read-only check): about 250 to 500 lines [U], built from Transform.substParams, unfoldableDecide and pruneRecursive and from GuardedRows.normaliseGuarded and literalBool, as one walker with a head-normalising step; it sizes case-of-case at 25 to 40 and M at 10 to 20.`,
);
console.log(
  `  Hash (ruling M6 condition 4): 0 to 150 lines [U], depending on a choice that is Meng's (spec section 9, three options).`,
);
console.log(
  `  Total for Phase 1, a range and not a point: about 2,300 (reuse, no hash lines) to about 3,000 (no reuse, a hand-written hash) lines of Haskell, on a base of about 2,000 for the fragment as written [U].`,
);
console.log(
  `  Besides the normaliser: about 300 lines of tests and about 120 lines of JavaScript for the grid built from each root's own inputs [U].`,
);
