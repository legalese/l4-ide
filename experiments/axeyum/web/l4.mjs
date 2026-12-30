// Load the L4 WebAssembly module, in a browser or in Node.
// glue is the default export of jl4-core.mjs, the file GHC's post-link.mjs writes.

function wasi(memory, onStderr) {
  const view = () => new DataView(memory().buffer);
  const zero = (...at) => (at.forEach((p) => view().setUint32(p, 0, true)), 0);
  const ENOSYS = 52;
  const EBADF = 8;
  const own = {
    clock_time_get: (_id, _precision, out) => {
      const ns = BigInt(
        Math.round((performance.timeOrigin + performance.now()) * 1e6),
      );
      return view().setBigUint64(out, ns, true), 0;
    },
    clock_res_get: (_id, out) => (view().setBigUint64(out, 1000n, true), 0),
    random_get: (p, n) => (
      crypto.getRandomValues(new Uint8Array(memory().buffer, p, n)), 0
    ),
    fd_write: (fd, iovs, count, written) => {
      let n = 0;
      for (let i = 0; i < count; i++) {
        const p = view().getUint32(iovs + 8 * i, true);
        const len = view().getUint32(iovs + 8 * i + 4, true);
        if (fd === 2)
          onStderr(
            new TextDecoder().decode(
              new Uint8Array(memory().buffer, p, len).slice(),
            ),
          );
        n += len;
      }
      return view().setUint32(written, n, true), 0;
    },
    args_sizes_get: zero,
    environ_sizes_get: zero,
    args_get: () => 0,
    environ_get: () => 0,
    fd_prestat_get: () => EBADF,
    fd_prestat_dir_name: () => EBADF,
    fd_close: () => 0,
    fd_fdstat_get: () => 0,
    fd_fdstat_set_flags: () => 0,
    fd_seek: () => 0,
    poll_oneoff: () => 0,
    sched_yield: () => 0,
    proc_exit: (code) => {
      throw new Error(`the L4 module exited with status ${code}`);
    },
  };
  // anything else L4 imports from WASI is a file operation, and there are no files
  return new Proxy(own, {
    get: (o, k) => o[k] ?? (() => ENOSYS),
    has: () => true,
  });
}

/** @returns the module's exports: l4_prove, l4_check, l4_eval and the rest */
export async function loadL4(module, glue, onStderr = (t) => console.error(t)) {
  const exports = {};
  const names = WebAssembly.Module.imports(module);
  const stubs = wasi(() => exports.memory, onStderr);
  const { exports: real } = await WebAssembly.instantiate(module, {
    wasi_snapshot_preview1: Object.fromEntries(
      names
        .filter((i) => i.module === "wasi_snapshot_preview1")
        .map((i) => [i.name, stubs[i.name]]),
    ),
    ghc_wasm_jsffi: glue(exports),
  });
  Object.assign(exports, real);
  exports._initialize();
  return exports;
}

/**
 * Decide every #ASSERT of an L4 source.
 * ask(script, seconds) resolves to {ok: what the solver printed} or {error: why it gave no answer},
 * and has to keep the time limit itself: L4 waits until it settles.
 * @returns {success, rows, lines, report}, or {success: false, diagnostics}. rows are the records of
 * `l4 prove --json`, in which a whole number too large for a JavaScript number is a BigInt; lines are
 * the same records as that command prints them.
 */
export async function prove(
  l4,
  { source, file, solver, version, ask, seconds = 10 },
) {
  return parseExactly(
    await l4.l4_prove(source, file, solver, version, ask, seconds),
  );
}

// JSON.parse rounds a whole number past 2^53, and a rounded counterexample may be no
// counterexample at all, so such a number is read again from its own text.
export const parseExactly = (text) =>
  JSON.parse(text, (_key, v, context) => {
    if (typeof v !== "number" || Number.isSafeInteger(v)) return v;
    if (!/^-?\d+$/.test(context?.source ?? ""))
      throw new Error(
        "this browser cannot read a large number exactly; a newer one can",
      );
    return BigInt(context.source);
  });
