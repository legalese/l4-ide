// The Processes block in the real page (headless Chromium), against servers this test starts itself:
//   1. a server WITH the drawing engine (thin page, and the page that carries the engine when PAGE is given): the block
//      appears after Logic maps, draws one figure per regulative rule labelled with the drawing engine's build, enlarges
//      without the what-if help, goes away with "Fix the problems" when the notebook has an error and comes back when it is fixed;
//   2. a server WITHOUT it: the block never appears;
//   3. the standalone page opened from a file (PAGE given): no block, because there is no server to ask.
// Not part of `node --test` (it needs a browser):
//   CHROME=<Chrome binary> PLAYWRIGHT=<playwright/index.mjs> PLAY_MCP_ENGINE_DIR=<main engine> PLAY_MCP_DRAW_ENGINE_DIR=<unstable engine>
//   PLAY_MCP_STATEGRAPH_DIR=<@viz-js/viz copy> [PLAY_MCP_RENDERER_DIR=<ladder renderer>] [PAGE=<built notebook-standalone.html>]
//   [PLAY_MCP_TEST_TMP=<dir>] [SHOTS=<dir>] node test/processes.e2e.mjs
// Each wait is a failure on timeout, never a silent pass.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const need = (k) => {
  if (!process.env[k]) {
    console.log(`SKIPPED: ${k} is not set`);
    process.exit(0);
  }
  return process.env[k];
};
const ENGINE = need("PLAY_MCP_ENGINE_DIR"),
  DRAW = need("PLAY_MCP_DRAW_ENGINE_DIR"),
  VIZ = need("PLAY_MCP_STATEGRAPH_DIR");
const { chromium } = await import(process.env.PLAYWRIGHT || "playwright");
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const tmp = fs.mkdtempSync(
  path.join(process.env.PLAY_MCP_TEST_TMP || os.tmpdir(), "play-mcp-proc-"),
);
const SHOTS = process.env.SHOTS;
const readVersion = (dir) => {
  for (const f of ["wasm-version.txt", "version.txt"])
    try {
      return fs.readFileSync(path.join(dir, f), "utf8").trim();
    } catch {
      /* next */
    }
  return null;
};
const drawBuild = readVersion(DRAW),
  mainBuild = readVersion(ENGINE);
assert.ok(drawBuild, "the drawing engine directory has a version file");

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

const servers = [];
async function startServer(extraEnv, page) {
  const port = 19000 + Math.floor(Math.random() * 3000);
  const dir = fs.mkdtempSync(path.join(tmp, "rooms-"));
  const env = {
    ...process.env,
    PLAY_MCP_ROOMS_DIR: dir,
    PLAY_MCP_PORT: String(port),
    PLAY_MCP_PUBLIC_URL: `http://127.0.0.1:${port}`,
    PLAY_MCP_ENGINE_DIR: ENGINE,
    PLAY_MCP_COMMONS: "off",
    ...extraEnv,
  };
  // What this server has is only what the caller names, whatever this test's own environment holds.
  for (const k of [
    "PLAY_MCP_DRAW_ENGINE_DIR",
    "PLAY_MCP_STATEGRAPH_DIR",
    "PLAY_MCP_RENDERER_DIR",
    "PLAY_MCP_STANDALONE",
  ])
    if (!(k in extraEnv)) delete env[k];
  if (page) env.PLAY_MCP_STANDALONE = page;
  const p = spawn(process.execPath, [path.join(root, "bin/http.mjs")], {
    env,
    stdio: ["ignore", "ignore", "pipe"],
  });
  servers.push(p);
  await new Promise((resolve, reject) => {
    const t = setTimeout(
      () => reject(new Error("server did not start")),
      15000,
    );
    p.stderr.on("data", (d) => {
      if (String(d).includes("listening")) {
        clearTimeout(t);
        resolve();
      }
    });
  });
  const BASE = `http://127.0.0.1:${port}`;
  let id = 0;
  const call = async (name, args) => {
    const j = await (
      await fetch(`${BASE}/mcp`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: ++id,
          method: "tools/call",
          params: { name, arguments: args },
        }),
      })
    ).json();
    return { ...j.result.structuredContent, isError: j.result.isError };
  };
  return { BASE, call };
}

const browser = await chromium.launch(
  process.env.CHROME ? { executablePath: process.env.CHROME } : {},
);
const shot = async (page, name) =>
  SHOTS && (await page.screenshot({ path: path.join(SHOTS, name) }));
let failed = false;
const step = (s) => console.log(`-- ${s}`);

async function newNotebook(srv, text) {
  const nb = await srv.call("new_notebook", {});
  const e = await srv.call("edit", {
    notebook: nb.notebook,
    base_version: 0,
    ops: [{ op: "replace", cell: "c1", text }],
  });
  assert.equal(e.ok, true, JSON.stringify(e));
  return { code: nb.notebook, version: e.version, link: nb.link };
}
const headings = (page) =>
  page.$$eval(".right > h2", (hs) =>
    hs.filter((h) => !h.hidden).map((h) => h.textContent),
  );

async function withServer(label, env, pageFile) {
  const srv = await startServer(env, pageFile);
  const page = await browser.newPage({
    viewport: { width: 1400, height: 1000 },
  });
  const consoleErrors = [];
  page.on("console", (m) => {
    if (m.type() === "error") consoleErrors.push(m.text());
  });
  page.on("pageerror", (err) => consoleErrors.push(String(err)));
  return { srv, page, consoleErrors, label };
}

try {
  for (const [label, pageFile] of [
    ["thin page", null],
    ...(process.env.PAGE
      ? [["page that carries the engine", process.env.PAGE]]
      : []),
  ]) {
    step(`${label}: a server with the drawing engine`);
    const { srv, page, consoleErrors } = await withServer(
      label,
      {
        PLAY_MCP_DRAW_ENGINE_DIR: DRAW,
        PLAY_MCP_STATEGRAPH_DIR: VIZ,
        ...(process.env.PLAY_MCP_RENDERER_DIR
          ? { PLAY_MCP_RENDERER_DIR: process.env.PLAY_MCP_RENDERER_DIR }
          : {}),
      },
      pageFile,
    );
    const nb = await newNotebook(srv, SALE);
    await page.goto(nb.link);
    await page.waitForSelector('#processes figure.map[data-fn="sale"] svg', {
      timeout: 60000,
    });
    assert.deepEqual(
      await headings(page),
      ["Logic maps", "Processes", "Results", "Problems"],
      "the Processes block comes after Logic maps and before Results",
    );
    const figs = await page.$$eval("#processes figure.map", (fs) =>
      fs.map((f) => ({
        fn: f.dataset.fn,
        engine: f.querySelector(".map-engine")?.textContent,
        nodeTitles: f.querySelectorAll("svg g.node title, svg g.edge title")
          .length,
        texts: [...f.querySelectorAll("svg text")].map((t) => t.textContent),
        stale: f.classList.contains("stale"),
      })),
    );
    assert.deepEqual(
      figs.map((f) => f.fn),
      ["sale"],
      "one figure: the regulative rule, and not the decision rule",
    );
    assert.equal(
      figs[0].engine,
      `engine build ${drawBuild}`,
      "the figure says which build drew it",
    );
    assert.notEqual(
      drawBuild,
      mainBuild,
      "the two engines are different builds",
    );
    assert.equal(
      figs[0].nodeTitles,
      0,
      "Graphviz's node and edge titles are not left as tooltips",
    );
    assert.ok(
      figs[0].texts.some((t) => /Buyer/.test(t)) &&
        figs[0].texts.some((t) => /Seller/.test(t)),
      `the drawing names both parties: ${figs[0].texts.join(" | ").slice(0, 200)}`,
    );
    assert.equal(figs[0].stale, false);
    // The decision rule is still drawn as a logic map, in its own block.
    if (process.env.PLAY_MCP_RENDERER_DIR || pageFile) {
      await page.waitForSelector('#maps figure.map[data-fn*="is adult"] svg', {
        timeout: 30000,
      });
    }
    // Enlarge: the full-window view opens with the drawing and does not offer what-if clicks.
    await page.click('#processes figure.map[data-fn="sale"] .map-big');
    await page.waitForSelector("#map-view[open] #map-view-body svg");
    assert.equal(
      (await page.textContent(".map-view-help")).trim(),
      "Scroll or pinch to zoom, drag to move.",
    );
    assert.equal(await page.isHidden("#map-view-reset"), true);
    assert.equal(
      await page.$$eval(
        "#map-view-body svg g.node title, #map-view-body svg g.edge title",
        (t) => t.length,
      ),
      0,
      'the enlarged graph has no Graphviz titles either: they would show as tooltips ("0", "0->1")',
    );
    await shot(page, `processes-${label.replace(/\W+/g, "-")}-enlarged.png`);
    await page.click("#map-view-close");
    await shot(page, `processes-${label.replace(/\W+/g, "-")}.png`);

    step(
      `${label}: an error in the notebook takes the drawings away; fixing it brings them back`,
    );
    const r = await srv.call("read", { notebook: nb.code });
    let e = await srv.call("edit", {
      notebook: nb.code,
      base_version: r.version,
      ops: [
        {
          op: "edit",
          cell: "c1",
          old_text: "age AT LEAST 18",
          new_text: 'age AT LEAST "eighteen"',
        },
      ],
    });
    assert.equal(e.ok, true, JSON.stringify(e));
    await page.waitForFunction(
      () =>
        /Fix the problems below to see the process graphs/.test(
          document.querySelector("#processes")?.textContent || "",
        ) && !document.querySelector("#processes figure.map"),
      null,
      { timeout: 30000 },
    );
    e = await srv.call("edit", {
      notebook: nb.code,
      base_version: e.version,
      ops: [
        {
          op: "edit",
          cell: "c1",
          old_text: 'age AT LEAST "eighteen"',
          new_text: "age AT LEAST 18",
        },
      ],
    });
    assert.equal(e.ok, true, JSON.stringify(e));
    await page.waitForSelector('#processes figure.map[data-fn="sale"] svg', {
      timeout: 60000,
    });
    assert.deepEqual(consoleErrors, [], "no errors in the page console");

    step(`${label}: Claude's draw tool, kind process`);
    const tl = await (
      await fetch(`${srv.BASE}/mcp`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 99, method: "tools/list" }),
      })
    ).json();
    const draw = tl.result.tools.find((t) => t.name === "draw");
    assert.deepEqual(draw.inputSchema.properties.kind.enum, [
      "logic_map",
      "process",
    ]);
    const d = await srv.call("draw", {
      notebook: nb.code,
      kind: "process",
      function: "sale",
    });
    assert.equal(d.isError, false, JSON.stringify(d).slice(0, 300));
    assert.equal(d.engine, drawBuild);
    assert.match(d.dot, /^digraph/);
    assert.ok(
      d.structure.states.length >= 4 && d.structure.transitions.length >= 4,
    );
    await page.close();
  }

  step(
    "a busy drawing engine and a notebook with more rules than are drawn, as the page shows them (the server's answers staged)",
  );
  {
    const { srv, page, consoleErrors } = await withServer(
      "staged",
      { PLAY_MCP_DRAW_ENGINE_DIR: DRAW, PLAY_MCP_STATEGRAPH_DIR: VIZ },
      null,
    );
    const nb = await newNotebook(srv, SALE);
    let lists = 0;
    await page.route("**/api/processes", async (route) => {
      const body = JSON.parse(route.request().postData() || "{}");
      if (!body.list) return route.continue();
      if (++lists === 1)
        // An address that has used up its share of the drawing engine: 429, whichever route it came by.
        return route.fulfill({
          status: 429,
          headers: { "retry-after": "60" },
          json: {
            error:
              "too many requests to the drawing engine from here; try again in a few minutes",
            rateLimited: true,
          },
        });
      if (lists === 2)
        return route.fulfill({
          json: {
            available: true,
            busy: true,
            isError: true,
            error:
              "the drawing engine is busy: 6 calls are already waiting for it",
          },
        });
      const j = await (await route.fetch()).json();
      return route.fulfill({ json: { ...j, omitted: 15 } });
    });
    await page.goto(nb.link);
    await page.waitForFunction(
      () =>
        /asked us to slow down/.test(
          document.querySelector("#processes-note")?.textContent || "",
        ),
      null,
      { timeout: 30000 },
    );
    await page.waitForFunction(
      () =>
        /engine is busy; trying again/.test(
          document.querySelector("#processes-note")?.textContent || "",
        ),
      null,
      { timeout: 30000 },
    );
    assert.equal(
      await page.isHidden("#processes"),
      false,
      "the block shows the wait",
    );
    await page.waitForSelector('#processes figure.map[data-fn="sale"] svg', {
      timeout: 60000,
    });
    assert.ok(lists >= 3, "the page asked again after each wait");
    assert.match(
      await page.textContent("#processes-note"),
      /Drawn: 1 of the notebook's 16 rules/,
    );
    assert.deepEqual(
      consoleErrors.filter((m) => !/status of 429/.test(m)),
      [],
      "no errors in the page console but the browser's own note of the staged 429",
    );
    await page.close();
  }

  step("a server without the drawing engine: no block, no kind");
  {
    const { srv, page, consoleErrors } = await withServer("none", {}, null);
    const nb = await newNotebook(srv, SALE);
    await page.goto(nb.link);
    await page.waitForFunction(
      () =>
        /checked/.test(
          document.querySelector("#engine-note")?.textContent || "",
        ),
      null,
      { timeout: 30000 },
    );
    await new Promise((z) => setTimeout(z, 3500)); // longer than the page's wait before it asks for processes
    assert.deepEqual(
      await headings(page),
      ["Logic maps", "Results", "Problems"],
      "no Processes heading",
    );
    assert.equal(await page.isHidden("#processes"), true);
    const tl = await (
      await fetch(`${srv.BASE}/mcp`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }),
      })
    ).json();
    assert.equal(
      tl.result.tools.find((t) => t.name === "draw").inputSchema.properties
        .kind,
      undefined,
      "draw does not mention kind",
    );
    const d = await srv.call("draw", { notebook: nb.code, kind: "process" });
    assert.equal(d.isError, true);
    assert.match(d.error, /PLAY_MCP_DRAW_ENGINE_DIR/);
    assert.deepEqual(consoleErrors, [], "no errors in the page console");
    await page.close();
  }

  if (process.env.PAGE) {
    step(
      "the standalone page opened from a file has no server to ask: no Processes block at all",
    );
    const page = await browser.newPage({
      viewport: { width: 1400, height: 1000 },
    });
    await page.goto("file://" + path.resolve(process.env.PAGE));
    await page.waitForFunction(
      () =>
        /checked in this page/.test(
          document.querySelector("#engine-note")?.textContent || "",
        ),
      null,
      { timeout: 30000 },
    );
    await new Promise((z) => setTimeout(z, 3500)); // longer than the page's wait before it would ask a server
    assert.deepEqual(
      await headings(page),
      ["Logic maps", "Results", "Problems"],
      "no Processes heading",
    );
    assert.equal(await page.isHidden("#processes"), true);
    assert.doesNotMatch(
      await page.textContent(".right"),
      /Process graphs need the server/,
      "no instruction to go to a server that may have no such engine",
    );
    await shot(page, "processes-offline.png");
    await page.close();
  } else console.log("SKIPPED the offline step: PAGE is not set");

  console.log("PASSED");
} catch (e) {
  failed = true;
  console.error("FAILED:", e?.stack || e);
} finally {
  await browser.close();
  for (const p of servers) p.kill();
  fs.rmSync(tmp, { recursive: true, force: true });
  if (failed) process.exitCode = 1;
}
