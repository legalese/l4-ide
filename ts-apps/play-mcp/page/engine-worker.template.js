// The L4 engine inside a Web Worker of the page, so a rule that never finishes can be stopped by terminating the worker.
// Built into the standalone page by deploy/build-standalone.mjs, which puts the engine's JS glue where the marker is.
// The loader mirrors src/engine.mjs (Node) and ts-apps/jl4-web/src/lib/wasm/wasm-bridge.ts (the same WASI stubs).
// It is a CLASSIC worker: a page opened from disk has an opaque origin, and Chrome would not start a module worker from it
// (measured 2026-12-02: the worker failed with an empty error event). The glue is an ES module that uses a top-level await
// (to pick its own setImmediate), so it is wrapped in an async function here, with its default export turned into a return.
"use strict";
const __gluePromise = (async () => {
  /* @@GLUE@@ */
})();

let X = null;
async function init(gz) {
  const buf = await new Response(
    new Blob([gz]).stream().pipeThrough(new DecompressionStream("gzip")),
  ).arrayBuffer();
  const mod = await WebAssembly.compile(buf);
  const exportsProxy = {};
  const __glue = await __gluePromise;
  const imports = __glue(exportsProxy);
  const mem = () => new DataView(exportsProxy.memory.buffer);
  const wasi = {
    clock_time_get: (_c, _p, out) => {
      mem().setBigUint64(out, BigInt(Date.now()) * 1000000n, true);
      return 0;
    },
    fd_write: (_fd, iovs, n, nw) => {
      const v = mem();
      let t = 0;
      for (let i = 0; i < n; i++) t += v.getUint32(iovs + i * 8 + 4, true);
      v.setUint32(nw, t, true);
      return 0;
    },
    fd_read: () => 0,
    fd_close: () => 0,
    fd_seek: () => 0,
    fd_fdstat_get: () => 0,
    fd_fdstat_set_flags: () => 0,
    fd_filestat_get: () => 0,
    fd_filestat_set_size: () => 0,
    fd_prestat_get: () => 8,
    fd_prestat_dir_name: () => 8,
    path_create_directory: () => 63,
    path_filestat_get: () => 63,
    path_open: () => 63,
    poll_oneoff: () => 0,
    proc_exit: () => 0,
    args_sizes_get: (a, b) => {
      const v = mem();
      v.setUint32(a, 0, true);
      v.setUint32(b, 0, true);
      return 0;
    },
    args_get: () => 0,
    environ_sizes_get: (a, b) => {
      const v = mem();
      v.setUint32(a, 0, true);
      v.setUint32(b, 0, true);
      return 0;
    },
    environ_get: () => 0,
  };
  const inst = await WebAssembly.instantiate(mod, {
    wasi_snapshot_preview1: wasi,
    ghc_wasm_jsffi: imports,
  });
  Object.assign(exportsProxy, inst.exports);
  inst.exports._initialize();
  X = inst.exports;
}

self.onmessage = async (ev) => {
  const m = ev.data;
  if (m.init) {
    const t0 = performance.now();
    try {
      await init(m.init);
      self.postMessage({ ready: true, ms: Math.round(performance.now() - t0) });
    } catch (e) {
      self.postMessage({ ready: false, error: String((e && e.message) || e) });
    }
    return;
  }
  try {
    if (!X) throw new Error("the engine is not ready");
    if (!/^l4_/.test(m.fn) || typeof X[m.fn] !== "function")
      throw new Error("no engine function " + m.fn);
    self.postMessage({ id: m.id, value: await X[m.fn](...m.args) });
  } catch (e) {
    self.postMessage({ id: m.id, error: String((e && e.message) || e) });
  }
};
