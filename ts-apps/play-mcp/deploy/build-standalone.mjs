#!/usr/bin/env node
// Build ONE self-contained notebook page that carries the L4 engine, so check, #EVAL and logic maps work with no server:
// opened from disk it works alone (copy and paste with Claude); served at /n/<code> it also syncs with the notebook room.
//   node deploy/build-standalone.mjs --engine <dir with jl4-core.mjs + jl4-core.wasm> --renderer <kit vendor/ladder>
//                                    --esbuild <esbuild binary> --out <file.html>
// The renderer is bundled from the kit's licensed copy (Apache-2.0), with its licence and provenance kept as a banner.
// The engine is gzip + base64 inside the page, as an earlier offline editor page carried it.
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import crypto from "node:crypto";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const args = process.argv.slice(2);
const opt = (k) => {
  const i = args.indexOf(k);
  if (i < 0 || !args[i + 1]) throw new Error(`missing ${k}`);
  return args[i + 1];
};
const engineDir = opt("--engine"),
  rendererDir = opt("--renderer"),
  esbuild = opt("--esbuild"),
  out = opt("--out");
const read = (p) => fs.readFileSync(p, "utf8");

// 1. The ladder renderer, bundled for the browser as window.L4Ladder.render(funDecl) -> SVG text.
const tmp = fs.mkdtempSync(path.join(path.dirname(out), ".build-"));
try {
  const entry = path.join(tmp, "entry.ts");
  const R = (p) => JSON.stringify(path.join(rendererDir, p));
  fs.writeFileSync(
    entry,
    `import { fromVizFunDecl } from ${R("core/viz-adapter.ts")}
import { layout, estimateMetrics } from ${R("core/layout.ts")}
import { defaultViewSpec } from ${R("core/types.ts")}
import { sceneToSvg } from ${R("svg/svg.ts")}
import { SCREEN_PALETTE } from ${R("svg/palette.ts")}
function plainLabels(v: any): any {
  if (Array.isArray(v)) return v.map(plainLabels)
  if (v && typeof v === 'object') return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, k === 'label' && typeof x === 'string' ? x.replaceAll('\`', '') : plainLabels(x)]))
  return v
}
// A leaf box's label breaks onto at most 3 lines no wider than 280 px, as the Commons pages are drawn (every ladders
// encoding's ladder/recipe.pinned.json sets leaf_wrap {max_text_width: 280, max_lines: 3}), ruled 2026-12-05.
const LEAF_WRAP = { maxTextWidth: 280, maxLines: 3 }
// opts.valuation: [[node id, 'TrueV' | 'FalseV' | 'UnknownV'], ...], the person's what-if values; opts.showCurrent draws
// the current flowing through the map with them.
export function render(funDecl: any, opts: any = {}): string {
  const dec = fromVizFunDecl(funDecl, { calls: 'leaf' })
  const spec = defaultViewSpec({ orient: 'LR', headAsSink: false, showCurrent: !!opts.showCurrent, valuation: new Map(opts.valuation || []), leafWrap: LEAF_WRAP })
  return sceneToSvg(layout(plainLabels(dec.fn), spec, estimateMetrics), SCREEN_PALETTE)
}
// [[node id, label], ...] for every node that has a label: a what-if value is kept across a redraw only where the box at
// that position still has the same words (node ids are positional, so an edit to the rule can move them).
export function labels(funDecl: any): [number, string][] {
  const out: [number, string][] = []
  const walk = (v: any) => {
    if (Array.isArray(v)) { v.forEach(walk); return }
    if (!v || typeof v !== 'object') return
    if (typeof v.id === 'number' && typeof v.label === 'string') out.push([v.id, v.label])
    for (const x of Object.values(v)) walk(x)
  }
  walk(plainLabels(fromVizFunDecl(funDecl, { calls: 'leaf' }).fn))
  return out
}
`,
  );
  const pinned = JSON.parse(read(path.join(rendererDir, "PINNED.json")));
  const licenceHead = read(path.join(rendererDir, "LICENSE"))
    .split("\n")
    .slice(0, 4)
    .join(" ")
    .replace(/\s+/g, " ")
    .trim();
  const banner = `/* Ladder renderer: ${pinned.source_repo}, copied from commit ${pinned.copied_from_commit} (${licenceHead}). See https://www.apache.org/licenses/LICENSE-2.0 */`;
  const bundleFile = path.join(tmp, "ladder.js");
  execFileSync(
    esbuild,
    [
      entry,
      "--bundle",
      "--format=iife",
      "--global-name=L4Ladder",
      "--minify",
      "--target=es2020",
      `--banner:js=${banner}`,
      `--outfile=${bundleFile}`,
    ],
    { stdio: ["ignore", "ignore", "inherit"] },
  );
  var ladderJs = read(bundleFile);
} finally {
  fs.rmSync(tmp, { recursive: true, force: true });
}

// 2. The engine's JS glue, made into the body of an async function for the classic worker: its ONE default export becomes the return.
const glue = read(path.join(engineDir, "jl4-core.mjs"));
const marker = "export default (__exports) => {";
if (glue.split(marker).length !== 2)
  throw new Error(
    `the engine glue does not have exactly one "${marker}"; the build would be wrong`,
  );
const workerSrc = read(
  path.join(root, "page/engine-worker.template.js"),
).replace("/* @@GLUE@@ */", () =>
  glue.replace(marker, "return (__exports) => {"),
);
if (
  !workerSrc.includes("return (__exports) => {") ||
  /^\s*(import|export)\s/m.test(workerSrc)
)
  throw new Error(
    "glue not inserted as expected (or an import/export statement remains)",
  );

// 3. The engine itself.
const wasm = fs.readFileSync(path.join(engineDir, "jl4-core.wasm"));
const wasmSha = crypto.createHash("sha256").update(wasm).digest("hex");
const b64 = zlib.gzipSync(wasm, { level: 9 }).toString("base64");
let version = "unknown";
try {
  version = read(path.join(engineDir, "wasm-version.txt")).trim();
} catch {
  /* optional */
}

// 4. The page. Text that sits inside a <script> must not contain "</script".
for (const [n, s] of [
  ["ladder", ladderJs],
  ["worker", workerSrc],
  ["engine-page", read(path.join(root, "page/engine-page.js"))],
  ["notebook", read(path.join(root, "page/notebook.js"))],
])
  if (/<\/script/i.test(s))
    throw new Error(`${n} contains "</script": it cannot be inlined as is`);
const css = read(path.join(root, "page/notebook.css"));
const execScripts = [
  ladderJs,
  read(path.join(root, "page/engine-page.js")),
  read(path.join(root, "page/notebook.js")),
];
const hash = (s) =>
  `'sha256-${crypto.createHash("sha256").update(s, "utf8").digest("base64")}'`;
const csp = [
  "default-src 'none'",
  `script-src ${execScripts.map(hash).join(" ")} 'wasm-unsafe-eval'`,
  "worker-src blob:",
  "style-src 'unsafe-inline'",
  "img-src data:",
  "connect-src 'self'",
  "base-uri 'none'",
  "form-action 'none'",
].join("; ");
let html = read(path.join(root, "page/notebook.html"));
// The page's own tags are matched as Prettier writes them (a space before "/>", attributes in this order). A tag that is
// not found stops the build: left in place, the built page would carry no CSP and would ask for /static files it cannot get.
const CSS_LINK = /<link rel="stylesheet" href="\/static\/notebook\.css"\s*\/?>/;
const JS_TAG = /<script src="\/static\/notebook\.js" defer><\/script>/;
for (const [what, re] of [
  ["the stylesheet link", CSS_LINK],
  ["the notebook.js script tag", JS_TAG],
])
  if (!re.test(html))
    throw new Error(
      `page/notebook.html has no ${what} the build knows how to replace`,
    );
html = html.replace(
  CSS_LINK,
  () =>
    `<meta http-equiv="Content-Security-Policy" content="${csp}">\n<style>${css}</style>`,
);
html = html.replace(JS_TAG, "");
const footer = `<footer class="licence small">This page carries the L4 engine (build ${version}, sha256 ${wasmSha.slice(0, 16)}…), built from <a href="https://github.com/legalese/l4-ide" rel="noreferrer">legalese/l4-ide</a> (Apache-2.0). The engine includes tree-diff (GPL-2.0-or-later); its source is at <a href="https://hackage.haskell.org/package/tree-diff" rel="noreferrer">hackage.haskell.org/package/tree-diff</a>. The logic-map renderer is l4-ide's own (Apache-2.0).</footer>`;
html = html.replace(
  "</body>",
  () => `${footer}
<script type="text/plain" id="engine-worker-src">${workerSrc}</script>
<script type="text/plain" id="wasm-b64" data-version="${version}" data-sha256="${wasmSha}">${b64}</script>
<script>${execScripts[0]}</script>
<script>${execScripts[1]}</script>
<script>${execScripts[2]}</script>
</body>`,
);
fs.writeFileSync(out, html);
console.log(
  `wrote ${out}: ${(html.length / 1048576).toFixed(2)} MB; engine ${version} sha256 ${wasmSha.slice(0, 16)}; wasm ${(wasm.length / 1048576).toFixed(1)} MB -> base64 gzip ${(b64.length / 1048576).toFixed(1)} MB; renderer ${ladderJs.length} B`,
);
