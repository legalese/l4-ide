// Logic maps (ladder diagrams) as SVG, drawn in Node with l4-ide's own renderer.
// The renderer is NOT imported from ts-shared directly: its relative imports end in .js, which Node cannot resolve to
// the .ts sources. It is loaded from PLAY_MCP_RENDERER_DIR, a copy with `core/` and `svg/` whose imports end in .ts:
// the ladder kit's vendor/ladder/ (Apache-2.0; the LICENSE and PINNED.json beside it name the l4-ide commit it came from).
// Node 24+ strips the types itself; nothing is compiled or installed.
import path from "node:path";
import { pathToFileURL } from "node:url";

let modsP = null;
function load(dir) {
  const imp = (rel) => import(pathToFileURL(path.join(dir, rel)).href);
  modsP ??= Promise.all([
    imp("core/viz-adapter.ts"),
    imp("core/layout.ts"),
    imp("core/types.ts"),
    imp("svg/svg.ts"),
    imp("svg/palette.ts"),
  ]).catch((e) => {
    modsP = null;
    throw e;
  });
  return modsP;
}

/** Backticks are L4's quoting, not part of a name: take them off the labels after decoding (as the kit's render.mjs does). */
function plainLabels(v) {
  if (Array.isArray(v)) return v.map(plainLabels);
  if (v && typeof v === "object")
    return Object.fromEntries(
      Object.entries(v).map(([k, x]) => [
        k,
        k === "label" && typeof x === "string"
          ? x.replaceAll("`", "")
          : plainLabels(x),
      ]),
    );
  return v;
}

export async function renderLadder(dir, funDecl, { dark = false } = {}) {
  if (!dir)
    throw new Error(
      "no ladder renderer configured (PLAY_MCP_RENDERER_DIR is not set)",
    );
  const [adapter, lay, types, svg, pal] = await load(dir);
  const dec = adapter.fromVizFunDecl(funDecl, { calls: "leaf" });
  const spec = types.defaultViewSpec({
    orient: "LR",
    headAsSink: false,
    showCurrent: false,
  });
  const scene = lay.layout(plainLabels(dec.fn), spec, lay.estimateMetrics);
  return svg.sceneToSvg(scene, dark ? pal.DARK_PALETTE : pal.SCREEN_PALETTE);
}
