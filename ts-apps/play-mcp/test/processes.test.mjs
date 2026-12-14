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
import { createEngine } from "../src/engine.mjs";
import { createProcesses, pageEntry } from "../src/processes.mjs";
import { parseDot, renderStateGraphSvg } from "../src/stategraph.mjs";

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

test("parseDot refuses what it cannot read, loudly: not a digraph, a stray character, a cut-off graph", () => {
  assert.throws(() => parseDot("graph { a }"), /not a digraph/);
  assert.throws(
    () => parseDot("digraph { 0 [label=@] }"),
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
  "renderStateGraphSvg gives an inline <svg>: no XML prologue, no white background, the words of the graph; a bad DOT is refused in Graphviz's words",
  {
    skip: skip(VIZ, "PLAY_MCP_STATEGRAPH_DIR is not set"),
  },
  async () => {
    const svg = await renderStateGraphSvg(VIZ, DOT);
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
      renderStateGraphSvg(VIZ, "digraph { 0 -> }"),
      /Graphviz could not render the state graph/,
    );
  },
);

test("renderStateGraphSvg without a renderer directory says which variable to set; a directory with no renderer says it did not load", async () => {
  await assert.rejects(
    renderStateGraphSvg(undefined, DOT),
    /PLAY_MCP_STATEGRAPH_DIR is not set/,
  );
  await assert.rejects(
    renderStateGraphSvg(tmpRoot, DOT),
    /state-graph renderer in .* did not load/,
  );
});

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
            : { name: args[1], dot: DOT },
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
    stategraphDir: undefined,
    errorCount: async () => (errCalls++, 0),
  });
  const a = await p.list(store("n1"), nbState(1));
  assert.deepEqual(a, {
    errors: 0,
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
  "the drawing engine's version is read from version.txt when there is no wasm-version.txt (a CI artifact has the one, a release the other)",
  {
    skip: skip(DRAW, "PLAY_MCP_DRAW_ENGINE_DIR is not set"),
  },
  async () => {
    const e = createEngine(DRAW, { timeoutMs: 60000 });
    await e.call("l4_code_lenses", ["", "file:///x.l4", 1]);
    assert.ok(e.version && e.version === versionOf(DRAW), `${e.version}`);
    await e.close();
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
      // Everything at once is the same drawings.
      const all = await page({});
      assert.deepEqual(
        all.processes.map((x) => x.function),
        ["sale"],
      );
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
      const broken = await page({});
      assert.equal(broken.errors, 1);
      assert.deepEqual(broken.processes, []);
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
