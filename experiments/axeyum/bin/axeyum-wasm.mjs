#!/usr/bin/env node
// Axeyum's WebAssembly build as a Unix filter: SMT-LIB on standard input, answers on
// standard output, the reason for an `unknown` on standard error.
//   AXEYUM_EXE=.../axeyum-wasm.mjs l4 prove --solver axeyum FILE
import { readFileSync } from "node:fs";
import {
  isMainThread,
  parentPort,
  Worker,
  workerData,
} from "node:worker_threads";
import {
  certify,
  initSync,
  late,
  revision,
  solve,
} from "../out/axeyum/l4_axeyum.js";

const attempt = (f) => {
  try {
    return { ok: f() };
  } catch (e) {
    return { error: typeof e === "string" ? e : `Axeyum crashed: ${e}` };
  }
};
if (!isMainThread) {
  const { module, script, ms } = workerData;
  initSync({ module });
  // a rejected certificate is a string; anything else is a trap, and the proof stands without one
  try {
    parentPort.postMessage({ ok: certify(script, ms) });
  } catch (e) {
    parentPort.postMessage(
      typeof e === "string" ? { error: e } : { ok: late() },
    );
  }
} else {
  const started = performance.now();
  const module = new WebAssembly.Module(
    readFileSync(new URL("../out/axeyum/l4_axeyum_bg.wasm", import.meta.url)),
  );
  initSync({ module });
  if (process.argv.includes("--version")) {
    console.log(`Axeyum ${revision()} (WebAssembly)`);
    process.exit(0);
  }
  const at = process.argv.indexOf("--timeout-ms");
  const limit = at > 0 ? Number(process.argv[at + 1]) : 86_400_000;
  const left = () => Math.max(1, limit - (performance.now() - started));
  const script = readFileSync(0, "utf8");
  let answer = attempt(() => solve(script, left()));
  if (answer.ok?.startsWith("unsat")) {
    // the certificate can take far longer than the proof, and only a thread can be left behind
    const note = await new Promise((done) => {
      setTimeout(() => done({ ok: late() }), left());
      const w = new Worker(new URL(import.meta.url), {
        workerData: { module, script, ms: left() },
      });
      w.on("message", done);
      w.on("error", () => done({ ok: late() }));
    });
    answer = note.error ? note : { ok: `${answer.ok}; note: ${note.ok}\n` };
  }
  const unknown = "the solver said unknown: ";
  if (answer.ok) process.stdout.write(answer.ok);
  else if (answer.error.startsWith(unknown)) {
    console.log("unknown");
    console.error(answer.error.slice(unknown.length));
  } else {
    console.error(answer.error);
    process.exitCode = 3;
  }
  // (exits once what is written has gone, and does not wait for the thread)
  process.stdout.write("", () => process.exit());
}
