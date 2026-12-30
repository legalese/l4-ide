#!/usr/bin/env node
// Serve this folder on the loopback address only: serve.mjs [PORT]
import { createServer } from "node:http";
import { createReadStream, statSync } from "node:fs";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
const root = fileURLToPath(new URL("..", import.meta.url));
const types = {
  ".html": "text/html; charset=utf-8",
  ".mjs": "text/javascript",
  ".js": "text/javascript",
  ".wasm": "application/wasm",
};
const port = Number(process.argv[2] ?? 8791);
createServer((q, s) => {
  try {
    // (a malformed address throws here, and is not found)
    const path = normalize(
      decodeURIComponent(new URL(q.url, "http://x").pathname),
    ).replace(/\/$/, "/index.html");
    const ok = /^\/(web|out)\//.test(path) && types[extname(path)];
    if (!ok || !statSync(join(root, path)).isFile()) throw 0;
    s.writeHead(200, {
      "content-type": types[extname(path)],
      "cache-control": "no-store",
    });
    createReadStream(join(root, path)).pipe(s);
  } catch {
    s.writeHead(q.url === "/" ? 302 : 404, { location: "/web/" }).end();
  }
}).listen(port, "127.0.0.1", () =>
  console.log(`http://127.0.0.1:${port}/web/`),
);
