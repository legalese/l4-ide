// Graphviz in a worker thread, so that laying out a big graph cannot freeze the server's event loop, and so that a layout that
// never finishes can be stopped by terminating the thread (createEngine in engine.mjs does that, with its time limit).
// It speaks the messages engine-worker.mjs speaks: {ready}, then {id, fn, args} in and {id, value} or {id, error} out; the one
// function is "render", DOT in, an inline <svg> out.
import { parentPort, workerData } from "node:worker_threads";
import path from "node:path";
import { pathToFileURL } from "node:url";

const t0 = performance.now();
const ready = import(
  pathToFileURL(path.join(workerData.dir, "dist/viz.js")).href
).then(async (m) => ({
  viz: await m.instance(),
  graphvizVersion: m.graphvizVersion,
}));
ready.then(
  (r) =>
    parentPort.postMessage({
      ready: true,
      version: r.graphvizVersion,
      loadMs: Math.round(performance.now() - t0),
    }),
  (e) =>
    parentPort.postMessage({
      ready: false,
      error: String((e && e.message) || e),
    }),
);

/** Everything before the `<svg` start tag: XML declaration, DOCTYPE, comments. */
const stripPrologue = (svg) => {
  const at = svg.indexOf("<svg");
  return at < 0 ? svg : svg.slice(at);
};
/** Graphviz's first drawing element is a white polygon covering the canvas: remove exactly that one element. */
const stripBackground = (svg) =>
  svg.replace(
    /<polygon fill="white" stroke="(?:none|transparent)" points="[^"]*"\/>\n?/,
    "",
  );

parentPort.on("message", async ({ id, fn, args }) => {
  try {
    if (fn !== "render") throw new Error(`no renderer function ${fn}`);
    const { viz } = await ready;
    const r = viz.render(args[0], { format: "svg", engine: "dot" });
    if (r.status !== "success")
      throw new Error(
        `Graphviz could not render the state graph: ${r.errors
          .filter((e) => e.level !== "warning")
          .map((e) => e.message.trim())
          .join("; ")}`,
      );
    parentPort.postMessage({
      id,
      value: stripBackground(stripPrologue(r.output)),
    });
  } catch (e) {
    parentPort.postMessage({ id, error: String((e && e.message) || e) });
  }
});
