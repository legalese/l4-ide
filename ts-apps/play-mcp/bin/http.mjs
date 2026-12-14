#!/usr/bin/env node
// HTTP front door: stateless Streamable-HTTP MCP at /mcp (POST in, JSON out), and the notebook page for the person.
//   One notebook:  PLAY_MCP_DIR=<dir>
//   Many:          PLAY_MCP_ROOMS_DIR=<dir> PLAY_MCP_PUBLIC_URL=https://<host>   (codes are capabilities; see rooms.mjs)
//   Both:          PLAY_MCP_ENGINE_DIR, PLAY_MCP_RENDERER_DIR, PLAY_MCP_PORT (default 8765),
//                  PLAY_MCP_DRAW_ENGINE_DIR (a second, unstable engine that draws process graphs) and PLAY_MCP_STATEGRAPH_DIR
//                  (a copy of @viz-js/viz that turns their DOT into SVG); without the first there is no Processes block,
//                  PLAY_MCP_STANDALONE=<built notebook-standalone.html> to serve the page that carries the engine
//                  PLAY_MCP_COMMONS=off to offer no tools that read legalese/commons (open_from_commons, read_commons)
// It binds 127.0.0.1 only. On a public host a TLS proxy (Caddy) sits in front and is the only thing on 443;
// X-Forwarded-For is trusted only because nothing but that proxy can reach this port.
//
// Routes: GET /  (start or open a notebook)   GET /n/<code>  (the notebook page)   GET /static/<file>
//         POST /mcp  (MCP JSON-RPC)   POST /api/<tool>  (the page's own calls)   GET /healthz
import { createServer, fileCallLog } from "../src/tools.mjs";
import { openStore } from "../src/store.mjs";
import { openRooms } from "../src/rooms.mjs";
import { startHttpDoor } from "../src/http-door.mjs";

const roomsDir = process.env.PLAY_MCP_ROOMS_DIR,
  oneDir = process.env.PLAY_MCP_DIR;
if (!roomsDir === !oneDir) {
  console.error(
    "set exactly one of PLAY_MCP_ROOMS_DIR (many notebooks) or PLAY_MCP_DIR (one)",
  );
  process.exit(2);
}
const port = Number(process.env.PLAY_MCP_PORT || 8765);
const publicUrl = (
  process.env.PLAY_MCP_PUBLIC_URL || `http://127.0.0.1:${port}`
).replace(/\/$/, "");
const logDir = roomsDir || oneDir;
const log = (s) => console.error(`[l4-notebook-http ${process.pid}] ${s}`);
const server = createServer({
  ...(roomsDir ? { rooms: openRooms(roomsDir) } : { store: openStore(oneDir) }),
  publicUrl,
  engineDir: process.env.PLAY_MCP_ENGINE_DIR,
  rendererDir: process.env.PLAY_MCP_RENDERER_DIR,
  drawEngineDir: process.env.PLAY_MCP_DRAW_ENGINE_DIR,
  stategraphDir: process.env.PLAY_MCP_STATEGRAPH_DIR,
  log,
  callLog: fileCallLog(logDir),
  commons: process.env.PLAY_MCP_COMMONS === "off" ? false : {},
});
startHttpDoor({
  server,
  port,
  publicUrl,
  standalone: process.env.PLAY_MCP_STANDALONE || null,
  log,
});
