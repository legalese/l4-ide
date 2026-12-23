#!/usr/bin/env node
// `l4 prove` with nothing native: L4's WebAssembly module and Axeyum's, in one Node process
// (Axeyum in a child, so that the time limit can stop it). The same engine as the page's.
//   l4-prove-wasm.mjs [--json] [--timeout SECONDS] FILE
// AXEYUM_EXE names another program to ask instead (the native build, say), as it does for `l4 prove`.
import { readFileSync } from "node:fs";
import { execFileSync, spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { loadL4, prove } from "../web/l4.mjs";

const args = process.argv.slice(2);
const flag = (n) =>
  args.includes(n) && args.splice(args.indexOf(n), 1).length > 0;
const json = flag("--json");
const t = args.indexOf("--timeout");
const seconds = t >= 0 ? Number(args.splice(t, 2)[1]) : 10;
const file = args[0];
if (args.length !== 1 || !(Number.isInteger(seconds) && seconds >= 1)) {
  console.error(
    "usage: l4-prove-wasm.mjs [--json] [--timeout SECONDS] FILE, with a whole number of seconds",
  );
  process.exit(1);
}
let source;
try {
  source = readFileSync(file, "utf8");
} catch (e) {
  console.error(`cannot read ${file}: ${e.message}`);
  process.exit(1);
}
const axeyum =
  process.env.AXEYUM_EXE ||
  fileURLToPath(new URL("./axeyum-wasm.mjs", import.meta.url));

const ask = (script, secs) =>
  new Promise((resolve) => {
    // a little less than the limit that is kept here, so that Axeyum can say it ran out
    const p = spawn(axeyum, ["-", "--timeout-ms", String(secs * 900)]);
    let out = "";
    let err = "";
    const timer = setTimeout(
      () => (p.kill("SIGKILL"), resolve({ error: `timeout after ${secs}s` })),
      secs * 1000,
    );
    p.stdout.on("data", (d) => (out += d));
    p.stderr.on("data", (d) => (err += d));
    p.on("error", (e) => resolve({ error: `the solver failed: ${e}` }));
    p.on("close", (code, signal) => {
      clearTimeout(timer);
      // a solver that died has not answered, whatever it printed; Axeyum's own command
      // exits 3 after `unsat`, and its driver 2 or 3 having printed nothing
      if (signal || code > 3)
        resolve({
          error: `the solver ${signal ? `was killed by ${signal}` : `exited with status ${code}`}${out ? " after printing part of an answer" : ""}${err ? `: ${err.trim().slice(0, 200)}` : ""}`,
        });
      else if (out.startsWith("unknown"))
        resolve({ error: `the solver said unknown: ${err.trim()}` });
      else
        resolve(
          out
            ? { ok: out }
            : { error: err.trim() || `Axeyum exited with status ${code}` },
        );
    });
    p.stdin.on("error", () => {});
    p.stdin.end(script);
  });

const l4 = await loadL4(
  await WebAssembly.compile(
    readFileSync(new URL("../out/l4/jl4-core.wasm", import.meta.url)),
  ),
  (await import("../out/l4/jl4-core.mjs")).default,
  (s) => process.stderr.write(s),
);
const r = await prove(l4, {
  source,
  file,
  solver: "axeyum",
  ask,
  seconds,
  version: execFileSync(axeyum, ["--version"], { encoding: "utf8" }).split(
    "\n",
  )[0],
});
if (!r.success) {
  for (const d of r.diagnostics) console.error(d.message ?? JSON.stringify(d));
  process.exit(1);
}
if (json) r.lines.forEach((line) => console.log(line));
else process.stdout.write(r.report);
const has = (...vs) => r.rows.some((x) => vs.includes(x.verdict));
process.exit(
  has("encoding defect")
    ? 4
    : has("refuted") || r.rows.some((x) => x.fails)
      ? 2
      : has("unknown")
        ? 3
        : 0,
);
