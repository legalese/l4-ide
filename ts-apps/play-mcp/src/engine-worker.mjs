// Runs the L4 engine in a worker thread, so a rule that never finishes (it passes check, then l4_eval loops)
// can be stopped by terminating the worker instead of hanging the server.
import { parentPort, workerData } from "node:worker_threads";
import { loadEngine } from "./engine.mjs";

const ready = loadEngine(
  workerData.dir,
  (s) => parentPort.postMessage({ log: s }),
  { versionFiles: workerData.versionFiles },
);
ready.then(
  (E) =>
    parentPort.postMessage({
      ready: true,
      version: E.version,
      loadMs: E.loadMs,
    }),
  (e) =>
    parentPort.postMessage({
      ready: false,
      error: String((e && e.message) || e),
    }),
);

parentPort.on("message", async ({ id, fn, args }) => {
  try {
    const E = await ready;
    if (typeof E.x[fn] !== "function" || !fn.startsWith("l4_"))
      throw new Error(`no engine function ${fn}`);
    parentPort.postMessage({ id, value: await E.x[fn](...args) });
  } catch (e) {
    parentPort.postMessage({ id, error: String((e && e.message) || e) });
  }
});
