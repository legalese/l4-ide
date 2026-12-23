#!/usr/bin/env node
// Run every example (or the .l4 files given) in the page, in a headless Chrome with a profile of
// its own, and compare each record with the one the command line gives.
//   check-page.mjs [--shot FILE.png] [--against CMD] [FILE.l4 ...]
// CMD is a command that prints `--json` records for a file; the default is bin/l4-prove-wasm.mjs.
import { execFile, spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, join } from "node:path";
import { fileURLToPath } from "node:url";
const here = (p) => fileURLToPath(new URL(p, import.meta.url));
const args = process.argv.slice(2);
const opt = (n) =>
  args.includes(n) ? args.splice(args.indexOf(n), 2)[1] : undefined;
const shot = opt("--shot");
const against = (
  opt("--against") ?? here("./l4-prove-wasm.mjs") + " --json"
).split(" ");
const CHROME =
  process.env.CHROME ??
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const profile = mkdtempSync(join(process.env.SCRATCH ?? tmpdir(), "chrome-"));
const port = 8792;
const server = spawn(process.execPath, [here("./serve.mjs"), String(port)], {
  stdio: "inherit",
});
const chrome = spawn(CHROME, [
  "--headless=new",
  "--remote-debugging-port=0",
  `--user-data-dir=${profile}`,
  "--no-first-run",
  "--window-size=1280,1000",
  "about:blank",
]);
let failed = 0;
try {
  const wsUrl = await new Promise((ok, no) => {
    let err = "";
    chrome.stderr.on("data", (d) => {
      err += d;
      const m = err.match(/ws:\/\/\S+/);
      if (m) ok(m[0]);
    });
    setTimeout(
      () => no(new Error("Chrome did not start: " + err.slice(0, 300))),
      20000,
    ).unref();
  });
  const list = await (
    await fetch(`http://${new URL(wsUrl).host}/json/list`)
  ).json();
  const ws = new WebSocket(
    list.find((t) => t.type === "page").webSocketDebuggerUrl,
  );
  await new Promise((ok) => (ws.onopen = ok));
  let id = 0;
  const waiting = new Map();
  ws.onmessage = ({ data }) => {
    const m = JSON.parse(data);
    if (m.id) {
      waiting.get(m.id)(m);
      waiting.delete(m.id);
    } else if (m.method === "Runtime.exceptionThrown")
      console.error("page:", m.params.exceptionDetails.text);
  };
  const send = (method, params = {}) =>
    new Promise((ok) => {
      waiting.set(++id, ok);
      ws.send(JSON.stringify({ id, method, params }));
    });
  const evaluate = async (expression) => {
    const { result } = await send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
    });
    if (result.exceptionDetails)
      throw new Error(
        result.exceptionDetails.exception?.description ??
          result.exceptionDetails.text,
      );
    return result.result.value;
  };
  await send("Runtime.enable");
  await send("Page.enable");
  const t0 = performance.now();
  await send("Page.navigate", { url: `http://127.0.0.1:${port}/web/` });
  const until = async (js, ms) => {
    const end = performance.now() + ms;
    while (!(await evaluate(js))) {
      if (performance.now() > end)
        throw new Error(
          "timed out: " +
            js +
            " status: " +
            (await evaluate('document.getElementById("status")?.textContent')),
        );
      await new Promise((r) => setTimeout(r, 100));
    }
  };
  await until('document.getElementById("go")?.disabled === false', 60000);
  console.log(
    `page ready in ${((performance.now() - t0) / 1000).toFixed(1)} s`,
  );
  const files = args.length
    ? args.map((f) => [f, readFileSync(f, "utf8")])
    : await evaluate(
        '[...document.querySelectorAll("#example option")].map(o => (document.getElementById("example").value = o.value, document.getElementById("example").onchange(), [o.value, document.getElementById("source").value]))',
      );
  for (const [name, source] of files) {
    await evaluate(
      `window.lastResult = null; document.getElementById('source').value = ${JSON.stringify(source)}; document.getElementById('go').click()`,
    );
    await until(
      'window.lastResult !== null && document.getElementById("go").disabled === false',
      300000,
    );
    const page = await evaluate(
      "(({ lines, diagnostics }) => ({ lines, diagnostics }))(window.lastResult)",
    );
    const rows = (page.lines ?? []).map((l) => JSON.parse(l));
    const file = join(profile, "page.l4");
    writeFileSync(file, source);
    const cli = await new Promise((ok) =>
      execFile(
        against[0],
        [...against.slice(1), file],
        { maxBuffer: 1 << 26 },
        (_e, out, err) => {
          if (!out.trim() && err.trim())
            console.log(`  ${against[0]} printed only: ${err.trim()}`);
          ok(out.trim().split("\n").filter(Boolean));
        },
      ),
    );
    // compared as text, so that a rounded number cannot pass; only the file's name differs
    const strip = (lines) =>
      lines.map((l) => l.replace(/"file":"[^"]*"/, '"file":""'));
    const [a, b] = [strip(page.lines ?? []), strip(cli)];
    const same = a.length === b.length && a.every((x, i) => x === b[i]);
    if (!same) {
      failed++;
      a.forEach(
        (x, i) => x !== b[i] && console.log("  page", x, "\n  cli ", b[i]),
      );
    }
    console.log(
      `${same ? "same" : "DIFFERENT"}  ${basename(name)}: ${rows.map((r) => r.verdict).join(", ") || JSON.stringify(page.diagnostics)}  (${await evaluate('document.getElementById("status").textContent')})`,
    );
    if (shot && name === files[0][0])
      writeFileSync(
        shot,
        Buffer.from(
          (await send("Page.captureScreenshot", { format: "png" })).result.data,
          "base64",
        ),
      );
  }
  ws.close();
} finally {
  chrome.kill();
  server.kill();
  await new Promise((r) =>
    chrome.exitCode !== null ? r() : chrome.on("close", r),
  );
  try {
    rmSync(profile, {
      recursive: true,
      force: true,
      maxRetries: 5,
      retryDelay: 200,
    });
  } catch {}
}
process.exit(failed ? 1 : 0);
