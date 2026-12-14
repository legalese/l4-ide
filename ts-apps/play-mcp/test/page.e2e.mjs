// End-to-end: the real page in headless Chromium, and a scripted "Claude" calling /mcp, against a running server.
// Not part of `node --test` (it needs a browser):
//   [CHROME=<a Chrome binary>] PLAYWRIGHT=<path to playwright/index.mjs> BASE=http://127.0.0.1:18765 SHOTS=<dir> node test/page.e2e.mjs
// Or as the LOCAL BRIDGE: "Claude" speaks stdio to bin/stdio.mjs, which also serves the page on localhost:
//   BRIDGE=1 BRIDGE_DIR=<empty dir> BRIDGE_PORT=<port> PLAY_MCP_ENGINE_DIR=.. PLAY_MCP_RENDERER_DIR=.. PLAY_MCP_STANDALONE=.. node test/page.e2e.mjs
// Each step asserts that the thing it waits for HAPPENED (a timeout is a failure, never a silent pass).
import assert from "node:assert/strict";
import path from "node:path";

const { chromium } = await import(process.env.PLAYWRIGHT || "playwright");
const BRIDGE = process.env.BRIDGE === "1";
const BASE = BRIDGE
  ? `http://127.0.0.1:${process.env.BRIDGE_PORT}`
  : process.env.BASE || "http://127.0.0.1:18765";
const SHOTS = process.env.SHOTS;
let rpcId = 1;
let rpc;
if (BRIDGE) {
  const { spawn } = await import("node:child_process");
  const { fileURLToPath } = await import("node:url");
  const bin = path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    "../bin/stdio.mjs",
  );
  const child = spawn(process.execPath, [bin], {
    env: {
      ...process.env,
      PLAY_MCP_DIR: process.env.BRIDGE_DIR,
      PLAY_MCP_LOCAL_PORT: process.env.BRIDGE_PORT,
    },
    stdio: ["pipe", "pipe", "inherit"],
  });
  process.on("exit", () => child.kill());
  let buf = "";
  const waiting = new Map();
  child.stdout.on("data", (d) => {
    buf += d;
    let nl;
    while ((nl = buf.indexOf("\n")) >= 0) {
      const m = JSON.parse(buf.slice(0, nl));
      buf = buf.slice(nl + 1);
      waiting.get(m.id)?.(m);
      waiting.delete(m.id);
    }
  });
  rpc = (msg) =>
    new Promise((resolve) => {
      waiting.set(msg.id, resolve);
      child.stdin.write(JSON.stringify(msg) + "\n");
    });
  await rpc({
    jsonrpc: "2.0",
    id: rpcId++,
    method: "initialize",
    params: {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "e2e" },
    },
  });
  for (let i = 0; i < 50; i++) {
    try {
      if ((await fetch(`${BASE}/healthz`)).ok) break;
    } catch {
      await new Promise((r) => setTimeout(r, 100));
    }
  }
} else {
  rpc = async (msg) =>
    (
      await fetch(`${BASE}/mcp`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(msg),
      })
    ).json();
}
async function claude(name, args = {}) {
  if (BRIDGE) {
    args = { ...args };
    delete args.notebook;
  }
  const j = await rpc({
    jsonrpc: "2.0",
    id: rpcId++,
    method: "tools/call",
    params: { name, arguments: args },
  });
  return { ...j.result.structuredContent, isError: j.result.isError };
}
const step = (s) => console.log(`-- ${s}`);
/** Wait until Claude's read shows a cell whose text matches re (a save is proven on the server, not by a status line). */
async function serverHas(cell, re, ms = 8000) {
  const end = Date.now() + ms;
  for (;;) {
    const r = await claude("read", { notebook: N });
    const c = r.cells.find((x) => x.id === cell);
    if (c && re.test(c.text)) return r;
    if (Date.now() > end)
      throw new Error(`the server never showed ${re} in cell ${cell}`);
    await new Promise((z) => setTimeout(z, 150));
  }
}
const t0 = Date.now();
const since = () => `${((Date.now() - t0) / 1000).toFixed(1)} s`;

const nb = BRIDGE
  ? { notebook: undefined, link: (await claude("read", {})).page }
  : await claude("new_notebook", {});
const N = nb.notebook;
if (BRIDGE)
  assert.match(
    nb.link,
    /^http:\/\/127\.0\.0\.1:\d+\/n$/,
    "read tells Claude the page link",
  );
const RULE =
  "GIVEN age IS A NUMBER\n      `is a resident` IS A BOOLEAN\nGIVETH A BOOLEAN\n`may vote` age `is a resident` MEANS\n    age >= 18 AND `is a resident`";
let e = await claude("edit", {
  notebook: N,
  base_version: 0,
  ops: [
    { op: "replace", cell: "c1", text: RULE },
    {
      op: "insert",
      after: "c1",
      id: "tests",
      text: "#EVAL `may vote` 20 TRUE",
    },
  ],
});
assert.equal(e.ok, true);

const onFail = async (e) => {
  console.error("FAILED:", e?.message || e);
  try {
    if (SHOTS && typeof page !== "undefined")
      await page.screenshot({
        path: path.join(SHOTS, "FAIL.png"),
        fullPage: true,
      });
  } catch {}
  process.exit(1);
};
process.on("unhandledRejection", onFail);
process.on("uncaughtException", onFail);
const browser = await chromium.launch(
  process.env.CHROME ? { executablePath: process.env.CHROME } : {},
);
const page = await browser.newPage({ viewport: { width: 1400, height: 900 } });
const consoleErrors = [];
page.on("console", (m) => {
  if (m.type() === "error") consoleErrors.push(m.text());
});
page.on("pageerror", (err) => consoleErrors.push(String(err)));
await page.goto(nb.link);

step("1. the page shows what Claude wrote, the map and the result");
await page.waitForFunction(
  () =>
    document
      .querySelector('.cell[data-id="c1"] textarea')
      ?.value.includes("may vote"),
  null,
  { timeout: 8000 },
);
await page.waitForSelector("#maps figure.map svg", { timeout: 15000 });
await page.waitForFunction(
  () => document.querySelector("#results")?.textContent.includes("TRUE"),
  null,
  { timeout: 8000 },
);
assert.match(await page.textContent("#maps figcaption"), /may vote/);
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "1-claude-wrote.png"),
    fullPage: true,
  });

step(
  "2. Claude edits a cell: the page shows it, flashes it, and the map follows",
);
let r = await claude("read", { notebook: N });
const tEdit = Date.now();
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [
    {
      op: "edit",
      cell: "c1",
      old_text: "age >= 18 AND `is a resident`",
      new_text: "age >= 18 AND `is a resident` AND NOT `is disqualified`",
    },
    {
      op: "edit",
      cell: "c1",
      old_text: "`is a resident` IS A BOOLEAN",
      new_text:
        "`is a resident` IS A BOOLEAN\n      `is disqualified` IS A BOOLEAN",
    },
    {
      op: "edit",
      cell: "c1",
      old_text: "`may vote` age `is a resident` MEANS",
      new_text: "`may vote` age `is a resident` `is disqualified` MEANS",
    },
    {
      op: "replace",
      cell: "tests",
      text: "#EVAL `may vote` 20 TRUE FALSE\n#EVAL `may vote` 20 TRUE TRUE",
    },
  ],
});
assert.equal(e.ok, true, JSON.stringify(e));
await page.waitForFunction(
  () =>
    document
      .querySelector('.cell[data-id="c1"] textarea')
      ?.value.includes("is disqualified"),
  null,
  { timeout: 5000 },
);
const shownMs = Date.now() - tEdit;
await page.waitForFunction(
  () =>
    document
      .querySelector('.cell[data-id="c1"] .cell-note')
      ?.textContent.includes("changed by"),
  null,
  { timeout: 3000 },
);
await page.waitForFunction(
  () =>
    document.querySelector("#maps")?.textContent.length > 0 &&
    document.querySelectorAll("#results li").length === 2,
  null,
  { timeout: 15000 },
);
assert.match(await page.textContent("#results"), /TRUE[\s\S]*FALSE/);
console.log(
  `   Claude's edit reached the page in ${shownMs} ms (poll every 1 s); activity line: ${await page.textContent("#activity")}`,
);
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "2-claude-edited.png"),
    fullPage: true,
  });

step("3. the person types in a cell: Claude reads it, marked as the page's");
await page.click('.cell[data-id="tests"] textarea');
await page.keyboard.press("End");
await page.keyboard.press("Control+End");
await page.keyboard.type("\n#EVAL `may vote` 17 TRUE FALSE");
r = await serverHas("tests", /17 TRUE FALSE/);
assert.match(r.cells.find((c) => c.id === "tests").text, /17 TRUE FALSE/);
assert.equal(r.recent.at(-1).actor, "page");
await page.waitForFunction(
  () => document.querySelectorAll("#results li").length === 3,
  null,
  { timeout: 15000 },
);
console.log(
  `   results now: ${(await page.textContent("#results")).replace(/\s+/g, " ")}`,
);

assert.equal(
  await page.$$eval(".conflict:not([hidden])", (els) => els.length),
  0,
  "no collision box opened on the person's own typing",
);
step("4. where the person is working reaches Claude");
await page.click('.cell[data-id="c1"] textarea');
await page.keyboard.press("Control+Home");
await page.waitForTimeout(1800);
r = await claude("read", { notebook: N });
assert.equal(r.selection?.cell, "c1", JSON.stringify(r.selection));

step("5. a collision: the person is typing in a cell when Claude changes it");
await page.click('.cell[data-id="tests"] textarea');
await page.keyboard.press("Control+End");
await page.keyboard.type("\n-- the person was here"); // dirty, not yet saved (save waits 700 ms)
r = await claude("read", { notebook: N });
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [
    {
      op: "edit",
      cell: "tests",
      old_text: "20 TRUE TRUE",
      new_text: "30 TRUE TRUE",
    },
  ],
});
assert.equal(e.ok, true, "Claude's edit lands first, on the version it read");
await page.waitForSelector('.cell[data-id="tests"] .conflict:not([hidden])', {
  timeout: 6000,
});
const banner = await page.textContent('.cell[data-id="tests"] .conflict');
assert.match(banner, /Claude changed this cell/);
assert.match(
  await page.inputValue('.cell[data-id="tests"] textarea'),
  /the person was here/,
  "the person's words are still in the cell",
);
r = await claude("read", { notebook: N });
assert.doesNotMatch(
  r.cells.find((c) => c.id === "tests").text,
  /the person was here/,
  "and were NOT written over Claude's change",
);
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "5-collision.png"),
    fullPage: true,
  });
await page.click(
  '.cell[data-id="tests"] .conflict button:has-text("Keep mine")',
);
r = await serverHas("tests", /the person was here/);
assert.match(r.cells.find((c) => c.id === "tests").text, /the person was here/);
console.log(
  "   \"Keep mine\" wrote the person's text on top of the current version; Claude's 30 was replaced by the person's copy, as chosen",
);

step("6. Claude's stale edit is refused, with the current text");
const stale = await claude("edit", {
  notebook: N,
  base_version: 1,
  ops: [{ op: "replace", cell: "tests", text: "stale" }],
});
assert.equal(stale.conflict, true);
assert.equal(stale.isError, true);

step("7. Claude adds a cell; the page shows it");
r = await claude("read", { notebook: N });
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [
    {
      op: "insert",
      after: "c1",
      id: "note",
      text: '-- ASSUMPTION: "resident" means resident on the day of the vote',
    },
  ],
});
await page.waitForSelector('.cell[data-id="note"]', { timeout: 5000 });
const ids = await page.$$eval("#cells .cell", (els) =>
  els.map((x) => x.dataset.id),
);
assert.deepEqual(ids, ["c1", "note", "tests"]);
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "7-final.png"),
    fullPage: true,
  });

step(
  "8. a wide map stays readable: drawn at its own size, scrolled sideways, and enlarged to the window",
);
// Box text as it lands on screen: the font size inside the drawing times the drawing's on-screen scale.
const textPx = (sel) =>
  page.$eval(sel, (svg) => {
    const vb = svg.viewBox.baseVal,
      t = svg.querySelector("text");
    return (
      (parseFloat(getComputedStyle(t).fontSize) *
        svg.getBoundingClientRect().width) /
      vb.width
    );
  });
const WIDE = [
  "the respondent intended to cause the victim harassment alarm or distress",
  "the respondent used threatening abusive or insulting words or behaviour",
  "the respondent made a threatening abusive or insulting communication",
  "the victim was within the hearing or sight of the respondent",
  "the respondent had a reasonable excuse for the conduct",
];
const WIDE_RULE =
  `GIVEN ${WIDE.map((w) => `\`${w}\` IS A BOOLEAN`).join("\n      ")}\nGIVETH A BOOLEAN\n\`is a wide map\` ${WIDE.map((w) => `\`${w}\``).join(" ")} MEANS\n` +
  `    \`${WIDE[0]}\` AND (\`${WIDE[1]}\` OR \`${WIDE[2]}\`) AND \`${WIDE[3]}\` AND NOT \`${WIDE[4]}\``;
r = await claude("read", { notebook: N });
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [{ op: "insert", after: "tests", id: "wide", text: WIDE_RULE }],
});
assert.equal(e.ok, true, JSON.stringify(e));
const WIDE_SVG = '#maps figure.map[data-fn="`is a wide map`"] svg';
await page.waitForSelector(WIDE_SVG, { timeout: 15000 });
// Ruled 2026-12-05: a long label breaks onto at most 3 lines no wider than 280 px, as the Commons pages are
// drawn. A wrapped label is still ONE <text data-value> (one <tspan> per line), and its <title> holds the whole label.
const wrapped = await page.$eval(WIDE_SVG, (svg) =>
  [...svg.querySelectorAll("text[data-value]")].map((t) => ({
    label: (t.querySelector("title") || t).textContent,
    lines: t.querySelectorAll("tspan").length,
    box: Math.round(
      +svg
        .querySelector(`rect[data-value="${t.dataset.value}"]`)
        .getAttribute("width"),
    ),
  })),
);
for (const w of WIDE) {
  const x = wrapped.find((y) => y.label === w);
  assert.ok(
    x && x.lines >= 2 && x.lines <= 3,
    `"${w}" is drawn on 2 or 3 lines: ${JSON.stringify(x)}`,
  );
  assert.ok(
    x.box <= 340,
    `its box is about 280 px of text wide, not one long line: ${JSON.stringify(x)}`,
  );
}
console.log(
  `   wrapped labels: ${wrapped.map((x) => `${x.lines} lines, box ${x.box}`).join("; ")}`,
);
const inPanel = await textPx(WIDE_SVG);
assert.ok(
  inPanel >= 10,
  `the wide map's words are ${inPanel.toFixed(1)} px in the panel`,
);
const wideFig = '#maps figure.map[data-fn="`is a wide map`"]';
assert.equal(
  await page.$eval(`${wideFig} .map-hint`, (h) => h.hidden),
  false,
  "the panel says the map scrolls sideways",
);
await page.$eval(`${wideFig} .map-scroll`, (b) => {
  b.scrollLeft = 200;
});
r = await claude("read", { notebook: N }); // a change elsewhere redraws every map: the scroll place is kept
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [
    {
      op: "edit",
      cell: "note",
      old_text: "day of the vote",
      new_text: "day of the vote.",
    },
  ],
});
await page.waitForFunction(
  () =>
    document
      .querySelector('.cell[data-id="note"] textarea')
      ?.value.includes("vote."),
  null,
  { timeout: 5000 },
);
await page.waitForTimeout(1500);
assert.ok(
  Math.abs(
    (await page.$eval(`${wideFig} .map-scroll`, (b) => b.scrollLeft)) - 200,
  ) <= 1,
  "the sideways place survives a redraw",
);
// The full-window view, like a photo in a gallery: "Enlarge" (or a click on the map) opens it fitted to the window.
await page.click(`${wideFig} .map-big`);
await page.waitForSelector("#map-view[open] #map-view-body svg", {
  timeout: 3000,
});
assert.match(await page.textContent("#map-view-title"), /is a wide map/);
const fitBox = () =>
  page.$eval("#map-view-body svg", (svg) => {
    const r = svg.getBoundingClientRect(),
      b = svg.parentElement;
    return {
      w: r.width,
      h: r.height,
      box: b.clientWidth,
      boxH: b.clientHeight,
      vbw: svg.viewBox.baseVal.width,
    };
  });
const zoomPct = async () => parseInt(await page.textContent("#map-view-zoom"));
const fit = await fitBox(),
  fitPct = await zoomPct();
assert.ok(
  fit.w <= fit.box && fit.h <= fit.boxH,
  `it opens fitted to the window: ${Math.round(fit.w)} x ${Math.round(fit.h)} in ${fit.box} x ${fit.boxH} px`,
);
if (SHOTS)
  await page.screenshot({ path: path.join(SHOTS, "8-enlarged-fit.png") });
// + and − step, and stop at the limits: 400% at the top (a box's words about 56 px), and the smaller of 10% and the fit at the bottom.
for (let i = 0; i < 20; i++) await page.click("#map-view-in");
assert.equal(await zoomPct(), 400);
const atTop = await textPx("#map-view-body svg");
assert.ok(atTop >= 50, `at 400% the words are ${atTop.toFixed(1)} px`);
for (let i = 0; i < 5; i++) await page.click("#map-view-out"); // 300, 200, 150, 125, 100
assert.equal(await zoomPct(), 100);
const enlarged = await textPx("#map-view-body svg");
assert.ok(enlarged >= 10, `at 100% the words are ${enlarged.toFixed(1)} px`);
await page.click("#map-view-out");
assert.equal(await zoomPct(), 80);
const zoomedOut = await textPx("#map-view-body svg");
assert.ok(
  Math.abs(zoomedOut - enlarged * 0.8) < 0.2,
  `at 80% the words are ${zoomedOut.toFixed(1)} px`,
);
for (let i = 0; i < 20; i++) await page.click("#map-view-out");
assert.equal(
  await zoomPct(),
  Math.round(Math.min(0.1, fit.w / fit.vbw) * 100),
  "the bottom of the zoom is the smaller of 10% and the fit",
);
await page.click("#map-view-fit");
assert.equal(await zoomPct(), fitPct, '"Fit to window" goes back to the fit');
// The wheel zooms about the pointer: the point of the map under it stays under it.
let sv = await page.$eval("#map-view-body svg", (s) => {
  const r = s.getBoundingClientRect();
  return { x: r.left, y: r.top, w: r.width, h: r.height };
});
const px = sv.x + 0.3 * sv.w,
  py = sv.y + 0.5 * sv.h;
await page.mouse.move(px, py);
for (let i = 0; i < 4; i++) {
  await page.mouse.wheel(0, -200);
  await page.waitForTimeout(60);
}
const wheeled = await zoomPct();
assert.ok(wheeled > fitPct, `the wheel zoomed in: ${fitPct}% -> ${wheeled}%`);
sv = await page.$eval("#map-view-body svg", (s) => {
  const r = s.getBoundingClientRect();
  return { x: r.left, y: r.top, w: r.width, h: r.height };
});
const under = (px - sv.x) / sv.w;
assert.ok(
  Math.abs(under - 0.3) < 0.02,
  `the point under the pointer stayed put: ${under.toFixed(3)} of the width, was 0.300`,
);
// A pinch arrives as a wheel event with ctrlKey (Chrome, Firefox); a mostly sideways two-finger swipe moves the map sideways.
const wheel = (init) =>
  page.$eval(
    "#map-view-body",
    (b, init) =>
      b.dispatchEvent(
        new WheelEvent("wheel", { bubbles: true, cancelable: true, ...init }),
      ),
    init,
  );
await wheel({ deltaY: -30, ctrlKey: true, clientX: px, clientY: py });
const pinched = await zoomPct();
assert.ok(pinched > wheeled, `a pinch zoomed in: ${wheeled}% -> ${pinched}%`);
const left0 = await page.$eval("#map-view-body", (b) => b.scrollLeft);
await wheel({ deltaX: 120, deltaY: 5, clientX: px, clientY: py });
assert.equal(await zoomPct(), pinched, "a sideways swipe does not zoom");
assert.ok(
  Math.abs(
    (await page.$eval("#map-view-body", (b) => b.scrollLeft)) - left0 - 120,
  ) <= 1,
  "a sideways swipe moves the map sideways",
);
// Dragging moves the map, even when the press starts on a box, and does not try a value.
await page.click("#map-view-fit");
while ((await zoomPct()) < 150) await page.click("#map-view-in");
await page.$eval("#map-view-body", (b) => {
  b.scrollLeft = 0;
  b.scrollTop = 0;
});
const onBox = await page.$eval("#map-view-body", (b) => {
  // a box's words, on screen
  const v = b.getBoundingClientRect();
  for (const t of b.querySelectorAll("svg text[data-value]")) {
    const r = t.getBoundingClientRect(),
      x = r.left + r.width / 2,
      y = r.top + r.height / 2;
    if (x > v.left + 20 && x < v.right - 200 && y > v.top && y < v.bottom)
      return { x, y };
  }
  return null;
});
assert.ok(onBox, "a box is on screen to start the drag from");
await page.mouse.move(onBox.x, onBox.y);
await page.mouse.down();
await page.mouse.move(onBox.x - 150, onBox.y, { steps: 6 });
await page.mouse.up();
const dragged = await page.$eval("#map-view-body", (b) => b.scrollLeft);
assert.ok(
  Math.abs(dragged - 150) <= 3,
  `a drag moved the map 150 px: scrollLeft ${dragged}`,
);
assert.equal(
  await page.$eval("#map-view-reset", (b) => b.hidden),
  true,
  "the drag tried no value",
);
// A press that starts inside the window and ends on the backdrop does not close it; a click on the dark backdrop does.
const titleAt = await page.$eval("#map-view-title", (t) => {
  const r = t.getBoundingClientRect();
  return { x: r.left + 5, y: r.top + r.height / 2 };
});
await page.mouse.move(titleAt.x, titleAt.y);
await page.mouse.down();
await page.mouse.move(5, 5, { steps: 4 });
await page.mouse.up();
await page.waitForTimeout(200);
assert.equal(
  await page.$eval("#map-view", (d) => d.open),
  true,
  "a press that merely ended on the backdrop left it open",
);
await page.mouse.click(5, 5);
await page.waitForFunction(
  () => !document.getElementById("map-view").open,
  null,
  { timeout: 3000 },
);
// In the panel, a press that moves does not open it; a click on the map (not on a box) does, fitted again.
const panelPt = await page.$eval(`${wideFig} .map-scroll`, (b) => {
  const r = b.getBoundingClientRect(),
    s = b.querySelector("svg").getBoundingClientRect();
  return { x: r.left + 4, y: s.top + 4 };
});
await page.mouse.move(panelPt.x, panelPt.y);
await page.mouse.down();
await page.mouse.move(panelPt.x + 30, panelPt.y, { steps: 4 });
await page.mouse.up();
await page.waitForTimeout(300);
assert.equal(
  await page.$eval("#map-view", (d) => d.open),
  false,
  "a press that moved did not open the map",
);
await page.mouse.click(panelPt.x, panelPt.y);
await page.waitForSelector("#map-view[open] #map-view-body svg", {
  timeout: 3000,
});
assert.equal(await zoomPct(), fitPct, "a click on the map opened it, fitted");
await page.click("#map-view-close");
await page.waitForFunction(
  () => !document.getElementById("map-view").open,
  null,
  { timeout: 3000 },
);
await page.click(`${wideFig} .map-big`);
await page.waitForSelector("#map-view[open]", { timeout: 3000 });
await page.keyboard.press("Escape");
await page.waitForFunction(
  () => !document.getElementById("map-view").open,
  null,
  { timeout: 3000 },
);
console.log(
  `   the wide map's words: ${inPanel.toFixed(1)} px in the panel, ${enlarged.toFixed(1)} px at 100%, ${atTop.toFixed(1)} px at 400%; opens fitted at ${fitPct}%; wheel to ${wheeled}%, pinch to ${pinched}%`,
);

step(
  "9. what-if: clicking a box cycles it unknown, true, false; the current flows through the map; nothing is saved or sent to Claude",
);
assert.ok(
  await page.evaluate(() => !!(window.L4Ladder && window.L4Ladder.labels)),
  "this step needs the page that carries the engine and renderer (PLAY_MCP_STANDALONE)",
);
// The rule is `A AND (B OR C) AND D AND NOT E`, with A..E the five long names.
const facts = (sel) =>
  page.$eval(sel, (svg) => {
    const boxes = Object.fromEntries(
      [...svg.querySelectorAll("rect[data-value]")].map((r) => [
        r.dataset.value,
        r.getAttribute("fill"),
      ]),
    );
    const labels = Object.fromEntries(
      [...svg.querySelectorAll("text[data-value]")].map((t) => [
        (t.querySelector("title") || t).textContent,
        t.dataset.value,
      ]),
    ); // a wrapped label's <title> is the whole label
    const not = [...svg.querySelectorAll("circle")].find((c) =>
      c.getAttribute("stroke"),
    );
    const wires = {};
    for (const l of svg.querySelectorAll("path, line, polyline")) {
      const k = `${l.getAttribute("stroke")}/${l.getAttribute("stroke-width")}`;
      wires[k] = (wires[k] || 0) + 1;
    }
    return {
      boxes,
      labels,
      not: not && {
        fill: not.getAttribute("fill"),
        ring: not.getAttribute("stroke"),
      },
      wires,
    };
  });
const PANEL_MAP = WIDE_SVG;
const f0 = await facts(PANEL_MAP);
const UNKNOWN = f0.boxes[f0.labels[WIDE[0]]];
assert.ok(
  Object.values(f0.boxes).every((x) => x === UNKNOWN) &&
    Object.keys(f0.boxes).length === 5,
  `every box starts unknown: ${JSON.stringify(f0.boxes)}`,
);
assert.equal(
  f0.not.fill,
  f0.not.ring,
  "the NOT circle is one colour while its input is unknown",
);
assert.equal(
  await page.$$eval(`${wideFig} .map-reset`, (x) => x.length),
  0,
  "no Reset before a value is tried",
);
const before = (await claude("read", { notebook: N })).version;
// A wrapped label's middle is the gap between its lines, where the box itself takes the click (it carries the same
// data-value, so the page treats it alike); Playwright calls that "intercepted", so aim at the label's first line.
const clickName = async (i, where = PANEL_MAP) => {
  const t = page
    .locator(`${where} text[data-value]`)
    .filter({ hasText: WIDE[i] })
    .first();
  await (
    (await t.locator("tspan").count()) ? t.locator("tspan").first() : t
  ).click();
  await page.waitForTimeout(120);
};
for (const i of [0, 1, 3]) await clickName(i); // A, B, D: TRUE
await clickName(4);
await clickName(4); // E: TRUE, then FALSE
assert.equal(
  await page.$eval("#map-view", (d) => d.open),
  false,
  "a click on a box tries a value; it does not open the map",
);
const fT = await facts(PANEL_MAP);
const TRUE_FILL = fT.boxes[fT.labels[WIDE[0]]],
  FALSE_FILL = fT.boxes[fT.labels[WIDE[4]]];
assert.ok(
  TRUE_FILL !== UNKNOWN && FALSE_FILL !== UNKNOWN && TRUE_FILL !== FALSE_FILL,
  `true and false boxes look different from unknown: ${JSON.stringify(fT.boxes)}`,
);
assert.equal(
  fT.boxes[fT.labels[WIDE[2]]],
  UNKNOWN,
  "the box not clicked stays unknown",
);
const thick = (w, colour) =>
  Object.entries(w)
    .filter(
      ([k]) => k.startsWith(`${colour}/`) && parseFloat(k.split("/")[1]) >= 3,
    )
    .reduce((n, [, c]) => n + c, 0);
const thin = (w) =>
  Object.entries(w)
    .filter(([k]) => parseFloat(k.split("/")[1]) < 2)
    .reduce((n, [, c]) => n + c, 0);
assert.ok(
  fT.not.fill !== fT.not.ring,
  `the NOT circle takes its wires' colours, ring and fill different: ${JSON.stringify(fT.not)}`,
);
assert.ok(
  thick(fT.wires, fT.not.ring) >= 5,
  `current flows: thick wires in the ring's colour ${fT.not.ring}: ${JSON.stringify(fT.wires)}`,
);
assert.ok(
  thick(fT.wires, fT.not.fill) >= 1,
  `the NOT's other side is drawn in its fill's colour ${fT.not.fill}`,
);
assert.ok(thin(fT.wires) >= 1, "the unknown branch stays a thin wire");
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "9-whatif-panel.png"),
    clip: await page.$eval(wideFig, (f) => {
      const r = f.getBoundingClientRect();
      return { x: r.x, y: r.y, width: r.width, height: r.height };
    }),
  });
await clickName(4);
await clickName(4); // E: unknown, then TRUE
const fE = await facts(PANEL_MAP);
// A click on the last line of a wrapped label (a <tspan>) tries a value like a click anywhere on its box: B goes TRUE to FALSE.
const lastLine = (where, i) =>
  page
    .locator(`${where} text[data-value]`)
    .filter({ hasText: WIDE[i] })
    .first()
    .locator("tspan")
    .last();
await lastLine(PANEL_MAP, 1).click();
await page.waitForTimeout(120);
assert.equal(
  (await facts(PANEL_MAP)).boxes[fE.labels[WIDE[1]]],
  FALSE_FILL,
  "a click on the last line of a wrapped label cycled its box",
);
await lastLine(PANEL_MAP, 1).click();
await page.waitForTimeout(120);
await lastLine(PANEL_MAP, 1).click();
await page.waitForTimeout(120);
assert.deepEqual(
  (await facts(PANEL_MAP)).boxes,
  fE.boxes,
  "two more clicks there: unknown, then TRUE, as before",
);
const gap = await page
  .locator(`${PANEL_MAP} text[data-value]`)
  .filter({ hasText: WIDE[1] })
  .first()
  .boundingBox();
await page.mouse.click(gap.x + gap.width / 2, gap.y + gap.height / 2);
await page.waitForTimeout(120); // the gap between B's lines: the box
assert.equal(
  (await facts(PANEL_MAP)).boxes[fE.labels[WIDE[1]]],
  FALSE_FILL,
  "a click between the lines of a wrapped label (on its box) cycled it too",
);
for (let k = 0; k < 2; k++) {
  await page.mouse.click(gap.x + gap.width / 2, gap.y + gap.height / 2);
  await page.waitForTimeout(120);
}
assert.deepEqual((await facts(PANEL_MAP)).boxes, fE.boxes, "and back to TRUE");
assert.equal(fE.boxes[fE.labels[WIDE[4]]], TRUE_FILL, "E is now true");
assert.notDeepEqual(fE.not, fT.not, "the NOT circle changed with its input");
assert.equal(
  (await claude("read", { notebook: N })).version,
  before,
  "trying values changed nothing in the notebook",
);
// The values survive a redraw caused by a change elsewhere, and a box whose words change loses its value.
r = await claude("read", { notebook: N });
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [
    {
      op: "edit",
      cell: "note",
      old_text: "day of the vote.",
      new_text: "day of the vote",
    },
  ],
});
await page.waitForFunction(
  () =>
    !document
      .querySelector('.cell[data-id="note"] textarea')
      ?.value.includes("vote."),
  null,
  { timeout: 5000 },
);
await page.waitForTimeout(1500);
const fR = await facts(PANEL_MAP);
assert.deepEqual(fR.boxes, fE.boxes, "the values survived the redraw");
r = await claude("read", { notebook: N });
e = await claude("edit", {
  notebook: N,
  base_version: r.version,
  ops: [
    {
      op: "replace",
      cell: "wide",
      text: WIDE_RULE.replaceAll(WIDE[4], "the respondent had a lawful excuse"),
    },
  ],
});
assert.equal(e.ok, true, JSON.stringify(e));
await page.waitForFunction(
  () =>
    [...document.querySelectorAll("#maps svg text[data-value]")].some(
      (t) =>
        (t.querySelector("title") || t).textContent ===
        "the respondent had a lawful excuse",
    ),
  null,
  { timeout: 15000 },
);
await page.waitForTimeout(300);
const fW = await facts(PANEL_MAP);
assert.equal(
  fW.boxes[fW.labels["the respondent had a lawful excuse"]],
  UNKNOWN,
  "the renamed box lost its value",
);
assert.equal(fW.boxes[fW.labels[WIDE[0]]], TRUE_FILL, "the others kept theirs");
// In the full-window view box clicks work too, and both views follow; Reset sets every box back to unknown.
await page.click(`${wideFig} .map-big`);
await page.waitForSelector("#map-view[open] #map-view-body svg", {
  timeout: 3000,
});
assert.equal(
  await page.$eval("#map-view-reset", (b) => b.hidden),
  false,
  "the full-window view offers Reset",
);
await clickName(2, "#map-view-body svg"); // C: TRUE
assert.equal(
  (await facts("#map-view-body svg")).boxes[fW.labels[WIDE[2]]],
  TRUE_FILL,
  "a click in the full-window view tried a value",
);
await lastLine("#map-view-body svg", 2).click();
await page.waitForTimeout(150); // its last line: C FALSE
assert.equal(
  (await facts("#map-view-body svg")).boxes[fW.labels[WIDE[2]]],
  FALSE_FILL,
  "a click on the last line of a wrapped label works full-window too",
);
await lastLine("#map-view-body svg", 2).click();
await page.waitForTimeout(150);
await lastLine("#map-view-body svg", 2).click();
await page.waitForTimeout(150); // unknown, TRUE
assert.equal(
  (await facts("#map-view-body svg")).boxes[fW.labels[WIDE[2]]],
  TRUE_FILL,
);
assert.equal(
  (await facts(PANEL_MAP)).boxes[fW.labels[WIDE[2]]],
  TRUE_FILL,
  "and the panel follows",
);
if (SHOTS) {
  await page.click("#map-view-fit");
  await page.screenshot({ path: path.join(SHOTS, "9-whatif-enlarged.png") });
}
await page.click("#map-view-reset");
assert.ok(
  Object.values((await facts("#map-view-body svg")).boxes).every(
    (x) => x === UNKNOWN,
  ),
  "Reset: every box unknown",
);
assert.equal(await page.$eval("#map-view-reset", (b) => b.hidden), true);
await page.keyboard.press("Escape");
await page.waitForFunction(
  () => !document.getElementById("map-view").open,
  null,
  { timeout: 3000 },
);
assert.ok(
  Object.values((await facts(PANEL_MAP)).boxes).every((x) => x === UNKNOWN),
  "and the panel too",
);
assert.equal(await page.$$eval(`${wideFig} .map-reset`, (x) => x.length), 0);
console.log(
  `   what-if: unknown ${UNKNOWN}, true ${TRUE_FILL}, false ${FALSE_FILL}; NOT circle with E false ${JSON.stringify(fT.not)}, with E true ${JSON.stringify(fE.not)}`,
);

step(
  '10. "Download .l4" saves the whole notebook as one file, in the text "Copy for Claude" gives',
);
r = await claude("read", { notebook: N });
const expected =
  r.cells
    .map((c) => `-- %% cell ${c.id}\n${c.text.replace(/\s+$/, "")}`)
    .join("\n\n") + "\n";
const [download] = await Promise.all([
  page.waitForEvent("download", { timeout: 5000 }),
  page.click("#download"),
]);
const fs = await import("node:fs");
const saved = fs.readFileSync(await download.path(), "utf8");
assert.equal(
  download.suggestedFilename(),
  BRIDGE ? "l4-notebook.l4" : `l4-notebook-${N}.l4`,
);
assert.equal(saved, expected, "the file is the notebook, cell by cell");
console.log(
  `   saved ${download.suggestedFilename()}: ${saved.length} characters, ${r.cells.length} cells`,
);

assert.deepEqual(consoleErrors, [], "no errors in the page console");
const checkedBy =
  (await page.textContent("#engine-note").catch(() => null)) || "n/a";
await browser.close();
console.log(
  `ALL STEPS PASSED in ${since()} (${BRIDGE ? "local bridge, stdio" : `notebook ${N}`}; ${checkedBy})`,
);
process.exit(0);
