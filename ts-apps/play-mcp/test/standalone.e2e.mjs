// The standalone page opened FROM DISK with the network OFF: the case of a restricted network.
//   [CHROME=<a Chrome binary>] PLAYWRIGHT=<path to playwright/index.mjs> PAGE=<built notebook-standalone.html> [SHOTS=<dir>] node test/standalone.e2e.mjs
// Each wait asserts that the thing happened; a timeout is a failure.
import assert from "node:assert/strict";
import path from "node:path";
import { pathToFileURL } from "node:url";

const { chromium } = await import(process.env.PLAYWRIGHT || "playwright");
const PAGE = process.env.PAGE;
if (!PAGE) throw new Error("PAGE is not set");
const SHOTS = process.env.SHOTS;
const step = (s) => console.log(`-- ${s}`);
const browser = await chromium.launch(
  process.env.CHROME ? { executablePath: process.env.CHROME } : {},
);
const ctx = await browser.newContext({
  viewport: { width: 1400, height: 900 },
  permissions: ["clipboard-read", "clipboard-write"],
});
await ctx.setOffline(true);
const requests = [];
ctx.on("request", (r) => {
  if (
    !r.url().startsWith("file:") &&
    !r.url().startsWith("blob:") &&
    !r.url().startsWith("data:")
  )
    requests.push(r.url());
});
const page = await ctx.newPage();
const errors = [];
page.on("pageerror", (e) => errors.push(String(e)));
page.on("console", (m) => {
  if (m.type() === "error") errors.push(m.text());
});
const t0 = Date.now();
await page.goto(pathToFileURL(PAGE).href + "?engineTimeout=4000");

step("1. it opens offline, says so, and offers the two buttons");
await page.waitForSelector("#copy-out", { timeout: 5000 });
assert.match(await page.textContent("#tell"), /this computer only/);

step(
  "2. the person types a rule: the page itself checks it, runs it and draws it",
);
const RULE =
  "GIVEN age IS A NUMBER\n      `is a resident` IS A BOOLEAN\nGIVETH A BOOLEAN\n`may vote` age `is a resident` MEANS\n    age >= 18 AND `is a resident`\n\n#EVAL `may vote` 20 TRUE\n#EVAL `may vote` 17 TRUE";
await page.click(".cell textarea");
await page.keyboard.insertText(RULE);
await page.waitForSelector("#maps figure.map svg", { timeout: 30000 });
const firstMapMs = Date.now() - t0;
await page.waitForFunction(
  () =>
    /TRUE[\s\S]*FALSE/.test(
      document.querySelector("#results")?.textContent || "",
    ),
  null,
  { timeout: 10000 },
);
assert.match(await page.textContent("#engine-note"), /checked in this page/);
console.log(
  `   first map ${firstMapMs} ms after opening the file (engine start included)`,
);
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "s1-offline-drafted.png"),
    fullPage: true,
  });

step(
  "3. a typo shows as a problem against its cell and line, as the person types",
);
await page.keyboard.insertText("\n#EVAL `may vote` 20 maybe");
await page.waitForFunction(
  () =>
    /line 9/.test(document.querySelector(".cell .diags")?.textContent || ""),
  null,
  { timeout: 10000 },
);
await page.keyboard.press("Meta+z");
await page.keyboard.press("Control+z");
await page.fill(".cell textarea", RULE);
await page.dispatchEvent(".cell textarea", "input");
await page.waitForFunction(
  () =>
    document.querySelector("#problems")?.textContent.includes("checks clean"),
  null,
  { timeout: 10000 },
);

step('4. "Copy for Claude" gives one l4 block with cell marks');
await page.click("#copy-out");
await page.waitForFunction(
  () => document.querySelector("#xfer-help")?.textContent.startsWith("Copied"),
  null,
  { timeout: 5000 },
);
const out = await page.inputValue("#xfer-text");
assert.match(out, /```l4\n-- %% cell c1\nGIVEN age/);
assert.match(
  await page.evaluate(() => navigator.clipboard.readText()),
  /-- %% cell c1/,
);
// "Download .l4" works offline too, and saves the same text as the l4 block.
const [dl] = await Promise.all([
  page.waitForEvent("download", { timeout: 5000 }),
  page.click("#download"),
]);
const { readFileSync } = await import("node:fs");
assert.equal(dl.suggestedFilename(), "l4-notebook.l4");
assert.equal(
  readFileSync(await dl.path(), "utf8"),
  /```l4\n([\s\S]*?)```/.exec(out)[1],
  'the download is the notebook, as "Copy for Claude" gives it',
);

step(
  '5. "Paste from Claude": a reply with prose and two marked cells replaces the notebook, and the map follows',
);
const reply =
  "Here is the revised notebook. I added the disqualification and split the tests out.\n\n```l4\n-- %% cell c1\nGIVEN age IS A NUMBER\n      `is a resident` IS A BOOLEAN\n      `is disqualified` IS A BOOLEAN\nGIVETH A BOOLEAN\n`may vote` age `is a resident` `is disqualified` MEANS\n    age >= 18 AND `is a resident` AND NOT `is disqualified`\n\n-- %% cell tests\n#EVAL `may vote` 20 TRUE FALSE\n#EVAL `may vote` 20 TRUE TRUE\n```\n\nReadings and assumptions\n- none";
await page.click("#paste-in");
await page.fill("#xfer-text", reply);
await page.click("#xfer-use");
await page.waitForSelector('.cell[data-id="tests"]', { timeout: 5000 });
assert.deepEqual(
  await page.$$eval("#cells .cell", (els) => els.map((x) => x.dataset.id)),
  ["c1", "tests"],
);
await page.waitForFunction(
  () =>
    document
      .querySelector("#maps svg")
      ?.textContent.includes("is disqualified") &&
    /TRUE[\s\S]*FALSE/.test(
      document.querySelector("#results")?.textContent || "",
    ),
  null,
  { timeout: 15000 },
);
if (SHOTS)
  await page.screenshot({
    path: path.join(SHOTS, "s2-offline-pasted.png"),
    fullPage: true,
  });

step("6. kept across a reload (in this browser)");
await page.reload();
await page.waitForSelector('.cell[data-id="tests"]', { timeout: 5000 });
assert.match(
  await page.inputValue('.cell[data-id="c1"] textarea'),
  /is disqualified/,
);

step("7. a rule that never finishes is stopped, and the page keeps working");
await page.click("#paste-in");
await page.fill(
  "#xfer-text",
  "```l4\n-- %% cell c1\nGIVEN n IS A NUMBER\nGIVETH A NUMBER\nDECIDE `f` IS `f` (n PLUS 1)\n\n#EVAL `f` 1\n```",
);
await page.click("#xfer-use");
await page.waitForFunction(
  () =>
    /did not finish/.test(
      document.querySelector("#problems")?.textContent || "",
    ),
  null,
  { timeout: 15000 },
);
await page.click("#paste-in");
await page.fill("#xfer-text", "```l4\n-- %% cell c1\n" + RULE + "\n```");
await page.click("#xfer-use");
await page.waitForSelector("#maps figure.map svg", { timeout: 30000 });

assert.deepEqual(requests, [], "the page made no network request");
assert.deepEqual(errors, [], "no errors in the page console");
await browser.close();
console.log(
  `ALL STEPS PASSED, offline, in ${((Date.now() - t0) / 1000).toFixed(1)} s`,
);
