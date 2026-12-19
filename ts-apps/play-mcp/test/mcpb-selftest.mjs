// Self-test of the L4 Notebook .mcpb, offline from the desktop app: the launch config is computed by the MCPB
// reference code (getMcpConfigForManifest, as the app's own code would), then the bundle runs on a chosen Node, optionally
// inside a macOS sandbox that denies every outbound connection except to localhost (the network "off").
//   MCPB_CONFIG_JS=<@anthropic-ai/mcpb>/dist/shared/config.js [PLAY_MCP_TEST_TMP=<dir>] node test/mcpb-selftest.mjs <unpacked bundle dir> <node binary> <default|picked> [offline]
// HOME for the child is a scratch folder, so the default notebook folder never lands in the real ~/Documents.
// PLAY_MCP_LOCAL_PORT is overridden to a free port: a bridge already running on this machine may hold 18790.
import { spawn, execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import net from "node:net";
const { getMcpConfigForManifest } = await import(
  process.env.MCPB_CONFIG_JS || "@anthropic-ai/mcpb/dist/shared/config.js"
);

const [bundle, nodeBin, mode = "default", offline] = process.argv.slice(2);
const S = process.env.PLAY_MCP_TEST_TMP || (await import("node:os")).tmpdir();
const home = fs.mkdtempSync(path.join(S, "mcpb-home-"));
const picked = path.join(home, "Work", "my notebook");
const manifest = JSON.parse(
  fs.readFileSync(path.join(bundle, "manifest.json"), "utf8"),
);
const systemDirs = {
  HOME: home,
  DESKTOP: path.join(home, "Desktop"),
  DOCUMENTS: path.join(home, "Documents"),
  DOWNLOADS: path.join(home, "Downloads"),
};
const cfg = await getMcpConfigForManifest({
  manifest,
  extensionPath: bundle,
  systemDirs,
  userConfig: mode === "picked" ? { notebook_folder: picked } : {},
  pathSeparator: "/",
});
const port = await new Promise((r) => {
  const s = net.createServer().listen(0, "127.0.0.1", () => {
    const p = s.address().port;
    s.close(() => r(p));
  });
});
const env = {
  PATH: process.env.PATH,
  HOME: home,
  ...cfg.env,
  PLAY_MCP_LOCAL_PORT: String(port),
};
const profile = path.join(home, "no-network.sb");
fs.writeFileSync(
  profile,
  '(version 1)\n(allow default)\n(deny network-outbound (remote ip "*:*"))\n(allow network-outbound (remote ip "localhost:*"))\n',
);
const wrap = (cmd, args) =>
  offline
    ? ["/usr/bin/sandbox-exec", ["-f", profile, cmd, ...args]]
    : [cmd, args];
const out = [];
const say = (s) => {
  out.push(s);
  console.log(s);
};
say(
  `node ${execFileSync(nodeBin, ["--version"]).toString().trim()}; folder mode ${mode}; network ${offline ? "OFF (sandbox: outbound denied except localhost)" : "on"}`,
);
say(
  `launch: ${cfg.command} ${cfg.args.join(" ")} | PLAY_MCP_DIR as the app would pass it: ${cfg.env.PLAY_MCP_DIR}`,
);
if (offline) {
  // Prove the sandbox really is "network off" for this node, before trusting what the bridge says.
  const [c, a] = wrap(nodeBin, [
    "-e",
    "fetch('https://raw.githubusercontent.com/').then(()=>console.log('REACHED'),e=>console.log('BLOCKED '+(e.cause?.code||e.message)))",
  ]);
  say(
    `sandbox control, node fetch to GitHub: ${execFileSync(c, a, { env }).toString().trim()}`,
  );
}
const [cmd, args] = wrap(
  cfg.command === "node" ? nodeBin : cfg.command,
  cfg.args,
);
const child = spawn(cmd, args, { env, stdio: ["pipe", "pipe", "pipe"] });
let stderr = "";
child.stderr.on("data", (d) => {
  stderr += d;
});
let buf = "",
  id = 0;
const waiting = new Map();
child.stdout.on("data", (d) => {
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
  new Promise((resolve, reject) => {
    const i = ++id;
    const t = setTimeout(
      () =>
        reject(
          new Error(
            `${method}: no answer in 90 s; stderr: ${stderr.slice(-400)}`,
          ),
        ),
      90_000,
    );
    waiting.set(i, (m) => {
      clearTimeout(t);
      resolve(m);
    });
    child.stdin.write(
      JSON.stringify({ jsonrpc: "2.0", id: i, method, params }) + "\n",
    );
  });
const call = async (name, a = {}) => {
  const j = await rpc("tools/call", { name, arguments: a });
  return {
    ...(j.result.structuredContent ?? { text: j.result.content[0].text }),
    _isError: j.result.isError,
  };
};
let failed = 0;
const check = (ok, line) => {
  if (!ok) failed++;
  say(`${ok ? "ok  " : "FAIL"} ${line}`);
};
try {
  const init = await rpc("initialize", {
    protocolVersion: "2025-06-18",
    capabilities: {},
    clientInfo: { name: "mcpb-selftest" },
  });
  check(
    init.result?.serverInfo?.name === "l4-notebook",
    `initialize: ${init.result?.serverInfo?.name} ${init.result?.protocolVersion}; instructions "${init.result?.instructions?.slice(0, 40)}..."`,
  );
  const tools = (await rpc("tools/list", {})).result.tools.map((t) => t.name);
  check(
    tools.length === manifest.tools.length &&
      manifest.tools.every((t) => tools.includes(t.name)),
    `tools/list: ${tools.length} tools, the manifest lists ${manifest.tools.length}: ${tools.join(", ")}`,
  );
  const skills = (await rpc("skills/list", {})).result.skills;
  check(
    skills?.[0]?.uri === "skill://l4-notebook/SKILL.md",
    `skills/list: ${skills?.map((s) => s.uri).join(", ")}`,
  );
  const guide = await call("get_guide");
  check(
    guide.text?.includes("L4 Notebook"),
    `get_guide: ${guide.text?.length} chars`,
  );
  const wantDir =
    mode === "picked" ? picked : path.join(home, "Documents", "L4 Notebook");
  for (
    let i = 0;
    i < 50 && !fs.existsSync(path.join(wantDir, "notebook.json"));
    i++
  )
    await new Promise((r) => setTimeout(r, 100));
  let r = await call("read");
  check(
    r.file === path.join(wantDir, "notebook.l4"),
    `notebook folder: ${path.dirname(r.file)}${mode === "default" ? " (the default, expanded by launch.mjs)" : " (the picked folder)"}`,
  );
  for (let i = 0; i < 30 && !r.page; i++) {
    await new Promise((z) => setTimeout(z, 100));
    r = await call("read");
  }
  check(
    r.page === `http://127.0.0.1:${port}/n`,
    `read gives the page link: ${r.page}`,
  );
  const page = await fetch(`http://127.0.0.1:${port}/n`);
  const html = await page.text();
  check(
    page.status === 200 &&
      html.includes("<title>L4 Notebook</title>") &&
      html.length > 5_000_000,
    `GET /n: ${page.status}, ${(html.length / 1e6).toFixed(2)} MB, the page that carries the engine`,
  );
  const RULE =
    "DECLARE Applicant HAS\n    `age` IS A NUMBER\n\nGIVEN applicant IS AN Applicant\nGIVETH A BOOLEAN\nDECIDE applicant `may apply` IF applicant's `age` AT LEAST 18";
  const e = await call("edit", {
    base_version: r.version,
    ops: [
      { op: "replace", cell: "c1", text: RULE },
      {
        op: "insert",
        after: "c1",
        id: "tests",
        text: "#ASSERT (Applicant WITH `age` IS 20) `may apply`\n#ASSERT NOT (Applicant WITH `age` IS 10) `may apply`",
      },
    ],
  });
  check(e.ok === true, `edit: version ${e.version}`);
  const ck = await call("check");
  check(ck.clean === true, `check: clean ${ck.clean}, engine ${ck.engine}`);
  const run = await call("run");
  check(
    run.results?.length === 2 &&
      run.results.every((x) => x.result === "assertion satisfied"),
    `run: ${run.results?.map((x) => x.result).join("; ")}`,
  );
  const dr = await call("draw");
  check(
    dr.functions?.length === 1,
    `draw: functions ${JSON.stringify(dr.functions)}`,
  );
  const one = await call("draw", { function: dr.functions?.[0] });
  check(
    !!one.ladder?.funDecl,
    `draw ${dr.functions?.[0]}: the map's structure, ${JSON.stringify(one.ladder).length} chars`,
  );
  const svg = await call("draw", { function: dr.functions?.[0], svg: true });
  check(
    svg._isError === true,
    `draw with svg (page-only; the renderer is left out of the bundle): refused cleanly: ${String(svg.error).slice(0, 90)}`,
  );
  const oc = await call("open_from_commons", {
    base_version: e.version,
    path: "subjects/sg/protection-from-harassment-act-2014/encodings/ladders-sonnet-5.5/pha-s3.l4",
    ref: "commons-encode/sg-online-harms-ladders",
  });
  if (offline)
    check(
      oc._isError === true && /could not reach GitHub/.test(oc.error),
      `open_from_commons offline: fails cleanly: ${oc.error}`,
    );
  else
    check(
      oc._isError === false && oc.check?.errors === 0,
      `open_from_commons online: ${oc.added?.length} files, ${oc.check?.errors} errors`,
    );
  const rc = await call("read_commons", {
    path: "subjects/sg/protection-from-harassment-act-2014/subject.json",
  });
  if (offline)
    check(
      rc._isError === true && /could not reach GitHub/.test(rc.error),
      `read_commons offline: fails cleanly: ${rc.error}`,
    );
  else check(rc._isError === false, `read_commons online: ${rc.bytes} bytes`);
  const after = await call("read");
  check(
    after.version === (offline ? e.version : e.version + 1),
    `the notebook after: version ${after.version}, cells ${after.cells.map((c) => c.id).join(", ")}`,
  );
  check(
    fs.readFileSync(after.file, "utf8").includes("`may apply`"),
    `notebook.l4 on disk holds the rule`,
  );
} catch (err) {
  failed++;
  say(`FAIL ${err.message}`);
}
child.kill();
await new Promise((r) => child.on("exit", r));
fs.rmSync(home, { recursive: true, force: true });
say(
  `${failed ? "FAILED " + failed : "ALL PASSED"}${
    stderr.includes("launcher")
      ? " | launcher said: " +
        stderr
          .split("\n")
          .find((l) => l.includes("launcher"))
          .slice(0, 160)
      : ""
  }`,
);
process.exit(failed ? 1 : 0);
