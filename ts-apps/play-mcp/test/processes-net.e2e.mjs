// The Processes block on a notebook of real size, over the network: the Singapore Legal Profession Act 1966 Part VII process
// encoding (main slice) is opened from the real legalese/commons into a new notebook, the page's `view` is computed, then the
// page's `processes` call lists the regulative rules and draws each in turn. Prints what it cost.
// Measured 2026-12-14 on a Mac with 10 cores (unstable engine 20261214-084edcaa, commons c35635290528), two runs: 30 rules, all
// drawn; the list in 2.1 s and 2.3 s; all 30 in 46.6 s and 50.0 s the first time and under 1 ms from the cache; `a complaint is
// made` is 29 states, 49 transitions, 3 "HENCE of" stubs. The numbers move with the engine build and the machine, so only their
// shape is asserted.
//   node test/processes-net.e2e.mjs
//   PLAY_MCP_ENGINE_DIR  PLAY_MCP_DRAW_ENGINE_DIR  PLAY_MCP_STATEGRAPH_DIR  (required: SKIPPED, and says so, without them)
//   [PLAY_MCP_RENDERER_DIR] [PLAY_MCP_TEST_TMP]
// The engine calls run under the server's own 20 s limit, as in production.
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createServer } from "../src/tools.mjs";
import { openRooms } from "../src/rooms.mjs";

for (const k of [
  "PLAY_MCP_ENGINE_DIR",
  "PLAY_MCP_DRAW_ENGINE_DIR",
  "PLAY_MCP_STATEGRAPH_DIR",
])
  if (!process.env[k]) {
    console.log(`SKIPPED: ${k} is not set`);
    process.exit(0);
  }
const tmp = fs.mkdtempSync(
  path.join(process.env.PLAY_MCP_TEST_TMP || os.tmpdir(), "play-mcp-proc-net-"),
);
const COMMONS_COMMIT = "c35635290528";
const PATH =
  "subjects/sg/legal-profession-act-1966/encodings/part7-process-2026-12/part7-act.l4";
const server = createServer({
  rooms: openRooms(tmp),
  publicUrl: "https://notebook.example",
  engineDir: process.env.PLAY_MCP_ENGINE_DIR,
  drawEngineDir: process.env.PLAY_MCP_DRAW_ENGINE_DIR,
  stategraphDir: process.env.PLAY_MCP_STATEGRAPH_DIR,
  rendererDir: process.env.PLAY_MCP_RENDERER_DIR,
  skillDirs: [],
});
const lap = async (label, f) => {
  const t0 = performance.now();
  const r = await f();
  console.log(`   ${label}: ${Math.round(performance.now() - t0)} ms`);
  return r;
};
let failed = false;
try {
  const o = await lap("open_from_commons (fetch and check)", () =>
    server.tools.open_from_commons({ path: PATH, ref: COMMONS_COMMIT }),
  );
  assert.ok(!o.isError, JSON.stringify(o).slice(0, 300));
  assert.equal(
    o.check.errors,
    0,
    "the main slice checks clean on the main engine",
  );
  const nb = o.notebook;
  const view = (
    await lap("view (check, #EVAL, logic maps)", () =>
      server.handlePage("view", { notebook: nb }),
    )
  ).body;
  assert.equal(view.clean, true);
  const page = async (args) =>
    (await server.handlePage("processes", { notebook: nb, ...args })).body;
  const list = await lap("processes: the list of rules", () =>
    page({ list: true }),
  );
  assert.equal(list.errors, 0);
  assert.ok(
    list.functions.length >= 20,
    `${list.functions.length} rules have a process graph`,
  );
  // The page's own way: the list, then one rule per call (there is no call that draws them all).
  const drawAll = async () => {
    const processes = [];
    let engine = null;
    for (const f of list.functions) {
      const r = await page({ function: f.function });
      assert.ok(!r.isError, JSON.stringify(r).slice(0, 200));
      processes.push(...r.processes);
      engine = r.engine;
    }
    return { processes, engine };
  };
  assert.equal(list.omitted, 0, "Part VII is under the limit of rules");
  const all = await lap(
    `processes: all ${list.functions.length} drawn, one call each, first time`,
    drawAll,
  );
  assert.equal(all.processes.length, list.functions.length);
  const bad = all.processes.filter((p) => p.error || !p.svg);
  assert.deepEqual(
    bad.map((p) => [p.function, p.error]),
    [],
    "every rule with a lens is drawn",
  );
  const again = await lap("processes: all again, from the cache", drawAll);
  assert.deepEqual(
    again.processes.map((p) => p.svg),
    all.processes.map((p) => p.svg),
  );
  const c = all.processes.find((p) => p.function === "`a complaint is made`");
  assert.ok(c, "`a complaint is made` is one of them");
  assert.ok(c.states > 20 && c.transitions > c.states, JSON.stringify(c));
  assert.ok(c.dead_ends >= 1, 'it has at least one "HENCE of" stub');
  console.log(
    `   ${all.processes.length} drawn with the engine build ${all.engine}; commit ${o.commit.slice(0, 12)}; ` +
      `\`a complaint is made\`: ${c.states} states, ${c.transitions} transitions, ${c.dead_ends} "HENCE of" stubs; ` +
      `SVG ${Math.round(all.processes.reduce((n, p) => n + p.svg.length, 0) / 1024)} KB in all`,
  );
  console.log("PASSED");
} catch (e) {
  failed = true;
  console.error("FAILED:", e?.stack || e);
} finally {
  await server.close();
  fs.rmSync(tmp, { recursive: true, force: true });
  if (failed) process.exitCode = 1;
}
