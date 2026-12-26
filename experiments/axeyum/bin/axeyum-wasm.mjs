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
  const { module, script, ends } = workerData;
  const left = () => Math.max(1, ends - Date.now());
  initSync({ module });
  const answer = attempt(() => solve(script, left()));
  if (!answer.ok?.startsWith("unsat")) parentPort.postMessage({ answer });
  else {
    const proved = (note) => ({ ok: `${answer.ok}; note: ${note}\n` });
    // the certificate can take far longer than the proof
    parentPort.postMessage({ standing: proved(late()) });
    // a rejected certificate is a string; anything else is a trap, and the proof stands without one
    try {
      const note = certify(script, left());
      parentPort.postMessage({ answer: proved(note) });
    } catch (e) {
      const said = typeof e === "string" ? { error: e } : proved(late());
      parentPort.postMessage({ answer: said });
    }
  }
} else {
  const started = Date.now();
  const module = new WebAssembly.Module(
    readFileSync(new URL("../out/axeyum/l4_axeyum_bg.wasm", import.meta.url)),
  );
  if (process.argv.includes("--version")) {
    initSync({ module });
    console.log(`Axeyum ${revision()} (WebAssembly)`);
    process.exit(0);
  }
  const at = process.argv.indexOf("--timeout-ms");
  const limit = at > 0 ? Number(process.argv[at + 1]) : 86_400_000;
  const ends = started + limit;
  const script = readFileSync(0, "utf8");
  const unknown = "the solver said unknown: ";
  // Axeyum's own limit is one it looks at between steps, so a long step can run past it. It works
  // in a thread, and this one keeps the limit, as `hard_stop` does in driver/src/main.rs.
  const answer = await new Promise((done) => {
    const w = new Worker(new URL(import.meta.url), {
      workerData: { module, script, ends },
    });
    let standing;
    w.on("message", (m) => {
      if (m.answer) done(m.answer);
      else standing = m.standing;
    });
    w.on("error", (e) =>
      done(standing ?? { error: `Axeyum crashed: ${e.message}` }),
    );
    const overran = `${unknown}timeout: Axeyum was still at work past its limit, and was stopped`;
    const left = Math.max(0, ends - Date.now());
    setTimeout(() => standing && done(standing), left);
    setTimeout(() => done(standing ?? { error: overran }), left + limit / 20);
  });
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
