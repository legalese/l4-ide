// The page's own L4 engine (standalone page only): check, #EVAL and logic maps with no server at all.
// The engine runs in a Worker; a call that takes longer than the limit terminates the worker, and the next call starts a fresh one.
// It also computes the same `view` the server's /api/view returns, so notebook.js need not care which one answered.
"use strict";
(function () {
  const $ = (id) => document.getElementById(id);
  if (!$("wasm-b64") || !$("engine-worker-src")) return;

  function b64ToBytes(b64) {
    const bin = atob(b64);
    const u = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
    return u;
  }

  // Cells to one file, and back (the same rules as src/notebook.mjs: stitch and locate).
  function stitch(cells) {
    const spans = [],
      parts = [];
    let line = 1;
    for (const c of cells) {
      const body = c.text.replace(/\s+$/, "");
      if (body === "") {
        spans.push({ id: c.id, firstLine: line, lastLine: line - 1 });
        continue;
      }
      const n = body.split("\n").length;
      spans.push({ id: c.id, firstLine: line, lastLine: line + n - 1 });
      parts.push(body);
      line += n + 1;
    }
    return { text: parts.length ? parts.join("\n\n") + "\n" : "", spans };
  }
  function where(spans, range) {
    if (!range || !range.start) return { cell: null, line: null };
    const l = range.start.line + 1;
    for (const s of spans)
      if (l >= s.firstLine && l <= s.lastLine)
        return {
          cell: s.id,
          line: l - s.firstLine + 1,
          column: range.start.character + 1,
        };
    return { cell: null, line: l };
  }

  function create({ timeoutMs = 20000 } = {}) {
    const workerSrc = $("engine-worker-src").textContent;
    const gz = b64ToBytes($("wasm-b64").textContent.trim());
    const version = $("wasm-b64").dataset.version || null;
    let w = null,
      ready = null,
      next = 1,
      loadMs = null;
    const pending = new Map();
    let queue = Promise.resolve();
    function start() {
      const url = URL.createObjectURL(
        new Blob([workerSrc], { type: "text/javascript" }),
      );
      w = new Worker(url); // classic: see engine-worker.template.js
      ready = new Promise((resolve, reject) => {
        w.onmessage = (ev) => {
          const m = ev.data;
          if ("ready" in m) {
            URL.revokeObjectURL(url);
            if (m.ready) {
              loadMs = m.ms;
              resolve(m);
            } else reject(new Error("the engine did not load: " + m.error));
            return;
          }
          const p = pending.get(m.id);
          if (!p) return;
          pending.delete(m.id);
          if ("error" in m) p.reject(new Error(m.error));
          else p.resolve(m.value);
        };
        w.onerror = (e) => {
          const err = new Error(e.message || "the engine stopped");
          reject(err);
          for (const p of pending.values()) p.reject(err);
          pending.clear();
        };
      });
      w.postMessage({ init: gz.slice() });
    }
    async function once(fn, args) {
      if (!w) start();
      await ready;
      const id = next++;
      let timer;
      try {
        return await Promise.race([
          new Promise((resolve, reject) => {
            pending.set(id, { resolve, reject });
            w.postMessage({ id, fn, args });
          }),
          new Promise((_, reject) => {
            timer = setTimeout(
              () =>
                reject(
                  Object.assign(
                    new Error(
                      `the engine did not finish within ${timeoutMs / 1000} s (a rule may call itself forever); it was restarted`,
                    ),
                    { timeout: true },
                  ),
                ),
              timeoutMs,
            );
          }),
        ]);
      } catch (e) {
        if (e.timeout) {
          w.terminate();
          w = null;
          pending.clear();
        }
        throw e;
      } finally {
        clearTimeout(timer);
      }
    }
    const call = (fn, args) => {
      const p = queue.then(() => once(fn, args));
      queue = p.catch(() => {});
      return p;
    };

    /** The same shape as the server's view: {version, clean, diagnostics, results, maps:[{function, cell, svg, error}]}. */
    async function view(cells, nbVersion) {
      const { text, spans } = stitch(cells);
      const uri = "file:///notebook.l4";
      const diags = JSON.parse(await call("l4_check", [text]));
      const diagnostics = diags.map((d) => ({
        ...where(spans, d.range),
        severity:
          d.severity === 1 ? "error" : d.severity === 2 ? "warning" : "info",
        message: d.message,
      }));
      const maps = [],
        results = [];
      if (!diags.some((d) => d.severity === 1)) {
        // A rule that never finishes is a problem, not a result: the engine was stopped, and the maps are still drawn.
        let ev = { results: [] };
        try {
          ev = JSON.parse(await call("l4_eval", [text]));
        } catch (e) {
          diagnostics.push({
            cell: null,
            line: null,
            severity: "error",
            message: e.message,
          });
        }
        for (const r of ev.results || [])
          results.push({
            ...where(spans, r.range),
            result: r.result,
            success: r.success,
          });
        const lenses = JSON.parse(await call("l4_code_lenses", [text, uri, 1]));
        for (const l of lenses.filter((x) => x.command.id === "l4.visualize")) {
          const name = l.command.arguments[1];
          const lad = JSON.parse(
            await call("l4_visualize_by_name", [text, uri, 1, name, false]),
          );
          let svg = null,
            error = null;
          if (lad.funDecl && window.L4Ladder) {
            try {
              svg = window.L4Ladder.render(lad.funDecl, { showCurrent: true });
            } catch (e) {
              error = String(e.message || e);
            }
          } else error = lad.error || "no map for this rule";
          // Drawn with the current on (every box unknown until the person tries a value), in the renderer's default look.
          // funDecl stays with the map so the page can redraw it with the person's what-if values (notebook.js).
          maps.push({
            function: name,
            cell: where(spans, {
              start: {
                line:
                  (l.range && l.range.startLineNumber
                    ? l.range.startLineNumber
                    : 1) - 1,
                character: 0,
              },
            }).cell,
            svg,
            error,
            funDecl: svg ? lad.funDecl : undefined,
          });
        }
      }
      return {
        version: nbVersion,
        clean: diagnostics.length === 0,
        diagnostics,
        results,
        maps,
        engine: version,
        local: true,
      };
    }
    return {
      call,
      view,
      get version() {
        return version;
      },
      get loadMs() {
        return loadMs;
      },
    };
  }
  window.L4PageEngine = { create, stitch };
})();
