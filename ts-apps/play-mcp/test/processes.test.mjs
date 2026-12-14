// The Processes block's server side: DOT to a structure and to SVG, the cache and its refusals (with a fake drawing engine,
// so these run anywhere), and the real thing through createServer with the real engines.
//   PLAY_MCP_TEST_TMP            where to make throwaway notebook directories (removed at the end)
//   PLAY_MCP_ENGINE_DIR          the main engine; without it the createServer tests with engines are SKIPPED, and say so
//   PLAY_MCP_DRAW_ENGINE_DIR     an unstable engine that exports l4_state_graph_by_name (a CI artifact of unstable at 60f9d011 or later)
//   PLAY_MCP_STATEGRAPH_DIR      a copy of @viz-js/viz (dist/ and package.json); without it the SVG tests are SKIPPED, and say so
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { createServer, toolsFor } from "../src/tools.mjs";
import { openRooms } from "../src/rooms.mjs";
import { openStore } from "../src/store.mjs";
import { startHttpDoor } from "../src/http-door.mjs";
import { createEngine } from "../src/engine.mjs";
import { createProcesses, pageEntry } from "../src/processes.mjs";
// A namespace, so that a name a test needs that the code under it does not have yet fails that test and not the whole file.
import * as SG from "../src/stategraph.mjs";
import * as PM from "../src/processes.mjs";
const { parseDot } = SG;

const tmpRoot = fs.mkdtempSync(
  path.join(process.env.PLAY_MCP_TEST_TMP || os.tmpdir(), "play-mcp-proc-"),
);
test.after(() => fs.rmSync(tmpRoot, { recursive: true, force: true }));
const MAIN = process.env.PLAY_MCP_ENGINE_DIR,
  DRAW = process.env.PLAY_MCP_DRAW_ENGINE_DIR,
  VIZ = process.env.PLAY_MCP_STATEGRAPH_DIR;
const skip = (ok, why) => (ok ? false : `SKIPPED: ${why}`);
const versionOf = (dir) => {
  for (const f of ["wasm-version.txt", "version.txt"])
    try {
      return fs.readFileSync(path.join(dir, f), "utf8").trim();
    } catch {
      /* next */
    }
  return null;
};

// A graph in the dialect L4.StateGraph.Dot emits: invented names, so no statute text is copied into the repo. State 4 is the
// stub the compiler draws for a rule that takes what follows as an input.
const DOT = `digraph {
    graph [rankdir=TB
          ,label="a \\"sale\\" rule"
          ,labelloc=t
          ,fontname=Helvetica
          ,fontsize=14];
    node [fontname=Helvetica
         ,fontsize=11];
    edge [fontname=Helvetica
         ,fontsize=10];
    0 [label="initial\\nIF: ONE OF"
      ,fillcolor=white
      ,style=filled
      ,shape=diamond
      ,fillcolor="#fde8cc"];
    1 [label="Buyer must\\npay 100"
      ,fillcolor=white
      ,style=filled
      ,shape=ellipse
      ,fillcolor="#e8f4fd"];
    2 [label=Fulfilled
      ,fillcolor=white
      ,style=filled
      ,shape=doublecircle
      ,fillcolor="#d4edda"];
    3 [label=Breach
      ,fillcolor=white
      ,style=filled
      ,shape=doublecircle
      ,fillcolor="#f8d7da"];
    4 [label="HENCE of Seller must\\ndeliver"
      ,fillcolor=white
      ,style=filled
      ,shape=ellipse
      ,fillcolor="#ffffff"];
    0 -> 1 [label="IF paid; a;b [x]"
           ,color="#e8850c"
           ,style=dotted];
    1 -> 2 [label="Buyer MUST pay 100 [14]"
           ,color="#28a745"
           ,style=solid];
    1 -> 3 [label="timeout [14]"
           ,color="#dc3545"
           ,style=dashed];
    1 -> 4 [label="Seller MUST deliver"
           ,color="#28a745"];
}`;

test("parseDot reads the compiler's dialect: states with their kinds, transitions with their labels, escapes, the stub", () => {
  const g = parseDot(DOT);
  assert.equal(g.title, 'a "sale" rule');
  assert.deepEqual(
    g.states.map((s) => [s.id, s.kind, s.dead_end ?? false]),
    [
      [0, "one_of", false],
      [1, "initial", false],
      [2, "fulfilled", false],
      [3, "breach", false],
      [4, "state", true],
    ],
  );
  assert.equal(g.states[0].label, "initial\nIF: ONE OF");
  assert.deepEqual(g.transitions, [
    { from: 0, to: 1, label: "IF paid; a;b [x]", style: "dotted" },
    { from: 1, to: 2, label: "Buyer MUST pay 100 [14]", style: "solid" },
    { from: 1, to: 3, label: "timeout [14]", style: "dashed" },
    { from: 1, to: 4, label: "Seller MUST deliver", style: "solid" },
  ]);
});

test("parseDot refuses what it cannot read, loudly: not a digraph, a string that never closes, a cut-off graph", () => {
  assert.throws(() => parseDot("graph { a }"), /not a digraph/);
  assert.throws(
    () => parseDot('digraph { 0 [label="never closed] }'),
    /unexpected character/,
  );
  assert.throws(() => parseDot('digraph { 0 [label="a"'), /not as expected/);
  assert.throws(() => parseDot(""), /not as expected/);
});

test(
  "the structure's counts agree with Graphviz's own reading of the same DOT",
  {
    skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set"),
  },
  async () => {
    const m = await import(pathToFileURL(path.join(VIZ, "dist/viz.js")).href);
    const viz = await m.instance();
    const j = JSON.parse(
      viz.render(DOT, { format: "json", engine: "dot" }).output,
    );
    const g = parseDot(DOT);
    assert.deepEqual(
      g.states.map((s) => [String(s.id), s.label.replaceAll("\n", "\\n")]),
      j.objects.map((o) => [o.name, o.label ?? o.name]),
    );
    assert.deepEqual(
      g.transitions.map((t) => [
        String(t.from),
        String(t.to),
        t.label,
        t.style,
      ]),
      j.edges.map((e) => [
        j.objects[e.tail].name,
        j.objects[e.head].name,
        e.label ?? "",
        e.style ?? "solid",
      ]),
    );
  },
);

test(
  "the renderer gives an inline <svg>: no XML prologue, no white background, the words of the graph; a bad DOT is refused in Graphviz's words",
  {
    skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set"),
  },
  async () => {
    const r = SG.createRenderer(VIZ);
    try {
      const svg = await r.render(DOT);
      assert.ok(svg.startsWith("<svg "), svg.slice(0, 60));
      assert.ok(!svg.includes("<?xml") && !svg.includes("<!DOCTYPE"));
      assert.ok(
        !/<polygon fill="white" stroke="none"/.test(svg),
        "the white canvas is gone",
      );
      for (const word of ["Fulfilled", "Breach", "Buyer MUST pay 100 [14]"])
        assert.ok(svg.includes(word), `${word} is drawn`);
      assert.ok(!/<script|<foreignObject|\son[a-z]+=/i.test(svg));
      await assert.rejects(
        r.render("digraph { 0 -> }"),
        /Graphviz could not render the state graph/,
      );
    } finally {
      await r.close();
    }
  },
);

test("createRenderer without a directory says which variable to set; a directory with no renderer says the renderer is not working", async () => {
  assert.throws(
    () => SG.createRenderer(undefined),
    /PLAY_MCP_STATEGRAPH_DIR is not set/,
  );
  const r = SG.createRenderer(tmpRoot);
  try {
    await assert.rejects(r.render(DOT), /renderer is not working/);
  } finally {
    await r.close();
  }
});

// A graph that is far under the size limit and still takes seconds to lay out: random edges between 600 nodes (37 KB of DOT;
// 2.6 s on a Mac with 10 cores, 8.9 s for 1,000 nodes and 4,000 edges, 118 ms for 200 and 600).
function randomDot(nodes, edges, seed = 12345) {
  let x = seed;
  const rnd = () => (x = (x * 1103515245 + 12345) % 2147483648) / 2147483648;
  let out = "digraph {\n";
  for (let e = 0; e < edges; e++) {
    const a = Math.floor(rnd() * nodes),
      b = Math.floor(rnd() * nodes);
    if (a !== b) out += `  n${Math.min(a, b)} -> n${Math.max(a, b)};\n`;
  }
  return out + "}\n";
}

test(
  "Graphviz runs off the main thread: the event loop keeps ticking through a slow layout",
  { skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set"), timeout: 120000 },
  async () => {
    const r = SG.createRenderer(VIZ, { timeoutMs: 100000 });
    try {
      await r.render("digraph { a -> b }"); // the thread is up before the clock starts
      let last = performance.now(),
        worst = 0;
      const tick = setInterval(() => {
        const now = performance.now();
        worst = Math.max(worst, now - last);
        last = now;
      }, 20);
      const t0 = performance.now();
      const svg = await r.render(randomDot(600, 2400));
      const took = performance.now() - t0;
      // A tick that was held up fires only after the layout is over, so wait for one before reading the longest gap.
      await new Promise((r) => setTimeout(r, 60));
      clearInterval(tick);
      assert.ok(svg.startsWith("<svg "));
      assert.ok(
        took > 300,
        `the layout took ${Math.round(took)} ms: this graph is meant to be slow, or the test shows nothing`,
      );
      assert.ok(
        worst < 250,
        `the loop stood still for ${Math.round(worst)} ms during a layout of ${Math.round(took)} ms`,
      );
    } finally {
      await r.close();
    }
  },
);

test(
  "a layout that takes too long is stopped and said to be too large, and the next graph is drawn by a fresh thread",
  { skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set"), timeout: 60000 },
  async () => {
    const r = SG.createRenderer(VIZ, { timeoutMs: 150 });
    try {
      await r.render("digraph { a -> b }");
      const e = await r.render(randomDot(600, 2400)).then(
        () => null,
        (x) => x,
      );
      assert.ok(e, "the slow layout was refused");
      assert.match(e.message, /too large to draw/);
      assert.equal(e.timeout, true);
      assert.ok((await r.render(DOT)).startsWith("<svg "));
    } finally {
      await r.close();
    }
  },
);

// ---------------------------------------------------------------------------------------------------------------------
// The cache and the refusals, with a drawing engine that only counts what it is asked.
function fakeEngine(over = {}) {
  const calls = [];
  const e = {
    calls,
    version: "fake-build",
    async call(fn, args) {
      calls.push([fn, args[1] === undefined ? undefined : args[1]]);
      if (over.fail?.(fn, calls.length))
        throw new Error("the L4 engine did not finish (fake)");
      await new Promise((r) => setTimeout(r, over.delayMs ?? 5));
      if (fn === "l4_code_lenses")
        return JSON.stringify(
          (over.names ?? ["sale", "`the other sale`"])
            .map((n, i) => ({
              range: { startLineNumber: 1 + i * 3 },
              command: {
                id: "l4.stateGraph",
                arguments: [{ uri: "u", version: 1 }, n],
              },
            }))
            .concat([
              {
                range: { startLineNumber: 1 },
                command: { id: "l4.visualize", arguments: [{}, "a logic map"] },
              },
            ]),
        );
      if (fn === "l4_state_graph_by_name")
        return JSON.stringify(
          args[1] === "missing"
            ? {
                error: "Rule 'missing' not found or has no state graph",
                notFound: true,
              }
            : { name: args[1], dot: over.dot ?? DOT },
        );
      throw new Error(`no fake for ${fn}`);
    },
  };
  return e;
}
const store = (dir) => ({ dir });
const nbState = (version) => ({
  version,
  cells: [
    { id: "c1", text: "-- one\nline" },
    { id: "c2", text: "-- two" },
  ],
});

test("list: the rules the drawing engine offers a state-graph lens for (not the logic-map lenses), each with its cell, cached per version", async () => {
  const eng = fakeEngine();
  let errCalls = 0;
  const p = createProcesses({
    drawEngine: eng,
    errorCount: async () => (errCalls++, 0),
  });
  const a = await p.list(store("n1"), nbState(1));
  assert.deepEqual(a, {
    errors: 0,
    omitted: 0,
    functions: [
      { function: "sale", cell: "c1" },
      { function: "`the other sale`", cell: "c2" },
    ],
  });
  await p.list(store("n1"), nbState(1));
  assert.equal(
    eng.calls.filter(([f]) => f === "l4_code_lenses").length,
    1,
    "same version: one lens call",
  );
  assert.equal(errCalls, 1);
  await p.list(store("n1"), nbState(2));
  assert.equal(
    eng.calls.filter(([f]) => f === "l4_code_lenses").length,
    2,
    "a new version asks again",
  );
  await p.list(store("n2"), nbState(2));
  assert.equal(
    eng.calls.filter(([f]) => f === "l4_code_lenses").length,
    3,
    "another notebook asks again",
  );
});

test("errors in the main check: nothing is asked of the drawing engine at all", async () => {
  const eng = fakeEngine();
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 2 });
  assert.deepEqual(await p.list(store("n"), nbState(1)), {
    errors: 2,
    functions: [],
    omitted: 0,
  });
  assert.equal(eng.calls.length, 0);
});

test("draw: one engine call per rule and version, concurrent callers share it, a graph for an unknown rule is a cached refusal", async () => {
  const eng = fakeEngine();
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  const s = nbState(1);
  const [a, b] = await Promise.all([
    p.draw(store("n"), s, "sale"),
    p.draw(store("n"), s, "sale"),
  ]);
  assert.equal(a.dot, DOT);
  assert.equal(a.engine, "fake-build");
  assert.equal(a.structure.states.length, 5);
  assert.equal(b.dot, DOT);
  assert.equal(
    eng.calls.filter(([f]) => f === "l4_state_graph_by_name").length,
    1,
  );
  const m = await p.draw(store("n"), s, "missing");
  assert.equal(m.notFound, true);
  assert.match(m.error, /not found or has no state graph/);
  await p.draw(store("n"), s, "missing");
  assert.equal(
    eng.calls.filter(
      ([f, n]) => f === "l4_state_graph_by_name" && n === "missing",
    ).length,
    1,
  );
  // Without a renderer the drawing still has its DOT and structure; the SVG says why it is missing.
  const w = await p.draw(store("n"), s, "sale", { svg: true });
  assert.equal(w.svg, undefined);
  assert.match(w.svgError, /PLAY_MCP_STATEGRAPH_DIR is not set/);
  const e = pageEntry({ function: "sale", cell: "c1" }, w);
  assert.deepEqual(
    [e.function, e.cell, e.engine, e.svg, e.states, e.transitions, e.dead_ends],
    ["sale", "c1", "fake-build", null, 5, 4, 1],
  );
  assert.match(e.error, /PLAY_MCP_STATEGRAPH_DIR is not set/);
});

test("an engine call that is stopped is reported and not remembered: the next ask tries again", async () => {
  const eng = fakeEngine({ fail: (fn, n) => n === 1 });
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  await assert.rejects(p.list(store("n"), nbState(1)), /did not finish/);
  assert.equal((await p.list(store("n"), nbState(1))).functions.length, 2);
  const eng2 = fakeEngine({
    fail: (fn, n) => fn === "l4_state_graph_by_name" && n === 2,
  });
  const q = createProcesses({ drawEngine: eng2, errorCount: async () => 0 });
  await q.list(store("m"), nbState(1));
  await assert.rejects(
    q.draw(store("m"), nbState(1), "sale"),
    /did not finish/,
  );
  assert.equal((await q.draw(store("m"), nbState(1), "sale")).dot, DOT);
});

test("only a few notebooks' drawings are kept in memory: the oldest is asked again", async () => {
  const eng = fakeEngine();
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  for (let i = 0; i < 9; i++) await p.list(store(`n${i}`), nbState(1));
  const before = eng.calls.length;
  await p.list(store("n8"), nbState(1));
  assert.equal(eng.calls.length, before, "the newest is still cached");
  await p.list(store("n0"), nbState(1));
  assert.ok(eng.calls.length > before, "the oldest was dropped");
});

test("without a drawing engine: the page call says so, draw refuses kind process by name of the variable, and the tool list does not mention kind", async () => {
  const server = createServer({
    rooms: openRooms(fs.mkdtempSync(path.join(tmpRoot, "rooms-"))),
    publicUrl: "http://x",
    commons: false,
  });
  const nb = await server.tools.new_notebook({});
  assert.deepEqual(
    (await server.handlePage("processes", { notebook: nb.notebook })).body,
    {
      available: false,
      isError: false,
    },
  );
  const d = await server.handleRpc(
    {
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: {
        name: "draw",
        arguments: { notebook: nb.notebook, kind: "process" },
      },
    },
    "test",
  );
  assert.equal(d.result.isError, true);
  assert.match(d.result.structuredContent.error, /PLAY_MCP_DRAW_ENGINE_DIR/);
  const bad = await server.tools.draw({
    notebook: nb.notebook,
    kind: "nonsense",
  });
  assert.equal(bad.isError, true);
  assert.match(bad.error, /kind must be/);
  const draw = (withProcesses) =>
    toolsFor(true, false, false, withProcesses).find((t) => t.name === "draw");
  assert.equal(draw(false).inputSchema.properties.kind, undefined);
  assert.deepEqual(draw(true).inputSchema.properties.kind.enum, [
    "logic_map",
    "process",
  ]);
  assert.ok(
    draw(true).inputSchema.required.includes("notebook"),
    "many-notebook mode still requires notebook",
  );
  assert.match(
    draw(true).description,
    /HENCE of/,
    "the known limit is in the tool's description",
  );
  await server.close();
});

// ---------------------------------------------------------------------------------------------------------------------
// The real engines.
const SALE = `DECLARE Party IS ONE OF Buyer, Seller
DECLARE Act IS ONE OF
    pay HAS amount IS A NUMBER
    deliver

\`sale\` MEANS
    PARTY Buyer
    MUST pay 100
    WITHIN 14
    HENCE (
        PARTY Seller
        MUST deliver
        WITHIN 7
        HENCE FULFILLED
        LEST BREACH BY Seller BECAUSE "goods not delivered within 7 days of payment"
    )
    LEST BREACH BY Buyer BECAUSE "payment not made within 14 days"

GIVEN age IS A NUMBER
GIVETH A BOOLEAN
\`is adult\` MEANS age AT LEAST 18`;
const engines = skip(
  MAIN && DRAW,
  "PLAY_MCP_ENGINE_DIR and PLAY_MCP_DRAW_ENGINE_DIR are not both set",
);

test(
  "the drawing engine's version is read from version.txt when there is no wasm-version.txt (a CI artifact has the one, a release the other), and the main engine's is not",
  {
    skip: skip(DRAW, "PLAY_MCP_DRAW_ENGINE_DIR is not set"),
    timeout: 60000,
  },
  async () => {
    // The drawing build's own files, with a directory that has version.txt and no wasm-version.txt, as a CI artifact has.
    const dir = fs.mkdtempSync(path.join(tmpRoot, "artifact-"));
    for (const f of ["jl4-core.mjs", "jl4-core.wasm"])
      fs.symlinkSync(path.join(DRAW, f), path.join(dir, f));
    fs.writeFileSync(path.join(dir, "version.txt"), "20261299-test\n");
    // As the main engine, which reported null for this directory before the fallback existed and must still.
    const main = createEngine(dir, { timeoutMs: 60000 });
    try {
      await main.call("l4_code_lenses", ["", "file:///x.l4", 1]);
      assert.equal(
        main.version,
        null,
        "the main engine's version is unchanged by the fallback",
      );
    } finally {
      await main.close();
    }
    // As the drawing engine, through the server.
    const server = createServer({
      rooms: openRooms(fs.mkdtempSync(path.join(tmpRoot, "rooms-"))),
      publicUrl: "http://x",
      commons: false,
      engineDir: MAIN,
      drawEngineDir: dir,
      engineTimeoutMs: 60000,
    });
    try {
      const nb = (await server.tools.new_notebook({})).notebook;
      await server.tools.edit({
        notebook: nb,
        base_version: 0,
        ops: [{ op: "replace", cell: "c1", text: SALE }],
      });
      const l = (
        await server.handlePage("processes", { notebook: nb, list: true })
      ).body;
      assert.equal(
        l.engine,
        "20261299-test",
        "the drawing engine's version comes from version.txt",
      );
      const c = await server.tools.check({ notebook: nb });
      assert.equal(c.engine, versionOf(MAIN));
    } finally {
      await server.close();
    }
  },
);

test(
  "the real engines: the rules with a process graph, one drawing as SVG, the refusals, and the logic maps untouched",
  { skip: engines, timeout: 180000 },
  async () => {
    const server = createServer({
      rooms: openRooms(fs.mkdtempSync(path.join(tmpRoot, "rooms-"))),
      publicUrl: "http://x",
      engineDir: MAIN,
      drawEngineDir: DRAW,
      stategraphDir: VIZ,
      engineTimeoutMs: 60000,
      commons: false,
    });
    try {
      const nb = (await server.tools.new_notebook({})).notebook;
      const e = await server.tools.edit({
        notebook: nb,
        base_version: 0,
        ops: [{ op: "replace", cell: "c1", text: SALE }],
      });
      assert.equal(e.ok, true);
      const page = async (args) =>
        (await server.handlePage("processes", { notebook: nb, ...args })).body;
      const l = await page({ list: true });
      assert.equal(l.available, true);
      assert.equal(l.errors, 0);
      assert.deepEqual(
        l.functions,
        [{ function: "sale", cell: "c1" }],
        "the decision rule has no process graph",
      );
      assert.equal(l.engine, versionOf(DRAW));
      assert.notEqual(l.engine, versionOf(MAIN));
      const one = await page({ function: "sale" });
      assert.equal(one.processes.length, 1);
      const [pe] = one.processes;
      assert.equal([pe.states, pe.transitions, pe.dead_ends].join(), "4,4,0");
      assert.equal(pe.engine, versionOf(DRAW));
      if (VIZ) {
        assert.ok(pe.svg.startsWith("<svg "));
        assert.equal(pe.error, null);
      } else assert.match(pe.error, /PLAY_MCP_STATEGRAPH_DIR/);
      // There is no form that draws every rule in one request.
      const all = await page({});
      assert.equal(all.isError, true);
      assert.match(all.error, /list.*function|function.*list/);
      assert.equal(all.processes, undefined);
      // A name that is not a process: refused, not passed to the engine.
      assert.match(
        (await page({ function: "is adult" })).error,
        /no process graph/,
      );
      // Claude's draw tool.
      const names = await server.tools.draw({ notebook: nb, kind: "process" });
      assert.deepEqual(names.functions, ["sale"]);
      assert.equal(names.engine, versionOf(DRAW));
      const d = await server.tools.draw({
        notebook: nb,
        kind: "process",
        function: "`sale`",
      });
      assert.equal(d.function, "sale", "backticks are not part of a name");
      assert.match(d.dot, /^digraph/);
      assert.equal(d.structure.states.length, 4);
      assert.deepEqual(
        d.structure.states.map((s) => s.kind).sort(),
        ["breach", "fulfilled", "initial", "state"].sort(),
      );
      assert.equal(d.limit, undefined, "no stub, no note");
      const bad = await server.tools.draw({
        notebook: nb,
        kind: "process",
        function: "is adult",
      });
      assert.equal(bad.isError, true);
      assert.match(bad.error, /rules with one: sale/);
      // The logic map of the decision rule is still the logic map (no kind, and kind logic_map).
      for (const kind of [undefined, "logic_map"]) {
        const lm = await server.tools.draw({
          notebook: nb,
          ...(kind ? { kind } : {}),
        });
        assert.equal(
          lm.functions.length,
          1,
          "only the decision rule has a logic map",
        );
        assert.match(lm.functions[0], /is adult/);
      }
      // `view` has no processes field: the Processes block has its own call.
      const v = (await server.handlePage("view", { notebook: nb })).body;
      assert.equal(v.processes, undefined);
      assert.equal(v.clean, true);
      // An error in the main check: no drawing, and the reason is the check's.
      await server.tools.edit({
        notebook: nb,
        base_version: e.version,
        ops: [
          {
            op: "edit",
            cell: "c1",
            old_text: "age AT LEAST 18",
            new_text: 'age AT LEAST "eighteen"',
          },
        ],
      });
      const broken = await page({ function: "sale" });
      assert.equal(broken.errors, 1);
      assert.deepEqual(broken.processes, []);
      assert.deepEqual((await page({ list: true })).functions, []);
      const refused = await server.tools.draw({
        notebook: nb,
        kind: "process",
      });
      assert.equal(refused.isError, true);
      assert.match(refused.error, /1 error.*call check/);
    } finally {
      await server.close();
    }
  },
);

// ---------------------------------------------------------------------------------------------------------------------
// A rule that nests `ROR` choices n deep, two to a level: its graph has about 3·2^n states (n = 7: 76 KB of source and 129 KB of
// DOT; n = 8: 171 KB and 261 KB, which the layout takes 1.1 s on a Mac with 10 cores; n = 9: 378 KB and 531 KB, 8.4 s).
function nested(n, w = 2) {
  const acts = Array.from({ length: n * w + 1 }, (_, i) => `    act${i}`).join(
    "\n",
  );
  const block = (depth, ind) => {
    const p = " ".repeat(ind);
    if (depth === n) return [p + "FULFILLED"];
    const lines = [];
    for (let j = 0; j < w; j++) {
      if (j) lines.push(p + "ROR");
      lines.push(
        p + "(",
        p + `  PARTY ${depth % 2 === 0 ? "Buyer" : "Seller"}`,
        p + `  MUST act${depth * w + j}`,
        p + `  WITHIN ${depth + 1}`,
        p + "  HENCE (",
        ...block(depth + 1, ind + 4),
        p + "  )",
        p + "  LEST BREACH",
        p + ")",
      );
    }
    return lines;
  };
  return [
    "DECLARE Party IS ONE OF Buyer, Seller",
    "DECLARE Act IS ONE OF",
    acts,
    "",
    "`big` MEANS",
    ...block(0, 4),
    "",
    "`quick` MEANS",
    "    PARTY Buyer",
    "    MUST act0",
    "    WITHIN 1",
    "    HENCE FULFILLED",
    "    LEST BREACH",
  ].join("\n");
}
async function serverWith(options, text) {
  const server = createServer({
    rooms: openRooms(fs.mkdtempSync(path.join(tmpRoot, "rooms-"))),
    publicUrl: "http://x",
    engineDir: MAIN,
    drawEngineDir: DRAW,
    stategraphDir: VIZ,
    engineTimeoutMs: 60000,
    commons: false,
    ...options,
  });
  const nb = (await server.tools.new_notebook({})).notebook;
  const e = await server.tools.edit({
    notebook: nb,
    base_version: 0,
    ops: [{ op: "replace", cell: "c1", text }],
  });
  assert.equal(e.ok, true);
  const page = async (args) =>
    (await server.handlePage("processes", { notebook: nb, ...args })).body;
  return { server, nb, page };
}
const bigOnes = skip(
  MAIN && DRAW && VIZ,
  "PLAY_MCP_ENGINE_DIR, PLAY_MCP_DRAW_ENGINE_DIR and PLAY_MCP_STATEGRAPH_DIR are not all set",
);

test(
  "a graph over the size limit is refused before Graphviz sees it, for the page and for Claude",
  { skip: bigOnes, timeout: 120000 },
  async () => {
    const { server, nb, page } = await serverWith({}, nested(8));
    try {
      const l = await page({ list: true });
      assert.deepEqual(l.functions.map((f) => f.function).sort(), [
        "big",
        "quick",
      ]);
      const t0 = performance.now();
      const [pe] = (await page({ function: "big" })).processes;
      assert.equal(pe.svg, null);
      assert.match(pe.error, /too large to draw/);
      assert.match(pe.error, /over the limit of 131072/);
      assert.equal(pe.states, null, "it was not parsed either");
      assert.ok(performance.now() - t0 < 20000);
      const d = await server.tools.draw({
        notebook: nb,
        kind: "process",
        function: "big",
        svg: true,
      });
      assert.equal(d.isError, true);
      assert.match(d.error, /too large to draw/);
      assert.equal(d.dot, undefined, "a 260 KB graph is not sent to Claude");
      // A small rule beside it is still drawn.
      assert.ok((await page({ function: "quick" })).processes[0].svg);
    } finally {
      await server.close();
    }
  },
);

test(
  "a layout that takes too long is stopped: the figure says too large to draw, draw with svg says so beside the DOT, and the next rule is drawn",
  { skip: bigOnes, timeout: 120000 },
  async () => {
    const { server, nb, page } = await serverWith(
      { maxDotBytes: 5_000_000, graphvizTimeoutMs: 60 },
      nested(7),
    );
    try {
      const [pe] = (await page({ function: "big" })).processes;
      assert.equal(pe.svg, null);
      assert.match(pe.error, /too large to draw: Graphviz did not finish/);
      assert.ok(pe.states > 300, "its structure was read all the same");
      const d = await server.tools.draw({
        notebook: nb,
        kind: "process",
        function: "big",
        svg: true,
      });
      assert.equal(
        d.isError,
        undefined,
        "the DOT and structure are still Claude's",
      );
      assert.match(d.dot, /^digraph/);
      assert.match(d.svg_error, /too large to draw/);
      assert.equal(d.svg, null);
      const [q] = (await page({ function: "quick" })).processes;
      assert.ok(q.svg.startsWith("<svg "), q.error);
    } finally {
      await server.close();
    }
  },
);

// ---------------------------------------------------------------------------------------------------------------------
// What one notebook, and one address, can ask of the one drawing engine that every notebook shares.
test("a notebook with more rules than the limit lists the first ones and says how many were left out", async () => {
  const names = Array.from({ length: 75 }, (_, i) => `rule${i}`);
  const p = createProcesses({
    drawEngine: fakeEngine({ names }),
    errorCount: async () => 0,
  });
  const l = await p.list(store("n"), nbState(1));
  assert.equal(l.functions.length, 60);
  assert.equal(l.functions[0].function, "rule0");
  assert.equal(l.functions[59].function, "rule59");
  assert.equal(l.omitted, 15);
  const few = await createProcesses({
    drawEngine: fakeEngine(),
    errorCount: async () => 0,
  }).list(store("m"), nbState(1));
  assert.equal(few.omitted, 0);
});

test("the drawing engine takes only a few outstanding calls: the rest are told it is busy at once, and not remembered", async () => {
  const eng = fakeEngine({ delayMs: 150 });
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  const s = nbState(1);
  const tries = await Promise.allSettled(
    Array.from({ length: 10 }, (_, i) => p.draw(store("n"), s, `r${i}`)),
  );
  const refused = tries.filter((t) => t.status === "rejected");
  assert.equal(tries.length - refused.length, 6, "six calls were taken");
  assert.equal(refused.length, 4);
  for (const r of refused) {
    assert.equal(r.reason.busy, true);
    assert.match(r.reason.message, /busy/);
  }
  assert.equal(
    eng.calls.length,
    6,
    "the refused four never reached the engine",
  );
  // When the queue has drained, a refused rule is taken.
  const late = tries.findIndex((t) => t.status === "rejected");
  assert.equal((await p.draw(store("n"), s, `r${late}`)).dot, DOT);
});

test(
  "the page's processes call has no draw-everything form: it needs list or function",
  {
    skip: engines,
  },
  async () => {
    const { server, page } = await serverWith({}, SALE);
    try {
      const r = await page({});
      assert.equal(r.isError, true);
      assert.match(r.error, /needs list or function/);
      assert.equal(r.processes, undefined);
    } finally {
      await server.close();
    }
  },
);

// ---------------------------------------------------------------------------------------------------------------------
// DOT identifiers: letters of any script are identifier characters in DOT (the language says any byte from 128 up is a letter),
// and the compiler's graph library prints a one-word title unquoted.
test("parseDot reads unquoted identifiers as DOT defines them: letters of any script, digits and underscores, numerals, and an arrow with no spaces", () => {
  const g = parseDot(`digraph {
    graph [label=über, labelloc=t];
    node [fontname=Helvetica];
    über_1 [label=מכירה, shape=ellipse, fillcolor="#e8f4fd"];
    b2 [label=Fulfilled, shape=doublecircle, fillcolor="#d4edda"];
    -3 [label="négatif"];
    über_1->b2 [label=ça, style=dashed];
    b2 -> -3;
  }`);
  assert.equal(g.title, "über");
  assert.deepEqual(
    g.states.map((s) => [s.id, s.label, s.kind]),
    [
      ["über_1", "מכירה", "initial"],
      ["b2", "Fulfilled", "fulfilled"],
      [-3, "négatif", "state"],
    ],
  );
  assert.deepEqual(g.transitions, [
    { from: "über_1", to: "b2", label: "ça", style: "dashed" },
    { from: "b2", to: -3, label: "", style: "solid" },
  ]);
});

test(
  "the structure of a non-ASCII graph agrees with Graphviz's own reading of it",
  { skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set") },
  async () => {
    const dot = `digraph {
    graph [label=über];
    über_1 [label=מכירה];
    b2 [label="ça va"];
    über_1 -> b2 [label=ça];
  }`;
    const m = await import(pathToFileURL(path.join(VIZ, "dist/viz.js")).href);
    const j = JSON.parse(
      (await m.instance()).render(dot, { format: "json", engine: "dot" })
        .output,
    );
    const g = parseDot(dot);
    assert.deepEqual(
      g.states.map((s) => [String(s.id), s.label]),
      j.objects.map((o) => [o.name, o.label ?? o.name]),
    );
    assert.equal(g.title, j.label);
    assert.deepEqual(
      g.transitions.map((t) => [String(t.from), String(t.to), t.label]),
      j.edges.map((e) => [
        j.objects[e.tail].name,
        j.objects[e.head].name,
        e.label,
      ]),
    );
  },
);

const named = (name) =>
  `DECLARE Party IS ONE OF Buyer, Seller
DECLARE Act IS ONE OF
    pay HAS amount IS A NUMBER
    deliver

\`${name}\` MEANS
    PARTY Buyer
    MUST pay 100
    WITHIN 14
    HENCE FULFILLED
    LEST BREACH BY Buyer BECAUSE "late"`;
for (const name of ["über", "מכירה", "日本語の規則"]) {
  test(
    `a rule named ${name} is drawn: the compiler prints a one-word title unquoted, and that is valid DOT`,
    { skip: engines },
    async () => {
      const { server, nb, page } = await serverWith({}, named(name));
      try {
        const l = await page({ list: true });
        assert.equal(l.errors, 0);
        assert.equal(l.functions.length, 1, JSON.stringify(l));
        const [pe] = (await page({ function: l.functions[0].function }))
          .processes;
        assert.equal(pe.error, null, pe.error);
        assert.ok(
          VIZ ? pe.svg.includes(name) : true,
          "the name is in the drawing",
        );
        assert.equal(pe.states, 3);
        const d = await server.tools.draw({
          notebook: nb,
          kind: "process",
          function: name,
        });
        assert.equal(d.isError, undefined, d.error);
        assert.equal(d.structure.title, name);
      } finally {
        await server.close();
      }
    },
  );
}

// ---------------------------------------------------------------------------------------------------------------------
// Which engine does what (the two-engine ruling): the MAIN engine checks, runs and gates; the drawing engine only draws.
// `EVERY ... IN` over a list is a construct of the unstable line: build 112 rejects it, the unstable build accepts it (measured
// 2026-12-15; none of the guide's eight snippets and five examples, all of which build 112 accepts, is refused by the unstable
// build, so there is no construct that goes the other way), so the engine that answers is told by the answer.
const UNSTABLE_ONLY = `GIVEN who IS A LIST OF Party
GIVETH A DEONTIC Party Act
\`everyone pays\` MEANS
    EVERY p IN who
        MAY deliver
        UPON EACH
        HENCE FULFILLED`;
test(
  "the main engine checks, runs and gates; the drawing engine would have accepted what the main one refuses, and is not asked",
  { skip: engines, timeout: 60000 },
  async () => {
    const { server, nb, page } = await serverWith(
      {},
      SALE + "\n\n" + UNSTABLE_ONLY,
    );
    try {
      // Control: the drawing engine does accept the construct, so it is the main engine's refusal that we see.
      const probe = createEngine(DRAW, { timeoutMs: 60000 });
      const direct = JSON.parse(
        await probe.call("l4_check", [SALE + "\n\n" + UNSTABLE_ONLY]),
      );
      await probe.close();
      assert.equal(
        direct.filter((d) => d.severity === 1).length,
        0,
        "the unstable build accepts EVERY ... IN",
      );
      const c = await server.tools.check({ notebook: nb });
      assert.equal(
        c.engine,
        versionOf(MAIN),
        "check is answered by the main engine",
      );
      assert.ok(c.errors >= 1, "the main engine refuses EVERY ... IN");
      const r = await server.tools.run({ notebook: nb });
      assert.equal(r.ran, false, "run is the main engine's too");
      // The gate on drawing is the main engine's count, so nothing is drawn and the drawing engine is not asked. This comes
      // before `view`, which would hand the gate the main engine's count from its own cache.
      const l = await page({ list: true });
      assert.ok(l.errors >= 1);
      assert.deepEqual(l.functions, []);
      const d = await server.tools.draw({ notebook: nb, kind: "process" });
      assert.equal(d.isError, true);
      assert.match(d.error, /call check/);
      const v = (await server.handlePage("view", { notebook: nb })).body;
      assert.ok(v.diagnostics.some((d) => d.severity === "error"));
      // Without it the notebook is clean on the main engine, and the drawing engine draws.
      const fixed = await server.tools.edit({
        notebook: nb,
        base_version: c.version,
        ops: [{ op: "replace", cell: "c1", text: SALE }],
      });
      assert.equal(fixed.ok, true);
      const c2 = await server.tools.check({ notebook: nb });
      assert.equal(c2.engine, versionOf(MAIN));
      assert.equal(c2.errors, 0);
      const l2 = await page({ list: true });
      assert.equal(l2.engine, versionOf(DRAW));
      assert.deepEqual(
        l2.functions.map((f) => f.function),
        ["sale"],
      );
    } finally {
      await server.close();
    }
  },
);

test(
  "the tool list a server offers shows draw's kind only when the server has a drawing engine, in both modes",
  {
    skip: skip(DRAW, "PLAY_MCP_DRAW_ENGINE_DIR is not set"),
  },
  async () => {
    const list = async (options, multi = true) => {
      const server = createServer({
        ...(multi
          ? { rooms: openRooms(fs.mkdtempSync(path.join(tmpRoot, "rooms-"))) }
          : { store: openStore(fs.mkdtempSync(path.join(tmpRoot, "one-"))) }),
        publicUrl: "http://x",
        commons: false,
        ...options,
      });
      try {
        const out = await server.handleRpc(
          { jsonrpc: "2.0", id: 1, method: "tools/list" },
          "test",
        );
        return out.result.tools.find((t) => t.name === "draw");
      } finally {
        await server.close();
      }
    };
    for (const multi of [true, false]) {
      const without = await list({}, multi);
      assert.equal(
        without.inputSchema.properties.kind,
        undefined,
        `no kind without the engine (multi ${multi})`,
      );
      const withE = await list({ drawEngineDir: DRAW }, multi);
      assert.deepEqual(withE.inputSchema.properties.kind.enum, [
        "logic_map",
        "process",
      ]);
      assert.equal(
        withE.inputSchema.required?.includes("notebook") ?? false,
        multi,
        "notebook stays required exactly in the many-notebook mode",
      );
    }
  },
);

// ---------------------------------------------------------------------------------------------------------------------
// A renderer that will not start: what the caller is told, and what is remembered.
test("a renderer that will not load tells the caller nothing about the server's filesystem, and the server's log has it", async () => {
  const lines = [];
  const r = SG.createRenderer(tmpRoot, { log: (l) => lines.push(String(l)) });
  try {
    const e = await r.render(DOT).then(
      () => null,
      (x) => x,
    );
    assert.ok(e, "it was refused");
    assert.ok(
      !e.message.includes(tmpRoot) && !e.message.includes(os.tmpdir()),
      `the message names a path: ${e.message}`,
    );
    assert.match(e.message, /renderer/);
    assert.equal(e.retry, true, "a later call may find it repaired");
    assert.ok(
      lines.some((l) => l.includes(tmpRoot)),
      `the log has the path: ${lines.join(" | ").slice(0, 200)}`,
    );
  } finally {
    await r.close();
  }
});

test(
  "through the server: a renderer directory that is wrong shows no path in the figure, and is asked again once it is repaired (the failure is not remembered)",
  {
    skip: skip(
      MAIN && DRAW && VIZ,
      "the engines and the renderer are not all set",
    ),
    timeout: 60000,
  },
  async () => {
    const dir = fs.mkdtempSync(path.join(tmpRoot, "viz-"));
    const { server, page } = await serverWith({ stategraphDir: dir }, SALE);
    try {
      const [bad] = (await page({ function: "sale" })).processes;
      assert.equal(bad.svg, null);
      assert.ok(bad.error, "the figure says why");
      assert.ok(
        !bad.error.includes(dir),
        `the figure names a path: ${bad.error}`,
      );
      assert.ok(
        !bad.error.includes(os.tmpdir()),
        `the figure names a path: ${bad.error}`,
      );
      // Repair it while the server runs: the same rule of the same version is drawn on the next ask.
      fs.cpSync(path.join(VIZ, "dist"), path.join(dir, "dist"), {
        recursive: true,
      });
      fs.copyFileSync(
        path.join(VIZ, "package.json"),
        path.join(dir, "package.json"),
      );
      const [good] = (await page({ function: "sale" })).processes;
      assert.equal(good.error, null, good.error);
      assert.ok(good.svg.startsWith("<svg "));
    } finally {
      await server.close();
    }
  },
);

test("a call for an older version, read before an edit, does not push the newer version's drawings out of the cache", async () => {
  const eng = fakeEngine();
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  const drawn = (name) =>
    eng.calls.filter(([f, n]) => f === "l4_state_graph_by_name" && n === name)
      .length;
  await p.draw(store("n"), nbState(2), "sale");
  assert.equal(drawn("sale"), 1);
  // A slow request that read version 1 arrives after version 2 has been drawn: it is answered...
  assert.equal((await p.draw(store("n"), nbState(1), "sale")).dot, DOT);
  assert.equal(
    drawn("sale"),
    2,
    "the older version is drawn for the caller that asked",
  );
  // ...and the newer version's drawing is still there.
  await p.draw(store("n"), nbState(2), "sale");
  assert.equal(drawn("sale"), 2, "version 2 was kept, not recomputed");
  // The list is the same.
  await p.list(store("n"), nbState(2));
  const lenses = () => eng.calls.filter(([f]) => f === "l4_code_lenses").length;
  const before = lenses();
  await p.list(store("n"), nbState(1));
  await p.list(store("n"), nbState(2));
  assert.equal(
    lenses(),
    before + 1,
    "only the older version's list was asked for again",
  );
});

// ---------------------------------------------------------------------------------------------------------------------
// The rate is counted where the drawing engine is called, per address, so that no route can go round it.
const asAddress = (address, f) => PM.callerContext.run({ address }, f);

test("the rate is counted at the call to the drawing engine, per address: cached drawings are free, another address is not touched", async () => {
  const eng = fakeEngine();
  const p = createProcesses({
    drawEngine: eng,
    errorCount: async () => 0,
    rate: [5, 600000],
  });
  const s = nbState(1);
  for (let i = 0; i < 5; i++)
    await asAddress("a", () => p.draw(store("n"), s, `r${i}`));
  const e = await asAddress("a", () => p.draw(store("n"), s, "r5")).then(
    () => null,
    (x) => x,
  );
  assert.ok(e, "the sixth engine call from one address is refused");
  assert.equal(e.rateLimited, true);
  assert.match(e.message, /too many/);
  assert.equal(
    eng.calls.length,
    5,
    "the refused call never reached the engine",
  );
  assert.ok(
    (await asAddress("a", () => p.draw(store("n"), s, "r0"))).dot,
    "a cached drawing costs the engine nothing, so it is not counted",
  );
  assert.ok((await asAddress("b", () => p.draw(store("n"), s, "r5"))).dot);
  assert.ok(
    (await p.draw(store("n"), s, "r6")).dot,
    "a call with no address (the local door) is not limited",
  );
});

test(
  "every route to the drawing engine is counted together per address: the page's processes, the page's draw, and Claude's draw over /mcp",
  { skip: engines, timeout: 120000 },
  async () => {
    const server = createServer({
      rooms: openRooms(fs.mkdtempSync(path.join(tmpRoot, "rooms-"))),
      publicUrl: "http://x",
      engineDir: MAIN,
      drawEngineDir: DRAW,
      stategraphDir: VIZ,
      engineTimeoutMs: 60000,
      commons: false,
      drawRate: [6, 600000],
    });
    const nb = (await server.tools.new_notebook({})).notebook;
    const port = 20000 + Math.floor(Math.random() * 3000);
    const door = startHttpDoor({
      server,
      port,
      publicUrl: `http://127.0.0.1:${port}`,
    });
    await new Promise((r) => door.once("listening", r));
    try {
      const post = (url, body) =>
        fetch(`http://127.0.0.1:${port}${url}`, {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify(body),
        });
      const routes = [
        () => post("/api/processes", { notebook: nb, list: true }),
        () => post("/api/draw", { notebook: nb, kind: "process" }),
        () =>
          post("/mcp", {
            jsonrpc: "2.0",
            id: 1,
            method: "tools/call",
            params: {
              name: "draw",
              arguments: { notebook: nb, kind: "process" },
            },
          }),
      ];
      // A new version each time, so that each request is a call to the engine and not a cache hit.
      let n = 0;
      const bump = async () => {
        const r = await server.tools.read({ notebook: nb });
        const e = await server.tools.edit({
          notebook: nb,
          base_version: r.version,
          ops: [{ op: "replace", cell: "c1", text: `${SALE}\n-- ${++n}` }],
        });
        assert.equal(e.ok, true);
      };
      for (let i = 0; i < 6; i++) {
        await bump();
        const r = await routes[i % 3]();
        assert.equal(r.status, 200, `request ${i + 1}`);
        const j = await r.json();
        assert.ok(
          !j.rateLimited && !j.result?.isError,
          JSON.stringify(j).slice(0, 200),
        );
      }
      await bump();
      const viaDraw = await routes[1]();
      assert.equal(viaDraw.status, 429, "the page's draw counts");
      assert.equal(viaDraw.headers.get("retry-after"), "60");
      const viaProcesses = await routes[0]();
      assert.equal(viaProcesses.status, 429);
      const viaMcp = await (await routes[2]()).json();
      assert.equal(viaMcp.result.isError, true, "Claude's draw is refused too");
      assert.match(viaMcp.result.structuredContent.error, /too many/);
      // Everything else is untouched.
      assert.equal((await post("/api/read", { notebook: nb })).status, 200);
    } finally {
      door.close();
      await server.close();
    }
  },
);

// ---------------------------------------------------------------------------------------------------------------------
// One address may hold only a share of the outstanding slots at the drawing engine, so the others stay open to other addresses.
test("one address holds at most two of the six slots, so another address is not turned away: three addresses can fill the engine, a fourth is busy", async () => {
  const eng = fakeEngine({ delayMs: 150 });
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  const s = nbState(1);
  const from = (address, names) =>
    names.map((n) =>
      asAddress(address, () => p.draw(store("n"), s, n)).then(
        (d) => ({ ok: true, d }),
        (e) => ({ ok: false, e }),
      ),
    );
  const a = await Promise.all(from("a", ["a0", "a1", "a2", "a3", "a4"]));
  assert.equal(a.filter((x) => x.ok).length, 2, "one address got two slots");
  for (const x of a.filter((y) => !y.ok)) {
    assert.equal(x.e.busy, true);
    assert.match(x.e.message, /busy/);
  }
  // At the same moment: b and c each take two, d is turned away by the engine's own limit of six.
  const all = await Promise.all([
    ...from("a", ["a5", "a6"]),
    ...from("b", ["b0", "b1", "b2"]),
    ...from("c", ["c0", "c1"]),
    ...from("d", ["d0"]),
  ]);
  const ok = (names) => all.filter((x, i) => names.includes(i) && x.ok).length;
  assert.equal(ok([0, 1]), 2, "a, again, two");
  assert.equal(ok([2, 3, 4]), 2, "b: two of three");
  assert.equal(ok([5, 6]), 2, "c: two");
  assert.equal(ok([7]), 0, "d: all six slots were taken");
  assert.equal(all[7].e.busy, true);
  // A call with no address (the local door) is held to the six alone.
  assert.ok((await p.draw(store("n"), s, "z")).dot);
});

test("an address that keeps its slots full does not starve another address: the other is admitted at once and finishes within the queue ahead of it", async () => {
  const eng = fakeEngine({ delayMs: 100 });
  const p = createProcesses({ drawEngine: eng, errorCount: async () => 0 });
  const s = nbState(1);
  let stop = false,
    n = 0;
  const attacker = (async () => {
    // six calls kept outstanding, each re-issued the moment it returns or is turned away
    const one = async () => {
      while (!stop)
        await asAddress("attacker", () =>
          p.draw(store("n"), s, `x${n++}`),
        ).catch(() => new Promise((r) => setTimeout(r, 5)));
    };
    await Promise.all(Array.from({ length: 6 }, one));
  })();
  let d, took;
  try {
    await new Promise((r) => setTimeout(r, 300));
    const t0 = performance.now();
    d = await asAddress("victim", () => p.draw(store("n"), s, "mine"));
    took = performance.now() - t0;
  } finally {
    stop = true;
    await attacker;
  }
  assert.equal(d.dot, DOT);
  assert.ok(
    took < 700,
    `the victim waited ${Math.round(took)} ms behind the queue`,
  );
});

// ---------------------------------------------------------------------------------------------------------------------
// The renderer's own queue.
test(
  "the renderer takes only a few outstanding graphs: the rest are told it is busy at once",
  { skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set"), timeout: 60000 },
  async () => {
    const r = SG.createRenderer(VIZ, { timeoutMs: 30000, maxPending: 2 });
    try {
      await r.render("digraph { a -> b }");
      const slow = randomDot(400, 1200); // about half a second each
      const tries = await Promise.allSettled(
        Array.from({ length: 5 }, () => r.render(slow)),
      );
      const refused = tries.filter((t) => t.status === "rejected");
      assert.equal(tries.length - refused.length, 2, "two were taken");
      assert.equal(refused.length, 3);
      for (const x of refused) {
        assert.equal(x.reason.busy, true);
        assert.equal(x.reason.retry, true, "and not to be remembered");
        assert.match(x.reason.message, /busy/);
      }
      assert.ok(
        (await r.render(DOT)).startsWith("<svg "),
        "it takes work again once it has drained",
      );
    } finally {
      await r.close();
    }
  },
);

test("a renderer that is busy is a wait for the caller, not a figure's error, and the drawing is asked again afterwards", async () => {
  let busy = true,
    asked = 0;
  const p = createProcesses({
    drawEngine: fakeEngine(),
    errorCount: async () => 0,
    render: async () => {
      asked++;
      if (busy)
        throw Object.assign(new Error("the renderer is busy: try again"), {
          busy: true,
          retry: true,
        });
      return "<svg></svg>";
    },
  });
  const s = nbState(1);
  const e = await p.draw(store("n"), s, "sale", { svg: true }).then(
    () => null,
    (x) => x,
  );
  assert.equal(e?.busy, true, "draw says busy, as it does for the engine");
  busy = false;
  const d = await p.draw(store("n"), s, "sale", { svg: true });
  assert.equal(d.svg, "<svg></svg>");
  assert.equal(asked, 2, "the refusal was not remembered");
});

test("the size limit counts bytes, as it says: a graph under it in characters and over it in bytes is refused", async () => {
  // 70,000 Hebrew letters are 70,000 characters and 140,000 bytes of UTF-8, against a limit of 131,072.
  const dot = `digraph { 0 [label="${"מ".repeat(70000)}"]; }`;
  assert.ok(dot.length < 131072 && Buffer.byteLength(dot) > 131072);
  const p = createProcesses({
    drawEngine: fakeEngine({ dot }),
    errorCount: async () => 0,
  });
  const d = await p.draw(store("n"), nbState(1), "sale");
  assert.equal(d.tooLarge, true);
  assert.match(d.error, /too large to draw/);
  assert.ok(
    d.error.includes(String(Buffer.byteLength(dot))) &&
      d.error.includes("bytes") &&
      d.error.includes("131072"),
    d.error,
  );
  // And the same graph in ASCII, as long in characters, is under the limit in bytes and is read.
  const ascii = `digraph { 0 [label="${"m".repeat(70000)}"]; }`;
  const ok = await createProcesses({
    drawEngine: fakeEngine({ dot: ascii }),
    errorCount: async () => 0,
  }).draw(store("n"), nbState(1), "sale");
  assert.equal(ok.error, undefined);
  assert.equal(ok.structure.states.length, 1);
});
