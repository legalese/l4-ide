// Engine for the Play-MCP spike: the real jl4-core.wasm, loaded under Node.
// The loader is adapted from ts-apps/jl4-web/src/lib/wasm/wasm-bridge.ts (the same WASI stubs and FFI glue),
// via the in-browser spike's Node copy; nothing here reads or writes outside the directory it is given.
// The directory must hold jl4-core.mjs and jl4-core.wasm of ONE build (the glue and the module must match).
import fs from "node:fs";
import { pathToFileURL } from "node:url";
import { Worker } from "node:worker_threads";

/**
 * The engine behind a worker thread. call(fn, args) resolves with the engine's string answer, or rejects:
 * after timeoutMs the worker is TERMINATED (which stops a loop inside the wasm) and a fresh one is started for the next call.
 * Calls are serialised: the engine is single-threaded, and a queue makes the timeout per call, not per queue.
 * Options for another thing that must not run on the main thread (the Graphviz renderer, stategraph.mjs): `worker`, the URL of a
 * worker that speaks the same messages as engine-worker.mjs; `label`, what to call it in a message; `timeoutMessage(fn, seconds)`.
 */
export function createEngine(
  dir,
  {
    timeoutMs = 20_000,
    log = () => {},
    worker: workerUrl = new URL("./engine-worker.mjs", import.meta.url),
    label = "the L4 engine",
    versionFiles = ["wasm-version.txt"],
    timeoutMessage = (fn, s) =>
      `the L4 engine did not finish ${fn} within ${s} s (a rule may call itself forever); it was stopped and restarted`,
  } = {},
) {
  let worker = null,
    info = null,
    nextId = 1;
  let queue = Promise.resolve();
  const start = () => {
    const w = new Worker(workerUrl, { workerData: { dir, versionFiles } });
    const pending = new Map();
    const readyP = new Promise((resolve, reject) => {
      w.on("message", (m) => {
        if (m.log) return log(m.log);
        if ("ready" in m)
          return m.ready
            ? resolve(m)
            : reject(
                Object.assign(new Error(`${label} did not load: ${m.error}`), {
                  loadFailure: true,
                }),
              );
        const p = pending.get(m.id);
        if (!p) return;
        pending.delete(m.id);
        if ("error" in m) p.reject(new Error(m.error));
        else p.resolve(m.value);
      });
      w.on("error", (e) => {
        reject(e);
        for (const p of pending.values()) p.reject(e);
        pending.clear();
      });
      w.on("exit", () => {
        for (const p of pending.values())
          p.reject(new Error(`${label} stopped`));
        pending.clear();
      });
    });
    worker = { w, pending, readyP };
    readyP.then(
      (m) => {
        info = { version: m.version, loadMs: m.loadMs };
      },
      () => {
        worker = null;
        w.terminate(); // a worker that failed to load would otherwise stay up, and keep the process from ending
      },
    );
    return worker;
  };
  const once = async (fn, args) => {
    const W = worker ?? start();
    await W.readyP;
    const id = nextId++;
    let timer;
    try {
      return await Promise.race([
        new Promise((resolve, reject) => {
          W.pending.set(id, { resolve, reject });
          W.w.postMessage({ id, fn, args });
        }),
        new Promise((_, reject) => {
          timer = setTimeout(
            () =>
              reject(
                Object.assign(
                  new Error(timeoutMessage(fn, Math.round(timeoutMs / 1000))),
                  { timeout: true },
                ),
              ),
            timeoutMs,
          );
        }),
      ]);
    } catch (e) {
      if (e.timeout) {
        log(`engine timeout in ${fn}; terminating worker`);
        worker = null;
        await W.w.terminate();
      }
      throw e;
    } finally {
      clearTimeout(timer);
    }
  };
  return {
    call(fn, args) {
      const p = queue.then(() => once(fn, args));
      queue = p.catch(() => {});
      return p;
    },
    get version() {
      return info?.version ?? null;
    },
    async close() {
      if (worker) await worker.w.terminate();
      worker = null;
    },
  };
}

export async function loadEngine(
  dir,
  log = () => {},
  { versionFiles = ["wasm-version.txt"] } = {},
) {
  const t0 = performance.now();
  const jsModule = await import(pathToFileURL(`${dir}/jl4-core.mjs`).href);
  const wasmModule = await WebAssembly.compile(
    fs.readFileSync(`${dir}/jl4-core.wasm`),
  );
  const exportsProxy = {};
  const imports = jsModule.default(exportsProxy);
  const mem = () => new DataView(exportsProxy.memory.buffer);
  const wasi = {
    clock_time_get: (_c, _p, out) => {
      mem().setBigUint64(out, BigInt(Date.now()) * 1000000n, true);
      return 0;
    },
    fd_write: (fd, iovs, n, nw) => {
      const v = mem();
      let tot = 0;
      for (let i = 0; i < n; i++) {
        const p = v.getUint32(iovs + i * 8, true),
          l = v.getUint32(iovs + i * 8 + 4, true);
        if (fd === 2)
          log(
            "[stderr] " +
              new TextDecoder().decode(
                new Uint8Array(exportsProxy.memory.buffer, p, l),
              ),
          );
        tot += l;
      }
      v.setUint32(nw, tot, true);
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
    proc_exit: (c) => log("proc_exit " + c),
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
  const instance = await WebAssembly.instantiate(wasmModule, {
    wasi_snapshot_preview1: wasi,
    ghc_wasm_jsffi: imports,
  });
  Object.assign(exportsProxy, instance.exports);
  instance.exports._initialize();
  // The release publishes the version string as wasm-version.txt; the CI artifact of a pull request or a push to unstable
  // carries the same string as version.txt (jl4-wasm/README.md, "Getting a Build from CI"). Neither file is required. Only the
  // drawing engine, which is taken from such an artifact, is told to look for version.txt (createServer): the main engine reads
  // wasm-version.txt alone, as it always has, so a directory of it with only version.txt still reports no version.
  let version = null;
  for (const name of versionFiles) {
    try {
      version = fs.readFileSync(`${dir}/${name}`, "utf8").trim();
      break;
    } catch {
      /* optional file */
    }
  }
  return {
    x: instance.exports,
    version,
    loadMs: Math.round(performance.now() - t0),
  };
}
