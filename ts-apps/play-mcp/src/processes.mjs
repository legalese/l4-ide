// The server side of the Processes block: one drawing per regulative rule (PARTY ... MUST/MAY ... HENCE/LEST), the compiler's
// own state graph.
//
// Two engines (ruled 2026-12-14): checking and running stay on the main engine (PLAY_MCP_ENGINE_DIR); the drawings come from a SECOND engine,
// an unstable build that exports l4_state_graph_by_name (PLAY_MCP_DRAW_ENGINE_DIR), so the Notebook keeps its promise that it
// checks what `main` reads. The second engine only ever draws: nothing it says is a diagnostic or a result.
//
// Which rules get a drawing: the ones the drawing engine offers a state-graph code lens for (command id "l4.stateGraph",
// whose arguments are [document, name]; jl4-core/src/L4/API.hs l4CodeLenses and L4/StateGraph/Lens.hs), and a rule is drawn
// only when the main engine's check has no errors, as the logic maps are.
//
// The cost is one engine call per rule, and each call checks the whole notebook again (about 2 s a call on a notebook of
// 56 KB with 30 rules: see README.md). So the drawings are computed one rule at a time, cached per notebook version, and the
// page asks for them one at a time and stops when the notebook has moved on.
import { stitch, locate } from "./notebook.mjs";
import { parseDot, MAX_DOT_BYTES } from "./stategraph.mjs";

export const STATE_GRAPH_LENS = "l4.stateGraph";
const URI = "file:///notebook.l4";
const KEEP_NOTEBOOKS = 8; // notebooks whose drawings are kept in memory; the oldest are dropped
export const LIMIT_NOTE =
  'A state whose label begins "HENCE of" is a stub: that rule takes what follows as an input, so the drawing stops there although the rule goes on.';

/**
 * drawEngine: a createEngine of the drawing build, or null (then nothing here is available).
 * render(dot): DOT to an inline SVG, in a worker thread with a time limit (createRenderer in stategraph.mjs); null without
 *   PLAY_MCP_STATEGRAPH_DIR, and then a drawing still has its DOT and structure, and its SVG says why it is missing.
 * maxDotBytes: a graph whose DOT is longer is not drawn, and is not parsed or returned either (tests lower and raise it).
 * errorCount(store, s, text): how many errors the MAIN engine's check finds in this version (cached by the caller).
 */
export function createProcesses({
  drawEngine,
  render = null,
  errorCount,
  maxDotBytes = MAX_DOT_BYTES,
}) {
  const cache = new Map(); // store.dir -> {version, listP, drawn: Map(name -> Promise<drawing>)}
  const slot = (store, s) => {
    let c = cache.get(store.dir);
    if (!c || c.version !== s.version)
      c = { version: s.version, listP: null, drawn: new Map() };
    cache.delete(store.dir); // re-insert: the Map's order is the recency order
    cache.set(store.dir, c);
    while (cache.size > KEEP_NOTEBOOKS) cache.delete(cache.keys().next().value);
    return c;
  };

  return {
    available: !!drawEngine,
    engineVersion: () => drawEngine?.version ?? null,

    /** {errors, functions:[{function, cell}]} for this version: the rules with a process graph, in source order. */
    async list(store, s) {
      const c = slot(store, s);
      c.listP ??= (async () => {
        const { text, spans } = stitch(s.cells);
        const errors = await errorCount(store, s, text);
        if (errors > 0) return { errors, functions: [] };
        const lenses = JSON.parse(
          await drawEngine.call("l4_code_lenses", [text, URI, s.version]),
        );
        const functions = lenses
          .filter((l) => l.command?.id === STATE_GRAPH_LENS)
          .map((l) => ({
            function: l.command.arguments[1],
            cell: locate(spans, l.range?.startLineNumber ?? 1)?.cell ?? null,
          }));
        return { errors, functions };
      })().catch((e) => {
        c.listP = null; // an engine that timed out is tried again, not remembered
        throw e;
      });
      return c.listP;
    },

    /**
     * One rule's drawing, for the name exactly as `list` spells it: {function, engine, dot, structure} (and svg, or svgError,
     * when asked), or {function, error, notFound?} when the engine has no graph for it.
     * A call that throws (the engine was stopped) is not remembered.
     */
    async draw(store, s, name, { svg = false } = {}) {
      const c = slot(store, s);
      let p = c.drawn.get(name);
      if (!p) {
        p = (async () => {
          const { text } = stitch(s.cells);
          const r = JSON.parse(
            await drawEngine.call("l4_state_graph_by_name", [text, name]),
          );
          if (!r.dot)
            return {
              function: name,
              error: r.error || "the engine gave no graph",
              notFound: !!r.notFound,
            };
          if (r.dot.length > maxDotBytes)
            return {
              function: name,
              error: `too large to draw: its graph is ${r.dot.length} bytes of DOT, over the limit of ${maxDotBytes}`,
              tooLarge: true,
            };
          let structure;
          try {
            structure = parseDot(r.dot);
          } catch (e) {
            return {
              function: name,
              error: `the graph's DOT could not be read: ${String(e.message || e)}`,
            };
          }
          return {
            function: name,
            engine: drawEngine.version,
            dot: r.dot,
            structure,
          };
        })().catch((e) => {
          c.drawn.delete(name);
          throw e;
        });
        c.drawn.set(name, p);
      }
      const d = await p;
      if (!svg || !d.dot) return d;
      d.svgP ??= (
        render
          ? render(d.dot)
          : Promise.reject(
              new Error(
                "no state-graph renderer configured (PLAY_MCP_STATEGRAPH_DIR is not set)",
              ),
            )
      ).then(
        (x) => ({ svg: x }),
        (e) => ({ svgError: String(e.message || e) }),
      );
      return { ...d, ...(await d.svgP) };
    },
  };
}

/** What the page needs of a drawing (no DOT, no structure): the figure's SVG or the reason there is none, and its size. */
export function pageEntry(f, d) {
  const st = d.structure;
  return {
    function: f.function,
    cell: f.cell,
    engine: d.engine ?? null,
    svg: d.svg ?? null,
    error: d.error ?? d.svgError ?? null,
    states: st ? st.states.length : null,
    transitions: st ? st.transitions.length : null,
    dead_ends: st ? st.states.filter((x) => x.dead_end).length : null,
  };
}
