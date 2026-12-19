// What the person sees after Claude opens an encoding from commons: a scripted "Claude" calls open_from_commons on a running
// server, then the real page loads the notebook's link in headless Chromium. Asserts one cell per file plus the first cell,
// "None: the notebook checks clean", every map drawn, every #ASSERT satisfied, and no console errors.
//   [CHROME=<a Chrome binary>] PLAYWRIGHT=<path to playwright/index.mjs> BASE=https://<host> [SHOTS=<dir>] node test/commons-page.e2e.mjs
// Each wait is a failure on timeout, never a silent pass.
import assert from "node:assert/strict";
import path from "node:path";

const { chromium } = await import(process.env.PLAYWRIGHT || "playwright");
const BASE = (process.env.BASE || "http://127.0.0.1:18765").replace(/\/$/, "");
const SHOTS = process.env.SHOTS;
// POHA s3 with its tests, from the branch the five Singapore Acts' ladder encodings live on (as at 2026-12-03).
const PATH =
  process.env.COMMONS_PATH ||
  "subjects/sg/protection-from-harassment-act-2014/encodings/ladders-sonnet-5.5/pha-s3-tests.l4";
const REF = process.env.COMMONS_REF || "commons-encode/sg-online-harms-ladders";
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
const o = await call("open_from_commons", { path: PATH, ref: REF });
assert.equal(o.isError, false, JSON.stringify(o));
console.log(
  `-- opened ${o.opened} at ${o.commit.slice(0, 12)}: ${o.added.length} files; server check ${o.check.errors} errors; ${o.link}`,
);
const r = await call("read", { notebook: o.notebook });
const want = r.cells.map((c) => c.id);
assert.equal(want.length, o.added.length + 1);

const browser = await chromium.launch(
  process.env.CHROME ? { executablePath: process.env.CHROME } : {},
);
const page = await browser.newPage({ viewport: { width: 1400, height: 900 } });
const consoleErrors = [];
page.on("console", (m) => {
  if (m.type() === "error") consoleErrors.push(m.text());
});
page.on("pageerror", (err) => consoleErrors.push(String(err)));
const t0 = Date.now();
try {
  await page.goto(o.link);
  await page.waitForFunction(
    (n) => document.querySelectorAll("#cells .cell").length === n,
    want.length,
    { timeout: 15000 },
  );
  assert.deepEqual(
    await page.$$eval("#cells .cell", (els) => els.map((x) => x.dataset.id)),
    want,
    "the page shows the cells in the server's order",
  );
  await page.waitForFunction(
    () =>
      /checks clean/.test(
        document.querySelector("#problems")?.textContent || "",
      ) || document.querySelectorAll("#problems li").length > 0,
    null,
    { timeout: 60000 },
  );
  const problems = (await page.textContent("#problems"))
    .replace(/\s+/g, " ")
    .trim();
  assert.match(
    problems,
    /None: the notebook checks clean/,
    problems.slice(0, 300),
  );
  await page.waitForSelector("#maps figure.map", { timeout: 30000 });
  const maps = await page.$$eval("#maps figure.map", (fs) =>
    fs.map((f) => ({
      name: f.querySelector("figcaption")?.textContent,
      svg: !!f.querySelector("svg"),
      error: f.querySelector(".error")?.textContent || null,
    })),
  );
  assert.ok(maps.length >= 1 && maps.every((m) => m.svg), JSON.stringify(maps));
  const results = await page.$$eval("#results li", (lis) =>
    lis.map((li) => ({
      text: li.textContent,
      bad: li.classList.contains("error"),
    })),
  );
  assert.ok(
    results.length > 0 && results.every((x) => !x.bad),
    JSON.stringify(results.filter((x) => x.bad).slice(0, 3)),
  );
  const firstCell = await page.inputValue(
    `.cell[data-id="${want[0]}"] textarea`,
  );
  assert.match(
    firstCell,
    /Required attribution: This Singapore legislation/,
    "the first cell, as the person sees it, carries the attribution",
  );
  if (SHOTS)
    await page.screenshot({
      path: path.join(SHOTS, "commons-opened.png"),
      fullPage: false,
    });
  assert.deepEqual(consoleErrors, [], "no errors in the page console");
  const engineNote = await page.textContent("#engine-note").catch(() => "n/a");
  console.log(
    `-- page: ${want.length} cells (${want.join(", ")}); ${maps.length} maps drawn (${maps.map((m) => m.name).join("; ")}); ${results.length} results, all satisfied; ${engineNote}; ${((Date.now() - t0) / 1000).toFixed(1)} s`,
  );
  console.log("PASSED");
} catch (e) {
  if (SHOTS)
    await page
      .screenshot({
        path: path.join(SHOTS, "commons-FAIL.png"),
        fullPage: true,
      })
      .catch(() => {});
  console.error(
    "FAILED:",
    e.message,
    consoleErrors.length
      ? `\nconsole: ${consoleErrors.slice(0, 3).join(" | ")}`
      : "",
  );
  process.exitCode = 1;
} finally {
  await browser.close();
}
