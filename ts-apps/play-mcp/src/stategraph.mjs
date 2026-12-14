// Process drawings: the compiler's own state graph, as DOT from the drawing engine, drawn as SVG with Graphviz in Node.
//
// The renderer is NOT imported from node_modules (this package has no package.json, on purpose: the repo's lockfile is
// untouched). It is loaded from PLAY_MCP_STATEGRAPH_DIR, a copy of the @viz-js/viz package (its dist/ and package.json,
// whose "type": "module" makes dist/viz.js load as a module) with a PINNED.json naming the version, as the ladder renderer
// is loaded from PLAY_MCP_RENDERER_DIR (render.mjs). @viz-js/viz is Graphviz compiled to WebAssembly and embedded in one
// JavaScript file: no .wasm asset, no worker, no fetch.
//
// The approach is ts-shared/state-graph-render/src/index.ts (the wrapper the VS Code and jl4-web "Show state graph" panels
// use, read at l4-ide d94be345de): one Graphviz instance, render with the `dot` engine to `svg`, drop the XML prologue, drop
// the opaque white rectangle Graphviz paints behind the graph. The wrapper is TypeScript with a bare `@viz-js/viz` import, which
// Node cannot resolve from here, so its few lines are repeated (in stategraph-worker.mjs).
//
// Unlike the wrapper, which runs in a browser tab or the editor's host, this runs in a server that other people's notebooks
// share, and Graphviz's layout is synchronous and super-linear in the size of the graph (measured 2026-12-15 on a Mac, DOT
// from nested choices: 129 KB in 0.2 s, 261 KB in 1.1 s, 531 KB in 8.4 s). So it runs in a
// worker thread with a time limit, like the engine, and a graph over MAX_DOT_BYTES is not given to it at all.
import { createEngine } from "./engine.mjs";

/**
 * The largest DOT that is drawn, in bytes (decided by Claude 2026-12-15, pending Meng's review): 128 KiB. The largest graph of
 * the Singapore Legal Profession Act Part VII encodings is 20,370 bytes (31 rules in the unstable file, 30 in the main slice,
 * the largest 11,737), so the limit is 6 times that; the layout of a graph at the limit took 0.2 s.
 */
export const MAX_DOT_BYTES = 128 * 1024;
/** How long Graphviz may take on one graph before its thread is stopped, in ms. */
export const RENDER_TIMEOUT_MS = 10_000;
/**
 * The most graphs outstanding at the renderer, one laid out and the rest waiting (decided by Claude 2026-12-15, pending Meng's
 * review): 4. A fifth is turned away at once with `busy`. Each graph arrives only after a call to the drawing engine, which has six
 * slots, so the queue could not be deep for long; the limit is there so that it cannot be, whatever else changes.
 */
export const MAX_RENDER_PENDING = 4;

/**
 * The Graphviz renderer behind a worker thread: render(dot) resolves with an inline `<svg>…</svg>` and rejects with Graphviz's
 * own words when it refuses the DOT, or, after timeoutMs, with an error whose `timeout` is true: the thread is TERMINATED (which
 * stops a layout that never ends) and a fresh one starts for the next call. Calls are serialised.
 */
export function createRenderer(
  dir,
  {
    timeoutMs = RENDER_TIMEOUT_MS,
    log = () => {},
    maxPending = MAX_RENDER_PENDING,
  } = {},
) {
  if (!dir)
    throw new Error(
      "no state-graph renderer configured (PLAY_MCP_STATEGRAPH_DIR is not set)",
    );
  let pending = 0;
  const eng = createEngine(dir, {
    timeoutMs,
    log,
    worker: new URL("./stategraph-worker.mjs", import.meta.url),
    label: "the state-graph renderer",
    timeoutMessage: (_fn, secs) =>
      `too large to draw: Graphviz did not finish laying it out within ${secs} s, so it was stopped`,
  });
  return {
    /**
     * An error from here is either safe to show the caller (Graphviz's own words when it refuses the DOT, or "too large to draw"
     * when it ran out of time) or it is the server's business: the renderer would not load, or its thread died. The reason of the
     * second kind, which names the server's files, goes to the log; the caller is told only that the renderer is not working,
     * and `retry` is true, because a renderer repaired while the server runs should be asked again.
     */
    async render(dot) {
      if (pending >= maxPending)
        throw Object.assign(
          new Error(
            `the renderer is busy: ${pending} graphs are already waiting to be drawn; try again in a moment`,
          ),
          { busy: true, retry: true },
        );
      pending++;
      try {
        return await eng.call("render", [dot]);
      } catch (e) {
        const message = String((e && e.message) || e);
        if (e?.timeout || message.startsWith("Graphviz could not render"))
          throw e;
        log(`state-graph renderer: ${message}`);
        throw Object.assign(
          new Error(
            "the state-graph renderer is not working on this server (the reason is in the server's log)",
          ),
          { retry: true },
        );
      } finally {
        pending--;
      }
    },
    close: () => eng.close(),
  };
}

// ---------------------------------------------------------------------------------------------------------------------
// DOT to a small structure, for Claude. The dialect is the one L4.StateGraph.Dot emits through the graphviz library:
//   digraph { graph [..]; node [..]; edge [..]; <id> [label="..", shape=.., fillcolor=".."]; <id> -> <id> [label="..", ..]; }
// Statements end in ";", ids are integers, attribute values are quoted strings (escapes \n, \", \\) or bare words.
// A later attribute of the same name wins, as in Graphviz (every node carries `fillcolor=white` and then its own colour).

// A bare identifier is whatever runs up to whitespace, a quote, punctuation or an arrow. DOT defines it as letters (any byte from
// 128 up counts as one, so letters of any script), digits and underscores, or a numeral, which is narrower than that; the
// compiler's graph library prints a one-word title or label unquoted (`label=über`), and this reads it, as Graphviz does.
const TOKEN =
  /\s+|("(?:[^"\\]|\\[\s\S])*")|(->)|([{}[\];=,])|((?:(?!->)[^\s"{}[\];=,])+)/y;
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
