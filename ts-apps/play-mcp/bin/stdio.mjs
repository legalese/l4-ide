#!/usr/bin/env node
// stdio front door: newline-delimited JSON-RPC on stdin/stdout, as Claude's desktop app speaks to a local MCP server.
// stdout carries protocol messages ONLY; every diagnostic goes to stderr (the app keeps it in its MCP log).
//   PLAY_MCP_DIR         the notebook's directory (required)
//   PLAY_MCP_ENGINE_DIR  a directory holding jl4-core.mjs and jl4-core.wasm of one build (required for check, run, draw)
//   PLAY_MCP_RENDERER_DIR the ladder renderer (for draw's SVG)
//   PLAY_MCP_DRAW_ENGINE_DIR  optional: a second, unstable engine that draws process graphs (draw kind "process")
//   PLAY_MCP_STATEGRAPH_DIR   optional: a copy of @viz-js/viz that turns their DOT into SVG
//   PLAY_MCP_LOCAL_PORT  optional: ALSO serve the notebook page on http://127.0.0.1:<port>/n (the local bridge), in this process
//   PLAY_MCP_STANDALONE  optional: the built notebook-standalone.html to serve there (the page that carries the engine)
//   PLAY_MCP_COMMONS     "off" to offer no tools that read legalese/commons (open_from_commons, read_commons)
import { createServer, fileCallLog } from "../src/tools.mjs";
import { openStore } from "../src/store.mjs";
import { startHttpDoor } from "../src/http-door.mjs";

const dir = process.env.PLAY_MCP_DIR;
if (!dir) {
  process.stderr.write("PLAY_MCP_DIR is not set\n");
  process.exit(2);
}
const store = openStore(dir);
const log = (s) => process.stderr.write(`[l4-notebook ${process.pid}] ${s}\n`);
const localPort = Number(process.env.PLAY_MCP_LOCAL_PORT) || null;
let door = null;
// The link is given to Claude only once the door is really listening (the desktop app's rules for this are undocumented).
const pageUrl = () =>
  door && door.listening_ ? `http://127.0.0.1:${localPort}/n` : null;
const server = createServer({
  store,
  pageUrl,
  engineDir: process.env.PLAY_MCP_ENGINE_DIR,
  rendererDir: process.env.PLAY_MCP_RENDERER_DIR,
  drawEngineDir: process.env.PLAY_MCP_DRAW_ENGINE_DIR,
  stategraphDir: process.env.PLAY_MCP_STATEGRAPH_DIR,
  log,
  callLog: fileCallLog(dir),
  commons: process.env.PLAY_MCP_COMMONS === "off" ? false : {},
});
if (localPort)
  door = startHttpDoor({
    server,
    port: localPort,
    publicUrl: `http://127.0.0.1:${localPort}`,
    standalone: process.env.PLAY_MCP_STANDALONE || null,
    log,
  });
log(
  `started; notebook ${dir}; engine ${process.env.PLAY_MCP_ENGINE_DIR || "(none)"}`,
);

let buf = "";
let chain = Promise.resolve(); // answer in arrival order
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => {
  buf += chunk;
  let nl;
  while ((nl = buf.indexOf("\n")) >= 0) {
    const line = buf.slice(0, nl).trim();
    buf = buf.slice(nl + 1);
    if (!line) continue;
    let msg;
    try {
      msg = JSON.parse(line);
    } catch {
      process.stdout.write(
        JSON.stringify({
          jsonrpc: "2.0",
          id: null,
          error: { code: -32700, message: "parse error" },
        }) + "\n",
      );
      continue;
    }
    chain = chain.then(async () => {
      const res = await server.handleRpc(msg, "stdio");
      if (res) process.stdout.write(JSON.stringify(res) + "\n");
    });
  }
});
process.stdin.on("end", () => {
  chain.then(() => process.exit(0));
});
