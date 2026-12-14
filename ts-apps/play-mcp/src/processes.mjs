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
import { AsyncLocalStorage } from "node:async_hooks";
import { stitch, locate } from "./notebook.mjs";
import { parseDot, MAX_DOT_BYTES } from "./stategraph.mjs";

export const STATE_GRAPH_LENS = "l4.stateGraph";
const URI = "file:///notebook.l4";
const KEEP_NOTEBOOKS = 8; // notebooks whose drawings are kept in memory; the oldest are dropped
/**
 * The most rules of one notebook version that are listed, and so drawn (decided by Claude 2026-12-15, pending Meng's review):
 * 60, twice the 30 of the Part VII main slice (31 in the unstable file). The rest are counted and left out.
 */
export const MAX_RULES = 60;
/**
 * The most calls outstanding at the drawing engine, one running and the rest waiting for it (the engine is one thread that every
 * notebook shares): a call that would be the seventh is turned away at once, with `busy`. So a call waits behind at most five
 * others, each stopped after the engine's own 20 s: 100 s at the very worst, and about 8 s at the 1.6 s a rule costs on Part VII.
 */
export const MAX_PENDING = 6;
/**
 * The most of those slots one address may hold at once (decided by Claude 2026-12-15, pending Meng's review): 2 of 6. An address
 * that keeps its calls coming leaves four slots to others, two addresses leave two, three can fill the engine. Without it one
 * address refilled all six the moment each was freed, and a notebook from another address was answered "busy" for as long as
 * that went on (measured by the review: three minutes without a single list).
 */
export const MAX_PER_ADDRESS = 2;
/**
 * Who a request came from, for the limits that are per address: the HTTP door runs each request inside
 * callerContext.run({address}, ...), and every call to the drawing engine reads it here, wherever the request entered (the page's
 * `processes`, the page's `draw`, Claude's `draw` over /mcp), so no route goes round a limit. No context, as with the stdio door,
 * means no per-address limit.
 */
export const callerContext = new AsyncLocalStorage();
/**
 * The most calls to the drawing engine one address may make, [calls, window in ms] (decided by Claude 2026-12-15, pending Meng's
 * review): 300 in 10 minutes, a call every 2 s. Only calls that reach the engine count; an answer from the cache does not.
 */
export const DRAW_RATE = [300, 600_000];
export const LIMIT_NOTE =
  'A state whose label begins "HENCE of" is a stub: that rule takes what follows as an input, so the drawing stops there although the rule goes on.';

/**
 * drawEngine: a createEngine of the drawing build, or null (then nothing here is available).
 * render(dot): DOT to an inline SVG, in a worker thread with a time limit (createRenderer in stategraph.mjs); null without
 *   PLAY_MCP_STATEGRAPH_DIR, and then a drawing still has its DOT and structure, and its SVG says why it is missing.
 * maxDotBytes: a graph whose DOT is longer is not drawn, and is not parsed or returned either (tests lower and raise it).
 * errorCount(store, s, text): how many errors the MAIN engine's check finds in this version (cached by the caller).
 * maxRules, maxPending, maxPerAddress, rate: see MAX_RULES, MAX_PENDING, MAX_PER_ADDRESS and DRAW_RATE.
 */
export function createProcesses({
  drawEngine,
  render = null,
  errorCount,
  maxDotBytes = MAX_DOT_BYTES,
  maxRules = MAX_RULES,
  maxPending = MAX_PENDING,
  maxPerAddress = MAX_PER_ADDRESS,
  rate = DRAW_RATE,
}) {
  let pending = 0;
  const windows = new Map(); // address -> {start, n}: the rate limit's fixed windows
  const held = new Map(); // address -> how many of the outstanding calls are its
  /**
   * Every call to the drawing engine goes through here, so that no address makes more than `rate` of them, and no more than
   * maxPending are ever outstanding. A call that is refused never reaches the engine and is not counted.
   */
  const callEngine = async (fn, args) => {
    const address = callerContext.getStore()?.address;
    let w = null;
    if (address !== undefined) {
      const now = Date.now();
      w = windows.get(address);
      if (!w || now - w.start > rate[1]) {
        if (windows.size > 50_000) windows.clear();
        w = { start: now, n: 0 };
        windows.set(address, w);
      }
      if (w.n >= rate[0])
        throw Object.assign(
          new Error(
            "too many requests to the drawing engine from here; try again in a few minutes",
          ),
          { rateLimited: true },
        );
    }
    if (address !== undefined && (held.get(address) ?? 0) >= maxPerAddress)
      throw Object.assign(
        new Error(
          `the drawing engine is busy with ${held.get(address)} calls of yours; try again in a moment`,
        ),
        { busy: true },
      );
    if (pending >= maxPending)
      throw Object.assign(
        new Error(
          `the drawing engine is busy: ${pending} calls are already waiting for it; try again in a moment`,
        ),
        { busy: true },
      );
    pending++;
    if (w) w.n++;
    if (address !== undefined) held.set(address, (held.get(address) ?? 0) + 1);
    try {
      return await drawEngine.call(fn, args);
    } finally {
      pending--;
      if (address !== undefined) {
        const left = (held.get(address) ?? 1) - 1;
        if (left > 0) held.set(address, left);
        else held.delete(address);
      }
    }
  };
  const cache = new Map(); // store.dir -> {version, listP, drawn: Map(name -> Promise<drawing>)}
  const slot = (store, s) => {
    let c = cache.get(store.dir);
    // A call that read an older version than the one kept (a slow request that began before an edit) is answered from a slot of
    // its own, which is not kept: replacing the newer version's entry with it would throw away drawings the next call needs.
    if (c && c.version > s.version)
      return { version: s.version, listP: null, drawn: new Map() };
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

    /**
     * {errors, functions:[{function, cell}], omitted} for this version: the rules with a process graph, in source order, the
     * first maxRules of them; `omitted` is how many more there were.
     */
    async list(store, s) {
      const c = slot(store, s);
      c.listP ??= (async () => {
        const { text, spans } = stitch(s.cells);
        const errors = await errorCount(store, s, text);
        if (errors > 0) return { errors, functions: [], omitted: 0 };
        const lenses = JSON.parse(
          await callEngine("l4_code_lenses", [text, URI, s.version]),
        );
        const all = lenses
          .filter((l) => l.command?.id === STATE_GRAPH_LENS)
          .map((l) => ({
            function: l.command.arguments[1],
            cell: locate(spans, l.range?.startLineNumber ?? 1)?.cell ?? null,
          }));
        return {
          errors,
          functions: all.slice(0, maxRules),
          omitted: Math.max(0, all.length - maxRules),
        };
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
            await callEngine("l4_state_graph_by_name", [text, name]),
          );
          if (!r.dot)
            return {
              function: name,
              error: r.error || "the engine gave no graph",
              notFound: !!r.notFound,
            };
          const dotBytes = Buffer.byteLength(r.dot, "utf8"); // bytes, as the limit and its message say, not UTF-16 code units
          if (dotBytes > maxDotBytes)
            return {
              function: name,
              error: `too large to draw: its graph is ${dotBytes} bytes of DOT, over the limit of ${maxDotBytes}`,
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
        (e) => {
          // A failure that is the same next time (Graphviz refusing this DOT, a layout that ran out of time) is remembered with
          // the drawing; one that may not be (the renderer would not start) is asked again on the next call.
          if (e?.retry) d.svgP = undefined;
          return e?.busy
            ? { svgBusy: e }
            : { svgError: String(e.message || e) };
        },
      );
      const r = await d.svgP;
      // The renderer's own queue is full: a wait for the caller, like the engine's, and not a figure's error.
      if (r.svgBusy) throw r.svgBusy;
      return { ...d, ...r };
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
