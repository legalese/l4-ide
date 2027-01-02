// Both front doors, as real child processes, on ONE notebook directory: what the desktop app would do if Chat and an
// artifact page each got their own server process. Nothing here needs Claude.
//   PLAY_MCP_TEST_TMP    where to make the throwaway notebook directory (removed at the end)
//   PLAY_MCP_ENGINE_DIR  optional; without it the engine tests are SKIPPED, and say so
import test from "node:test";
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const tmpRoot = process.env.PLAY_MCP_TEST_TMP || os.tmpdir();
const engineDir = process.env.PLAY_MCP_ENGINE_DIR;
const dir = fs.mkdtempSync(path.join(tmpRoot, "play-mcp-"));
const port = 18000 + Math.floor(Math.random() * 2000);
const env = {
  ...process.env,
  PLAY_MCP_DIR: dir,
  PLAY_MCP_PORT: String(port),
  PLAY_MCP_PUBLIC_URL: "https://notebook.example",
};
if (engineDir) env.PLAY_MCP_ENGINE_DIR = engineDir;

function stdioClient(extraEnv = {}) {
  const p = spawn(process.execPath, [path.join(root, "bin/stdio.mjs")], {
    env: { ...env, ...extraEnv },
    stdio: ["pipe", "pipe", "pipe"],
  });
  let buf = "",
    nextId = 1;
  const waiting = new Map();
  let stderr = "";
  p.stderr.on("data", (d) => {
    stderr += d;
  });
  p.stdout.on("data", (d) => {
    buf += d;
    let nl;
    while ((nl = buf.indexOf("\n")) >= 0) {
      const m = JSON.parse(buf.slice(0, nl));
      buf = buf.slice(nl + 1);
      waiting.get(m.id)?.(m);
      waiting.delete(m.id);
    }
  });
  const rpc = (method, params) =>
    new Promise((resolve) => {
      const id = nextId++;
      waiting.set(id, resolve);
      p.stdin.write(
        JSON.stringify({ jsonrpc: "2.0", id, method, params }) + "\n",
      );
    });
  const note = (method) =>
    p.stdin.write(JSON.stringify({ jsonrpc: "2.0", method }) + "\n");
  return { rpc, note, close: () => p.kill(), stderr: () => stderr, proc: p };
}
async function httpRpc(method, params) {
  const r = await fetch(`http://127.0.0.1:${port}/mcp`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method, params }),
  });
  return r.json();
}
const call = async (rpc, name, args = {}) => {
  const res = await rpc("tools/call", { name, arguments: args });
  assert.ok(res.result, `tools/call ${name} answered: ${JSON.stringify(res)}`);
  return { ...res.result.structuredContent, _isError: res.result.isError };
};

let A, httpProc;
test.before(async () => {
  A = stdioClient();
  httpProc = spawn(process.execPath, [path.join(root, "bin/http.mjs")], {
    env,
    stdio: ["ignore", "ignore", "pipe"],
  });
  await new Promise((resolve, reject) => {
    const t = setTimeout(
      () => reject(new Error("http door did not start")),
      10000,
    );
    httpProc.stderr.on("data", (d) => {
      if (String(d).includes("listening")) {
        clearTimeout(t);
        resolve();
      }
    });
  });
});
test.after(() => {
  A?.close();
  httpProc?.kill();
  fs.rmSync(dir, { recursive: true, force: true });
});

test("both doors initialize, negotiate the protocol, and list the same tools", async () => {
  const a = await A.rpc("initialize", {
    protocolVersion: "2025-06-18",
    clientInfo: { name: "harness" },
    capabilities: {},
  });
  assert.equal(a.result.protocolVersion, "2025-06-18");
  const odd = await httpRpc("initialize", {
    protocolVersion: "1999-01-01",
    clientInfo: { name: "harness" },
  });
  assert.equal(odd.result.protocolVersion, "2026-07-28");
  A.note("notifications/initialized"); // must get NO reply; a reply here would be read as the answer to the next request
  const la = await A.rpc("tools/list", {});
  const lb = await httpRpc("tools/list", {});
  assert.deepEqual(
    la.result.tools.map((t) => t.name),
    lb.result.tools.map((t) => t.name),
  );
  assert.ok(la.result.tools.length <= 11, "a handful of tools, not hundreds");
});

test("an edit through one door is read through the other", async () => {
  const r0 = await call(A.rpc, "read");
  const e = await call(httpRpc, "edit", {
    base_version: r0.version,
    ops: [{ op: "replace", cell: "c1", text: "from http" }],
    actor: "page",
  });
  assert.equal(e.ok, true);
  const r1 = await call(A.rpc, "read", { since_version: r0.version });
  assert.equal(r1.cells[0].text, "from http");
  assert.equal(r1.recent.at(-1).actor, "page");
  const same = await call(A.rpc, "read", { since_version: r1.version });
  assert.deepEqual(same, {
    unchanged: true,
    version: r1.version,
    _isError: false,
  });
  assert.equal(
    fs.readFileSync(path.join(dir, "notebook.l4"), "utf8"),
    "from http\n",
  );
});

test("a stale same-cell edit from the other door is refused and changes nothing", async () => {
  const r = await call(A.rpc, "read");
  await call(httpRpc, "edit", {
    base_version: r.version,
    ops: [{ op: "replace", cell: "c1", text: "person typed this" }],
    actor: "page",
  });
  const late = await call(A.rpc, "edit", {
    base_version: r.version,
    ops: [{ op: "replace", cell: "c1", text: "claude wrote this" }],
  });
  assert.equal(late._isError, true);
  assert.equal(late.conflict, true);
  assert.equal(late.current.cells[0].text, "person typed this");
  assert.equal(
    (await call(httpRpc, "read")).cells[0].text,
    "person typed this",
  );
});

test("80 concurrent edits, 40 per door, each to its own new cell: none lost, versions dense", async () => {
  const r = await call(A.rpc, "read");
  const jobs = [];
  for (let i = 0; i < 40; i++) {
    jobs.push(
      call(A.rpc, "edit", {
        base_version: r.version,
        ops: [{ op: "insert", after: "c1", id: `s${i}`, text: `stdio ${i}` }],
      }),
    );
    jobs.push(
      call(httpRpc, "edit", {
        base_version: r.version,
        ops: [{ op: "insert", after: "c1", id: `h${i}`, text: `http ${i}` }],
        actor: "page",
      }),
    );
  }
  const results = await Promise.all(jobs);
  const bad = results.filter((x) => !x.ok);
  assert.equal(bad.length, 0, `refused: ${JSON.stringify(bad.slice(0, 2))}`);
  const versions = results.map((x) => x.version).sort((a, b) => a - b);
  assert.deepEqual(
    versions,
    Array.from({ length: 80 }, (_, i) => r.version + 1 + i),
    "every accepted batch got its own version",
  );
  const after = await call(A.rpc, "read");
  assert.equal(after.cells.length, r.cells.length + 80);
  assert.equal(
    fs.existsSync(path.join(dir, ".lock")),
    false,
    "the lock was released",
  );
});

test("80 concurrent edits to ONE cell from a single base: exactly one wins, the rest conflict", async () => {
  const r = await call(A.rpc, "read");
  const jobs = [];
  for (let i = 0; i < 40; i++) {
    jobs.push(
      call(A.rpc, "edit", {
        base_version: r.version,
        ops: [{ op: "replace", cell: "c1", text: `s${i}` }],
      }),
    );
    jobs.push(
      call(httpRpc, "edit", {
        base_version: r.version,
        ops: [{ op: "replace", cell: "c1", text: `h${i}` }],
        actor: "page",
      }),
    );
  }
  const results = await Promise.all(jobs);
  const wins = results.filter((x) => x.ok);
  assert.equal(wins.length, 1, `winners: ${wins.length}`);
  assert.equal(results.filter((x) => x.conflict).length, 79);
});

test("public host: the page API refuses a foreign Origin, /mcp accepts it; a foreign Host is refused everywhere", async () => {
  const foreignApi = await fetch(`http://127.0.0.1:${port}/api/read`, {
    method: "POST",
    headers: {
      origin: "https://evil.example",
      "content-type": "application/json",
    },
    body: "{}",
  });
  assert.equal(foreignApi.status, 403);
  const foreignMcp = await fetch(`http://127.0.0.1:${port}/mcp`, {
    method: "POST",
    headers: {
      origin: "https://claude.ai",
      "content-type": "application/json",
    },
    body: JSON.stringify({ jsonrpc: "2.0", id: 9, method: "ping" }),
  });
  assert.equal(foreignMcp.status, 200);
  assert.equal((await fetch(`http://127.0.0.1:${port}/mcp`)).status, 405);
  assert.equal(
    (
      await fetch(`http://127.0.0.1:${port}/elsewhere`, {
        method: "POST",
        body: "{}",
      })
    ).status,
    404,
  );
  const http = await import("node:http");
  const status = (hostHeader, pathName, method = "GET") =>
    new Promise((resolve, reject) => {
      const rq = http.request(
        {
          host: "127.0.0.1",
          port,
          path: pathName,
          method,
          headers: { host: hostHeader, "content-type": "application/json" },
        },
        (res) => {
          res.resume();
          resolve(res.statusCode);
        },
      );
      rq.on("error", reject);
      rq.end(
        method === "POST"
          ? JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" })
          : undefined,
      );
    });
  assert.equal(await status("evil.example", "/healthz"), 421);
  assert.equal(await status(`evil.example:${port}`, "/mcp", "POST"), 421);
  assert.equal(await status("notebook.example", "/healthz"), 200);
  assert.equal(await status(`localhost:${port}`, "/healthz"), 200);
});

test("every result says resultType complete; lists carry cache fields", async () => {
  const l = await A.rpc("tools/list", {});
  assert.equal(l.result.resultType, "complete");
  assert.equal(l.result.cacheScope, "public");
  const sk = await httpRpc("skills/list", {});
  assert.equal(sk.result.resultType, "complete");
  assert.equal(sk.result.skills[0].uri, "skill://l4-notebook/SKILL.md");
});

test("probe_limits is not offered unless PLAY_MCP_PROBE_LIMITS=1, and a call to it is refused", async () => {
  const names = (await A.rpc("tools/list", {})).result.tools.map((t) => t.name);
  assert.ok(!names.includes("probe_limits"), names.join(", "));
  assert.ok(
    !(await httpRpc("tools/list", {})).result.tools.some(
      (t) => t.name === "probe_limits",
    ),
    "nor on the http door",
  );
  const r = await A.rpc("tools/call", {
    name: "probe_limits",
    arguments: { bytes: 10, seconds: 0 },
  });
  assert.equal(r.result.isError, true);
  assert.match(JSON.stringify(r.result), /unknown tool/);
});

test("with PLAY_MCP_PROBE_LIMITS=1, probe_limits returns exactly the bytes asked for, as text only (not doubled in structuredContent)", async () => {
  const P = stdioClient({ PLAY_MCP_PROBE_LIMITS: "1" });
  try {
    await P.rpc("initialize", {
      protocolVersion: "2025-06-18",
      capabilities: {},
      clientInfo: { name: "probe" },
    });
    assert.ok(
      (await P.rpc("tools/list", {})).result.tools.some(
        (t) => t.name === "probe_limits",
      ),
    );
    for (const n of [0, 10, 100_000]) {
      const r = await P.rpc("tools/call", {
        name: "probe_limits",
        arguments: { bytes: n, seconds: 0 },
      });
      assert.equal(r.result.content[0].text.length, n);
      assert.equal(r.result.structuredContent, undefined);
    }
  } finally {
    P.close();
  }
});

test(
  "engine: check, run and draw on a two-cell notebook, with diagnostics mapped back to the cell",
  { skip: engineDir ? false : "SKIPPED: PLAY_MCP_ENGINE_DIR is not set" },
  async () => {
    let r = await call(A.rpc, "read");
    const keep = r.cells
      .map((c) => c.id)
      .filter((id) => id !== "c1")
      .map((id) => ({ op: "delete", cell: id }));
    const define =
      "GIVEN age IS A NUMBER\n      `is a resident` IS A BOOLEAN\nGIVETH A BOOLEAN\n`may vote` age `is a resident` MEANS\n    age >= 18 AND `is a resident`";
    let e = await call(A.rpc, "edit", {
      base_version: r.version,
      ops: [
        ...keep,
        { op: "replace", cell: "c1", text: define },
        {
          op: "insert",
          after: "c1",
          id: "tests",
          text: "#EVAL `may vote` 20 TRUE\n#EVAL `may vote` 17 TRUE",
        },
      ],
    });
    assert.equal(e.ok, true, JSON.stringify(e));
    const c = await call(A.rpc, "check");
    assert.equal(c.clean, true, JSON.stringify(c.diagnostics));
    const run = await call(A.rpc, "run");
    assert.deepEqual(
      run.results.map((x) => [x.cell, x.line, x.result]),
      [
        ["tests", 1, "TRUE"],
        ["tests", 2, "FALSE"],
      ],
    );
    const list = await call(A.rpc, "draw");
    assert.deepEqual(list.functions, ["`may vote`"]);
    const d = await call(httpRpc, "draw", { function: "may vote" });
    assert.equal(d.ladder.funDecl.body.$type, "And");
    // Break the second cell; the diagnostic must name that cell and its line, not a line of the stitched file.
    r = await call(A.rpc, "read");
    e = await call(A.rpc, "edit", {
      base_version: r.version,
      ops: [
        {
          op: "edit",
          cell: "tests",
          old_text: "17 TRUE",
          new_text: "17 maybe",
        },
      ],
    });
    const bad = await call(A.rpc, "check");
    assert.equal(bad.clean, false);
    assert.equal(bad.diagnostics[0].cell, "tests");
    assert.equal(bad.diagnostics[0].line, 2);
  },
);
