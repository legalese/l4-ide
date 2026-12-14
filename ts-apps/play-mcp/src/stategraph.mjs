// Process drawings: the compiler's own state graph, as DOT from the drawing engine, drawn as SVG with Graphviz in Node.
//
// The renderer is NOT imported from node_modules (this package has no package.json, on purpose: the repo's lockfile is
// untouched). It is loaded from PLAY_MCP_STATEGRAPH_DIR, a copy of the @viz-js/viz package (its dist/ and package.json,
// whose "type": "module" makes dist/viz.js load as a module) with a PINNED.json naming the version, as the ladder renderer
// is loaded from PLAY_MCP_RENDERER_DIR (render.mjs). @viz-js/viz is Graphviz compiled to WebAssembly and embedded in one
// JavaScript file: no .wasm asset, no worker, no fetch.
//
// The approach is ts-shared/state-graph-render/src/index.ts (the wrapper the VS Code and jl4-web "Show state graph" panels
// use, read at l4-ide d94be345de): one Graphviz instance per process, render with the `dot` engine to `svg`, drop the XML
// prologue, drop the opaque white rectangle Graphviz paints behind the graph. The wrapper is TypeScript with a bare
// `@viz-js/viz` import, which Node cannot resolve from here, so its few lines are repeated.
import path from "node:path";
import fs from "node:fs";
import { pathToFileURL } from "node:url";

const vizByDir = new Map(); // dir -> Promise<{viz, graphvizVersion}>
function loadViz(dir) {
  if (!dir)
    throw new Error(
      "no state-graph renderer configured (PLAY_MCP_STATEGRAPH_DIR is not set)",
    );
  let p = vizByDir.get(dir);
  if (!p) {
    p = import(pathToFileURL(path.join(dir, "dist/viz.js")).href)
      .then(async (m) => ({
        viz: await m.instance(),
        graphvizVersion: m.graphvizVersion,
      }))
      .catch((e) => {
        vizByDir.delete(dir); // a later call may find the directory repaired
        throw new Error(
          `the state-graph renderer in ${dir} did not load: ${String(e.message || e)}`,
        );
      });
    vizByDir.set(dir, p);
  }
  return p;
}

/** What the renderer directory says it is: {version, graphvizVersion}, for the page to show and the README to state. */
export async function rendererInfo(dir) {
  const { graphvizVersion } = await loadViz(dir);
  let version = null;
  try {
    version = JSON.parse(
      fs.readFileSync(path.join(dir, "PINNED.json"), "utf8"),
    ).version;
  } catch {
    /* PINNED.json is optional here; the build that copied the files is the one that insists on it */
  }
  return { version, graphvizVersion };
}

/** Everything before the `<svg` start tag: XML declaration, DOCTYPE, comments. */
const stripPrologue = (svg) => {
  const at = svg.indexOf("<svg");
  return at < 0 ? svg : svg.slice(at);
};
/** Graphviz's first drawing element is a white polygon covering the canvas: remove exactly that one element. */
const stripBackground = (svg) =>
  svg.replace(
    /<polygon fill="white" stroke="(?:none|transparent)" points="[^"]*"\/>\n?/,
    "",
  );

/**
 * DOT (as the compiler's `stateGraphToDot` writes it) to an inline-ready `<svg>…</svg>`. Rejects with Graphviz's own words
 * when it refuses the input. The result is plain Graphviz output (g, polygon, ellipse, path, text, title); the page still
 * passes it through its SVG sanitiser before inserting it.
 */
export async function renderStateGraphSvg(dir, dot) {
  const { viz } = await loadViz(dir);
  const r = viz.render(dot, { format: "svg", engine: "dot" });
  if (r.status !== "success")
    throw new Error(
      `Graphviz could not render the state graph: ${r.errors
        .filter((e) => e.level !== "warning")
        .map((e) => e.message.trim())
        .join("; ")}`,
    );
  return stripBackground(stripPrologue(r.output));
}

// ---------------------------------------------------------------------------------------------------------------------
// DOT to a small structure, for Claude. The dialect is the one L4.StateGraph.Dot emits through the graphviz library:
//   digraph { graph [..]; node [..]; edge [..]; <id> [label="..", shape=.., fillcolor=".."]; <id> -> <id> [label="..", ..]; }
// Statements end in ";", ids are integers, attribute values are quoted strings (escapes \n, \", \\) or bare words.
// A later attribute of the same name wins, as in Graphviz (every node carries `fillcolor=white` and then its own colour).

const TOKEN =
  /\s+|("(?:[^"\\]|\\[\s\S])*")|(->)|([{}[\];=,])|(-?[A-Za-z0-9_.#]+)/y;
function tokenize(src) {
  const out = [];
  TOKEN.lastIndex = 0;
  while (TOKEN.lastIndex < src.length) {
    const at = TOKEN.lastIndex;
    const m = TOKEN.exec(src);
    if (!m)
      throw new Error(
        `unexpected character ${JSON.stringify(src[at])} in the DOT at offset ${at}`,
      );
    if (m[1] !== undefined)
      out.push({
        t: "id",
        v: m[1]
          .slice(1, -1)
          .replace(/\\([\s\S])/g, (_, c) => (c === "n" ? "\n" : c)),
      });
    else if (m[2]) out.push({ t: "->" });
    else if (m[3]) out.push({ t: m[3] });
    else if (m[4] !== undefined) out.push({ t: "id", v: m[4] });
  }
  return out;
}

/** The kind a node's drawing says it is (L4.StateGraph.Dot.stateToNode: shape and fill), "state" when it says nothing. */
function kindOf(shape, fill) {
  if (shape === "doublecircle")
    return fill === "#d4edda"
      ? "fulfilled"
      : fill === "#f8d7da"
        ? "breach"
        : "terminal";
  if (shape === "diamond")
    return fill === "#e6dcf5"
      ? "all_of"
      : fill === "#fde8cc"
        ? "one_of"
        : "junction";
  return fill === "#e8f4fd" ? "initial" : "state";
}

/**
 * The states and transitions in a state graph's DOT:
 * {title, states:[{id, label, kind, dead_end?}], transitions:[{from, to, label, style}]}.
 * `dead_end` marks a state whose label begins "HENCE of": the compiler draws a rule that takes what follows as an input
 * as a stub that stops there, although the rule goes on (a known limit of the drawing, not of the law).
 * Throws on DOT it cannot read, loudly: a drawing is never summarised from a half-read graph.
 */
export function parseDot(dot) {
  const tk = tokenize(dot);
  let i = 0;
  const peek = () => tk[i];
  const next = () => tk[i++];
  const expect = (t) => {
    const x = next();
    if (!x || x.t !== t)
      throw new Error(
        `the DOT is not as expected: wanted ${t}, found ${x ? x.t : "the end"}`,
      );
    return x;
  };
  const attrs = () => {
    const a = {};
    expect("[");
    while (peek() && peek().t !== "]") {
      const k = expect("id").v;
      expect("=");
      a[k] = expect("id").v;
      if (peek() && (peek().t === "," || peek().t === ";")) next();
    }
    expect("]");
    return a;
  };
  const head = expect("id").v;
  if (head !== "digraph")
    throw new Error(
      `the DOT is not a digraph (it begins ${JSON.stringify(head)})`,
    );
  if (peek() && peek().t === "id") next(); // an optional graph name
  expect("{");
  const graph = {},
    nodes = new Map(),
    edges = [];
  const node = (id) => {
    if (!nodes.has(id)) nodes.set(id, { id, attrs: {} });
    return nodes.get(id);
  };
  while (peek() && peek().t !== "}") {
    const first = expect("id").v;
    if (["graph", "node", "edge"].includes(first) && peek().t === "[") {
      const a = attrs();
      if (first === "graph") Object.assign(graph, a);
    } else if (peek().t === "->") {
      const chain = [first];
      while (peek().t === "->") {
        next();
        chain.push(expect("id").v);
      }
      const a = peek().t === "[" ? attrs() : {};
      for (let k = 0; k + 1 < chain.length; k++) {
        node(chain[k]);
        node(chain[k + 1]);
        edges.push({ from: chain[k], to: chain[k + 1], attrs: a });
      }
    } else if (peek().t === "[") Object.assign(node(first).attrs, attrs());
    else if (peek().t === "=") {
      next();
      graph[first] = expect("id").v;
    } else node(first);
    if (peek() && peek().t === ";") next();
  }
  expect("}");
  return {
    title: graph.label ?? null,
    states: [...nodes.values()].map((n) => {
      const label = n.attrs.label ?? n.id;
      return {
        id: Number.isNaN(Number(n.id)) ? n.id : Number(n.id),
        label,
        kind: kindOf(n.attrs.shape, n.attrs.fillcolor),
        ...(label.startsWith("HENCE of") ? { dead_end: true } : {}),
      };
    }),
    transitions: edges.map((e) => ({
      from: Number.isNaN(Number(e.from)) ? e.from : Number(e.from),
      to: Number.isNaN(Number(e.to)) ? e.to : Number(e.to),
      label: e.attrs.label ?? "",
      style: e.attrs.style ?? "solid",
    })),
  };
}
