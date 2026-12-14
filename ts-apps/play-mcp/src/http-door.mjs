// The HTTP door, shared by bin/http.mjs (a server of its own) and bin/stdio.mjs (the local bridge, in the same process as
// the stdio door, so both doors share one notebook store and one engine).
// Routes: GET /  (start or open a notebook)   GET /n/<code>  (the notebook page)   GET /static/<file>
//         POST /mcp  (MCP JSON-RPC)   POST /api/<tool>  (the page's own calls)   GET /healthz
// It binds 127.0.0.1 only. On a public host a TLS proxy (Caddy) sits in front and is the only thing on 443;
// X-Forwarded-For is trusted only because nothing but that proxy can reach this port.
import http from "node:http";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { CODE_RE } from "./rooms.mjs";

const pageDir = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../page",
);

/**
 * server: from createServer. standalone: optional path of a built notebook-standalone.html (the page that carries the
 * engine); without it /n/<code> serves the thin page, which asks the server to check and draw.
 */
export function startHttpDoor({
  server,
  port,
  publicUrl,
  standalone = null,
  log = () => {},
}) {
  publicUrl = (publicUrl || `http://127.0.0.1:${port}`).replace(/\/$/, "");
  const MAX_BODY = 1024 * 1024;
  const pub = new URL(publicUrl);
  const ownOrigins = new Set([
    pub.origin,
    `http://127.0.0.1:${port}`,
    `http://localhost:${port}`,
  ]);
  // DNS rebinding: a page on another site whose name is made to resolve to 127.0.0.1 reaches this port with ITS OWN name in
  // the Host header. So every request must name this server: the public host, or 127.0.0.1/localhost on this port.
  const ownHosts = new Set([
    pub.host.toLowerCase(),
    `127.0.0.1:${port}`,
    `localhost:${port}`,
  ]);
  // Only a server with a public, non-loopback address lets /mcp take a foreign Origin (Claude's connector calls it server to
  // server). A loopback server (the local bridge) refuses a foreign Origin on every route.
  const publicHost = !["127.0.0.1", "localhost", "[::1]"].includes(
    pub.hostname,
  );

  // Fixed-window rate limits per client address. Generous for one person polling once a second; tight on new notebooks.
  // `commons` counts calls that fetch from GitHub on the caller's behalf (open_from_commons, read_commons).
  // `draw` counts the calls that spend time of the drawing engine, which every notebook shares (the page's `processes`, one call
  // for the list and one per rule, and Claude's draw with kind "process"): 300 in 10 minutes, a call every 2 s, about what one
  // page drawing a 30-rule notebook uses (31 calls) a few times over. Decided by Claude 2026-12-15, pending Meng's review.
  const LIMITS = {
    any: [900, 60_000],
    new_notebook: [30, 3_600_000],
    commons: [300, 3_600_000],
    draw: [300, 600_000],
  };
  const windows = new Map();
  function allow(ip, kind) {
    const [max, ms] = LIMITS[kind];
    const key = kind + " " + ip;
    const now = Date.now();
    let w = windows.get(key);
    if (!w || now - w.start > ms) {
      w = { start: now, n: 0 };
      windows.set(key, w);
    }
    if (windows.size > 50_000) windows.clear();
    return ++w.n <= max;
  }

  const STATIC = {
    "notebook.js": "text/javascript; charset=utf-8",
    "notebook.css": "text/css; charset=utf-8",
  };
  // The standalone page carries its own CSP in a <meta> (script hashes, wasm); the header adds what a <meta> cannot say.
  const STANDALONE_HEADERS = {
    "content-type": "text/html; charset=utf-8",
    "content-security-policy": "frame-ancestors 'none'; base-uri 'none'",
    "x-content-type-options": "nosniff",
    "referrer-policy": "no-referrer",
    "cache-control": "no-cache",
  };
  const HTML_HEADERS = {
    "content-type": "text/html; charset=utf-8",
    "content-security-policy":
      "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    "x-content-type-options": "nosniff",
    "referrer-policy": "no-referrer",
    "cache-control": "no-store",
  };

  const httpServer = http.createServer((req, res) => {
    // X-Forwarded-For names the client only behind the public host's TLS proxy; on a loopback server (the bridge) any local
    // process could send it, so it is ignored there (it only picks a rate-limit bucket, never grants access).
    const ip =
      (publicHost &&
        req.socket.remoteAddress === "127.0.0.1" &&
        req.headers["x-forwarded-for"]?.split(",")[0].trim()) ||
      req.socket.remoteAddress;
    const json = (code, body, headers = {}) => {
      res.writeHead(code, {
        "content-type": "application/json",
        "cache-control": "no-store",
        ...headers,
      });
      res.end(body === undefined ? "" : JSON.stringify(body));
    };
    const file = (name, headers) => {
      res.writeHead(200, headers);
      res.end(fs.readFileSync(path.join(pageDir, name)));
    };
    const host = String(req.headers.host || "").toLowerCase();
    if (!ownHosts.has(host))
      return json(421, {
        error: "this server does not answer to that host name",
      });
    const url = new URL(req.url, publicUrl);
    if (!allow(ip, "any"))
      return json(
        429,
        { error: "too many requests; slow down" },
        { "retry-after": "60" },
      );

    if (req.method === "GET") {
      if (url.pathname === "/healthz") return json(200, { ok: true });
      if (url.pathname === "/")
        return server.multi
          ? file("index.html", HTML_HEADERS)
          : (res.writeHead(302, { location: "/n" }), res.end());
      const n = /^\/n\/([^/]+)$/.exec(url.pathname);
      const notebookPage = () =>
        standalone
          ? (res.writeHead(200, STANDALONE_HEADERS),
            res.end(fs.readFileSync(standalone)))
          : file("notebook.html", HTML_HEADERS);
      if (n)
        return CODE_RE.test(n[1]) || !server.multi
          ? notebookPage()
          : json(404, { error: "not a notebook code" });
      if (!server.multi && url.pathname === "/n") return notebookPage();
      const st = /^\/static\/([a-z.]+)$/.exec(url.pathname);
      if (st && STATIC[st[1]])
        return file(st[1], {
          "content-type": STATIC[st[1]],
          "x-content-type-options": "nosniff",
          "cache-control": "no-cache",
        });
      if (url.pathname === "/mcp")
        return json(
          405,
          {
            error:
              "POST only: this server is stateless and offers no SSE stream",
          },
          { allow: "POST" },
        );
      return json(404, { error: "not found" });
    }
    if (req.method !== "POST") return json(405, { error: "GET or POST only" });

    // A browser on another site must not drive the API (Claude's connector sends no Origin; the page sends its own).
    const origin = req.headers.origin;
    const api = /^\/api\/([a-z_]+)$/.exec(url.pathname);
    // The page's own API refuses other sites. On the public host /mcp does not: Claude's connector calls it server to server,
    // and what Origin (if any) it sends is not documented; it is logged instead, and the notebook code guards a notebook.
    // On a loopback server (the local bridge) /mcp refuses other sites too.
    if (origin && !ownOrigins.has(origin) && (api || !publicHost))
      return json(403, { error: "origin not allowed" });
    if (!api && url.pathname === "/mcp")
      log(
        `mcp ${req.headers["user-agent"] || "-"} origin=${origin || "-"} from ${ip}`,
      );
    if (url.pathname !== "/mcp" && !api)
      return json(404, { error: "the MCP endpoint is /mcp" });

    let size = 0;
    const chunks = [];
    req.on("data", (c) => {
      size += c.length;
      if (size > MAX_BODY) {
        json(413, { error: "body too large" });
        req.destroy();
      } else chunks.push(c);
    });
    req.on("end", async () => {
      if (res.writableEnded) return;
      let msg;
      try {
        msg = JSON.parse(Buffer.concat(chunks).toString("utf8") || "{}");
      } catch {
        return json(400, {
          jsonrpc: "2.0",
          id: null,
          error: { code: -32700, message: "parse error" },
        });
      }
      const call = msg?.method === "tools/call" ? msg?.params?.name : null;
      // open_from_commons with no notebook starts one, so it counts as a new notebook too.
      const isNew = api
        ? api[1] === "new_notebook"
        : call === "new_notebook" ||
          (call === "open_from_commons" && !msg?.params?.arguments?.notebook);
      if (isNew && !allow(ip, "new_notebook"))
        return json(429, {
          error: "too many new notebooks from here; try again within the hour",
        });
      if (
        (call === "open_from_commons" || call === "read_commons") &&
        !allow(ip, "commons")
      )
        return json(429, {
          error:
            "too many reads from commons from here; try again within the hour",
        });
      if (
        (api
          ? api[1] === "processes"
          : call === "draw" && msg?.params?.arguments?.kind === "process") &&
        !allow(ip, "draw")
      )
        return json(
          429,
          {
            error:
              "too many process-drawing requests from here; try again in a few minutes",
          },
          { "retry-after": "60" },
        );
      if (api) {
        const r = await server.handlePage(
          api[1],
          msg && typeof msg === "object" ? msg : {},
        );
        return json(r.status, r.body);
      }
      if (Array.isArray(msg))
        return json(400, {
          jsonrpc: "2.0",
          id: null,
          error: { code: -32600, message: "batches are not supported" },
        });
      const out = await server.handleRpc(msg, "http");
      if (out === null) {
        res.writeHead(202);
        return res.end();
      }
      json(200, out);
    });
  });
  httpServer.listening_ = false;
  httpServer.on("listening", () => {
    httpServer.listening_ = true;
  });
  httpServer.on("error", (e) =>
    log(
      `HTTP door NOT started on 127.0.0.1:${port}: ${e.code || e.message}${e.code === "EADDRINUSE" ? " (another process serves it; the notebook store is shared, so the page still works)" : ""}`,
    ),
  );
  httpServer.listen(port, "127.0.0.1", () =>
    log(
      `listening on 127.0.0.1:${port} (${server.multi ? "many notebooks" : "one notebook"}); public URL ${publicUrl}; page: ${standalone ? "standalone (engine in the page)" : "thin"}`,
    ),
  );
  return httpServer;
}
