// open_from_commons and read_commons against a FAKE legalese/commons (no network): the import-closure stitch, the layout
// of cells, the size caps, the refusals, and both server modes.
//   PLAY_MCP_TEST_TMP    where to make throwaway notebook directories (removed at the end)
//   PLAY_MCP_ENGINE_DIR  optional; without it the check and run assertions are SKIPPED, and say so
// The same tools against the real repository: test/commons-net.e2e.mjs.
import test from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  checkPath,
  importsOf,
  licenceSummary,
  placeOf,
  createCommons,
  layout,
  LIMITS,
  MARK,
} from "../src/commons.mjs";
import { createServer } from "../src/tools.mjs";
import { openStore } from "../src/store.mjs";
import { openRooms } from "../src/rooms.mjs";

const tmpRoot = fs.mkdtempSync(
  path.join(process.env.PLAY_MCP_TEST_TMP || os.tmpdir(), "play-mcp-commons-"),
);
const engineDir = process.env.PLAY_MCP_ENGINE_DIR;
test.after(() => fs.rmSync(tmpRoot, { recursive: true, force: true }));

const A = "a".repeat(40),
  B = "b".repeat(40),
  C = "c".repeat(40),
  D = "d".repeat(40);
const S = "subjects/zz/test-act-2026",
  E1 = `${S}/encodings/enc1`;
const files = {
  [`${S}/subject.json`]: JSON.stringify({
    display_name: "Test Act 2026",
    status: "draft",
  }),
  [`${S}/SOURCE-LICENSE.md`]:
    "# Source license\n\n- **Copyright owner**: nobody.\n- **License**: open, [CC BY 4.0](https://example.org/by),\n  with a wrapped line.\n- **Retrieved**: never\n\n## Required attribution\n\n> Reproduced\n> with thanks.\n\n## Other\n",
  [`${E1}/encoding.json`]: JSON.stringify({
    id: "enc1",
    target: "main",
    status: "draft",
    modules: ["defs.l4", "rule.l4"],
    tests: ["rule-tests.l4"],
  }),
  [`${E1}/defs.l4`]:
    "IMPORT prelude\n\nDECLARE Applicant HAS\n    `age` IS A NUMBER\n",
  [`${E1}/rule.l4`]:
    "IMPORT `defs`   -- the nouns\nIMPORT daydate\n\nGIVEN applicant IS AN Applicant\nGIVETH A BOOLEAN\nDECIDE applicant `may apply` IF applicant's `age` AT LEAST 18\n",
  [`${E1}/rule-tests.l4`]:
    "IMPORT rule\r\nIMPORT prelude\r\n\r\n#ASSERT (Applicant WITH `age` IS 20) `may apply`\r\n#ASSERT NOT (Applicant WITH `age` IS 10) `may apply`\r\n",
  [`${E1}/broken.l4`]: "IMPORT nowhere\n",
  [`${E1}/big.l4`]: "-- " + "x".repeat(LIMITS.fileBytes),
  [`${E1}/NOTES.md`]: "# Notes\n\nHow enc1 reads the law.\n",
  [`${E1}/HUGE.md`]: "y".repeat(LIMITS.readBytes + 1),
  [`${S}/encodings/enc2/only.l4`]:
    "GIVEN n IS A NUMBER\nGIVETH A NUMBER\n`twice` MEANS n TIMES 2\n",
  [`${S}/encodings/enc2/encoding.json`]: JSON.stringify({
    id: "enc2",
    target: "unstable",
    status: "draft",
  }),
};
for (let i = 0; i <= LIMITS.files; i++)
  files[`${E1}/chain${i}.l4`] =
    i < LIMITS.files ? `IMPORT chain${i + 1}\n` : "-- end\n";
for (let i = 0; i < 3; i++)
  files[`${E1}/tot${i}.l4`] =
    (i === 0 ? "IMPORT tot1\nIMPORT tot2\n" : "") +
    "-- " +
    "z".repeat(200 * 1024);
const repo = {
  [A]: files,
  [B]: { [`${E1}/defs.l4`]: "-- on the branch\n" },
  [C]: files,
};
const pkt = (s) => (s.length + 4).toString(16).padStart(4, "0") + s;
const refsBody =
  pkt("# service=git-upload-pack\n") +
  "0000" +
  pkt(`${A} HEAD\0multi_ack side-band\n`) +
  pkt(`${A} refs/heads/main\n`) +
  pkt(`${B} refs/heads/feature/x\n`) +
  pkt(`${D} refs/tags/v1\n`) +
  pkt(`${C} refs/tags/v1^{}\n`) +
  "0000";

function fakeFetch() {
  const calls = [];
  const respond = (status, text = "") => ({
    status,
    ok: status >= 200 && status < 300,
    headers: {
      get: (k) =>
        k === "content-length" ? String(Buffer.byteLength(text)) : null,
    },
    text: async () => text,
  });
  const fn = async (url) => {
    calls.push(url);
    if (
      url ===
      "https://github.com/legalese/commons.git/info/refs?service=git-upload-pack"
    )
      return respond(200, refsBody);
    const m =
      /^https:\/\/raw\.githubusercontent\.com\/legalese\/commons\/([0-9a-f]+)\/(.+)$/.exec(
        url,
      );
    const t = m && repo[m[1]]?.[m[2]];
    return t === undefined || t === null
      ? respond(404, "404: Not Found")
      : respond(200, t);
  };
  return { fn, calls };
}
const fixedNow = () => new Date("2026-12-03T04:00:00Z");

test("checkPath accepts repository paths and refuses anything else", () => {
  assert.equal(checkPath(`${E1}/rule.l4`), `${E1}/rule.l4`);
  for (const bad of [
    "",
    "/etc/passwd",
    "../x",
    "a//b",
    "a/./b",
    "a b",
    "subjects/x\n",
    "a/..",
    "https://evil.example/x",
    42,
  ])
    assert.throws(() => checkPath(bad), /path/, JSON.stringify(bad));
});

test("importsOf reads bare and backticked names, with a trailing comment or CRLF; an indented IMPORT is not one", () => {
  assert.deepEqual(
    importsOf(
      "IMPORT prelude\nIMPORT `a b`   -- note\r\nIMPORT c\r\n  IMPORT d\n-- IMPORT e\n",
    ),
    ["prelude", "a b", "c"],
  );
});

test("placeOf finds the subject before /encodings/, a nested jurisdiction included, and the encoding folder if there is one", () => {
  assert.deepEqual(
    placeOf(
      "subjects/au/wa/transfer-of-land-act-1893/encodings/naive-2026-10/tla.l4",
    ),
    {
      subjectDir: "subjects/au/wa/transfer-of-land-act-1893",
      encoding: "naive-2026-10",
      encodingDir:
        "subjects/au/wa/transfer-of-land-act-1893/encodings/naive-2026-10",
    },
  );
  assert.deepEqual(
    placeOf("subjects/nz/telecommunications-act-2001/encodings/tel-goal.l4"),
    {
      subjectDir: "subjects/nz/telecommunications-act-2001",
      encoding: null,
      encodingDir: null,
    },
  );
  assert.equal(placeOf("specs/x.l4"), null);
});

test("licenceSummary takes the licence line (with its wrapped lines) and the required attribution, as plain text", () => {
  assert.deepEqual(licenceSummary(files[`${S}/SOURCE-LICENSE.md`]), {
    licence:
      "License: open, CC BY 4.0 (https://example.org/by), with a wrapped line.",
    attribution: "Required attribution: Reproduced with thanks.",
  });
  // the shapes surveyed in commons: Israel (Copyright and Attribution bullets), Canada (Terms; a paragraph under the notice heading), NZ (Copyright owner)
  assert.deepEqual(
    licenceSummary(
      "# Source license\n\n- **Copyright**: none. No copyright\n  in statutes.\n- **Attribution**: none required.\n",
    ),
    {
      licence: "Copyright: none. No copyright in statutes.",
      attribution: "Attribution: none required.",
    },
  );
  assert.deepEqual(
    licenceSummary(
      "# Source license\n\n- **Terms**: anyone may reproduce.\n\n## Required notice and attribution\n\nSay it is not\nthe official version.\n\nMore.\n",
    ),
    {
      licence: "Terms: anyone may reproduce.",
      attribution: "Required attribution: Say it is not the official version.",
    },
  );
  assert.deepEqual(licenceSummary("- **Copyright owner**: none.\n"), {
    licence: "Copyright owner: none.",
    attribution: null,
  });
  assert.equal(licenceSummary("# nothing here\n"), null);
});

test("refs: main and a branch with a slash resolve to their tips; a tag to its commit; a hex id is taken as a commit", async () => {
  const c = createCommons({ fetchFn: fakeFetch().fn, now: fixedNow });
  assert.deepEqual(await c.resolveRef(), {
    commit: A,
    ref: "main",
    label: "the tip of branch main on 2026-12-03",
  });
  assert.equal((await c.resolveRef("feature/x")).commit, B);
  assert.deepEqual(await c.resolveRef("v1"), {
    commit: C,
    ref: "v1",
    label: "tag v1",
  });
  assert.deepEqual(await c.resolveRef("abc1234"), {
    commit: "abc1234",
    ref: "abc1234",
    label: null,
  });
  await assert.rejects(c.resolveRef("nope"), /no branch or tag "nope"/);
  for (const bad of ["a..b/../c", "../x", "a b", "x//y"])
    await assert.rejects(c.resolveRef(bad), /ref must be/, bad);
});

test("gather: the file and its sibling imports, each after what it imports; libraries noted, not fetched; papers read", async () => {
  const f = fakeFetch();
  const c = createCommons({ fetchFn: f.fn, now: fixedNow });
  const g = await c.gather(`${E1}/rule-tests.l4`);
  assert.deepEqual(
    g.files.map((x) => x.path.split("/").pop()),
    ["defs.l4", "rule.l4", "rule-tests.l4"],
  );
  assert.deepEqual(g.libraries, ["prelude", "daydate"]);
  assert.equal(
    f.calls.some((u) => /prelude|daydate/.test(u)),
    false,
    "a library is never fetched",
  );
  assert.deepEqual(g.subject, {
    path: S,
    name: "Test Act 2026",
    status: "draft",
  });
  assert.deepEqual(g.encoding, {
    path: E1,
    name: "enc1",
    target: "main",
    status: "draft",
  });
  assert.equal(g.licencePath, `${S}/SOURCE-LICENSE.md`);
  const n = f.calls.length;
  await c.gather(`${E1}/rule-tests.l4`);
  assert.equal(
    f.calls.length,
    n,
    "a second gather at the same commit fetches nothing (files and the branch list are cached)",
  );
  const onBranch = await c.gather(`${E1}/defs.l4`, "feature/x");
  assert.equal(onBranch.commit, B);
  assert.equal(onBranch.files[0].text, "-- on the branch\n");
});

test("gather refuses, loudly, a missing file or import, a non-L4 file, and anything over the caps", async () => {
  const c = createCommons({ fetchFn: fakeFetch().fn });
  await assert.rejects(
    c.gather(`${E1}/broken.l4`),
    /broken\.l4 imports nowhere, which is not in its folder.*nothing was opened/,
  );
  await assert.rejects(
    c.gather(`${E1}/absent.l4`),
    /there is no file .*absent\.l4 in legalese\/commons at main/,
  );
  await assert.rejects(
    c.gather(`${E1}/NOTES.md`),
    /not an \.l4 file.*read_commons/,
  );
  await assert.rejects(
    c.gather(`${E1}/big.l4`),
    new RegExp(`over the ${LIMITS.fileBytes}-byte limit for one file`),
  );
  await assert.rejects(
    c.gather(`${E1}/chain0.l4`),
    new RegExp(`more than ${LIMITS.files} files`),
  );
  await assert.rejects(
    c.gather(`${E1}/tot0.l4`),
    new RegExp(`more than ${LIMITS.totalBytes} bytes`),
  );
});

test("layout: a first cell naming source, status and licence with the libraries; one cell per file; line n kept; marker last", async () => {
  const g = await createCommons({
    fetchFn: fakeFetch().fn,
    now: fixedNow,
  }).gather(`${E1}/rule-tests.l4`);
  const { header, cells, already } = layout(g, []);
  assert.equal(header.id, "commons");
  assert.deepEqual(already, []);
  for (const want of [
    A,
    "the tip of branch main on 2026-12-03",
    "Test Act 2026 (subjects/zz/test-act-2026)",
    "status draft: it makes no claim to say what the law says",
    "enc1, written for L4 main, status draft",
    "rule-tests.l4 and the 2 files it imports",
    'states its terms: "License: open, CC BY 4.0 (https://example.org/by), with a wrapped line."',
    "Required attribution: Reproduced with thanks.",
  ])
    assert.ok(
      header.text.replace(/\n--\s+/g, " ").includes(want),
      `header lacks ${want}:\n${header.text}`,
    );
  assert.ok(
    header.text.endsWith("\n\nIMPORT prelude\nIMPORT daydate"),
    header.text,
  );
  assert.ok(
    header.text
      .split("\n")
      .every((l) => l === "" || l.startsWith("--") || l.startsWith("IMPORT ")),
  );
  assert.deepEqual(
    cells.map((x) => x.id),
    ["defs", "rule", "rule-tests"],
  );
  const rule = cells[1].text.split("\n"),
    src = files[`${E1}/rule.l4`].trimEnd().split("\n");
  assert.equal(rule[0], "-- IMPORT `defs`  (its text is cell defs, above)");
  assert.equal(
    rule[1],
    "-- IMPORT daydate  (in cell commons, the first of these cells)",
  );
  assert.deepEqual(
    rule.slice(2, src.length),
    src.slice(2),
    "every other line is the file's own, at the same line number",
  );
  assert.deepEqual(rule.slice(src.length), [
    "",
    `${MARK}${E1}/rule.l4 at ${A}`,
  ]);
  assert.equal(
    cells[2].text.split("\n")[0],
    "-- IMPORT rule  (its text is cell rule, above)",
  );
});

test("layout: a file already in the notebook is not added again, and its importers point at its cell; ids never collide", async () => {
  const c = createCommons({ fetchFn: fakeFetch().fn });
  const first = layout(await c.gather(`${E1}/rule.l4`), [
    { id: "defs", text: "the person's own cell, also called defs" },
  ]);
  assert.deepEqual(
    first.cells.map((x) => x.id),
    ["defs-2", "rule"],
  );
  const nb = [{ id: "defs", text: "mine" }, first.header, ...first.cells];
  const second = layout(await c.gather(`${E1}/rule-tests.l4`), nb);
  assert.equal(second.header.id, "commons-2");
  assert.deepEqual(
    second.cells.map((x) => x.id),
    ["rule-tests"],
  );
  assert.deepEqual(second.already, [
    { path: `${E1}/defs.l4`, cell: "defs-2", commit: A },
    { path: `${E1}/rule.l4`, cell: "rule", commit: A },
  ]);
  assert.equal(
    second.cells[0].text.split("\n")[0],
    "-- IMPORT rule  (its text is cell rule, above)",
  );
  assert.ok(
    second.header.text
      .replace(/\n--\s+/g, " ")
      .includes(
        "rule-tests.l4, in the cell below (defs.l4, rule.l4 already in this notebook)",
      ),
    second.header.text,
  );
  assert.equal(
    layout(await c.gather(`${E1}/rule.l4`), nb).header,
    null,
    "nothing new: no cells at all",
  );
  // The same files at another commit (tag v1): the notebook's copies are kept, and the commit they came from is said.
  const atTag = layout(await c.gather(`${E1}/rule-tests.l4`, "v1"), nb);
  assert.deepEqual(
    atTag.already.map((x) => x.commit),
    [A, A],
  );
  assert.ok(
    atTag.header.text
      .replace(/\n--\s+/g, " ")
      .includes(
        `(defs.l4 from commit ${A.slice(0, 12)}, rule.l4 from commit ${A.slice(0, 12)} already in this notebook)`,
      ),
    atTag.header.text,
  );
});

test("layout warns in the first cell when the encoding was written for unstable", async () => {
  const { header } = layout(
    await createCommons({ fetchFn: fakeFetch().fn }).gather(
      `${S}/encodings/enc2/only.l4`,
    ),
    [],
  );
  assert.ok(
    header.text
      .replace(/\n--\s+/g, " ")
      .includes(
        "written for L4 unstable; this notebook's checker reads L4 main",
      ),
    header.text,
  );
});

// ---- the tools, in both modes --------------------------------------------------------------------------------------
const rpcOf =
  (server) =>
  async (name, args = {}) => {
    const res = await server.handleRpc(
      {
        jsonrpc: "2.0",
        id: 1,
        method: "tools/call",
        params: { name, arguments: args },
      },
      "test",
    );
    return {
      ...(res.result.structuredContent ?? { text: res.result.content[0].text }),
      _isError: res.result.isError,
    };
  };
const toolNamed = async (server, name) =>
  (
    await server.handleRpc(
      { jsonrpc: "2.0", id: 1, method: "tools/list" },
      "test",
    )
  ).result.tools.find((t) => t.name === name);

test("many notebooks: open_from_commons with no notebook starts one holding the encoding, checked; then adds to it", async (t) => {
  const f = fakeFetch();
  const server = createServer({
    rooms: openRooms(path.join(tmpRoot, "rooms")),
    publicUrl: "https://notebook.example",
    engineDir,
    commons: { fetchFn: f.fn, now: fixedNow },
    skillDirs: [],
  });
  t.after(() => server.close());
  const call = rpcOf(server);
  assert.deepEqual(
    (await toolNamed(server, "open_from_commons")).inputSchema.required,
    ["path"],
  );
  assert.deepEqual(
    (await toolNamed(server, "read_commons")).inputSchema.required,
    ["path"],
  );

  const o = await call("open_from_commons", { path: `${E1}/rule.l4` });
  assert.equal(o._isError, false, JSON.stringify(o));
  assert.match(o.notebook, /^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/);
  assert.equal(o.link, `https://notebook.example/n/${o.notebook}`);
  assert.equal(o.version, 1);
  assert.equal(o.commit, A);
  assert.equal(o.header_cell, "commons");
  assert.deepEqual(
    o.added.map((x) => x.cell),
    ["defs", "rule"],
  );
  assert.match(
    o.tell_the_person,
    new RegExp(
      `^Open ${o.link.replaceAll(".", "\\.")} .*rule\\.l4 and the 1 file it imports from the enc1 encoding of the Test Act 2026 \\(status draft\\)`,
    ),
  );
  assert.match(
    o.tell_the_person,
    /The notebook is on a test server and is deleted 30 days after the last change, so do not put anything confidential in it\.$/,
    "the 30-day notice, as new_notebook gives it",
  );
  const r = await call("read", { notebook: o.notebook });
  assert.deepEqual(
    r.cells.map((x) => x.id),
    ["commons", "defs", "rule"],
    "the empty first cell is gone",
  );
  if (engineDir)
    assert.deepEqual(
      [o.check.clean, o.check.errors],
      [true, 0],
      JSON.stringify(o.check),
    );
  else
    t.diagnostic(
      "SKIPPED the check assertions: PLAY_MCP_ENGINE_DIR is not set",
    );

  const noBase = await call("open_from_commons", {
    notebook: o.notebook,
    path: `${E1}/rule-tests.l4`,
  });
  assert.equal(noBase._isError, true);
  assert.match(noBase.error, /base_version is required/);
  const before = f.calls.length;
  const badCode = await call("open_from_commons", {
    notebook: "not-a-code",
    base_version: 0,
    path: `${E1}/rule-tests.l4`,
  });
  assert.equal(badCode._isError, true);
  assert.match(badCode.error, /not a notebook code/);
  assert.equal(
    f.calls.length,
    before,
    "a bad code is refused before anything is fetched",
  );

  const more = await call("open_from_commons", {
    notebook: o.notebook,
    base_version: r.version,
    path: `${E1}/rule-tests.l4`,
  });
  assert.equal(more._isError, false, JSON.stringify(more));
  assert.deepEqual(
    more.added.map((x) => x.cell),
    ["rule-tests"],
  );
  assert.equal(more.header_cell, "commons-2");
  assert.deepEqual(
    more.already_in_notebook.map((x) => x.cell),
    ["defs", "rule"],
  );
  assert.deepEqual(
    (await call("read", { notebook: o.notebook })).cells.map((x) => x.id),
    ["commons", "defs", "rule", "commons-2", "rule-tests"],
  );
  if (engineDir) {
    assert.equal(more.check.clean, true, JSON.stringify(more.check));
    const ran = await call("run", { notebook: o.notebook });
    assert.deepEqual(
      ran.results.map((x) => [x.cell, x.result]),
      [
        ["rule-tests", "assertion satisfied"],
        ["rule-tests", "assertion satisfied"],
      ],
    );
  }
  const again = await call("open_from_commons", {
    notebook: o.notebook,
    base_version: more.version,
    path: `${E1}/rule-tests.l4`,
  });
  assert.deepEqual(again.added, []);
  assert.equal(again.version, more.version);
  assert.match(again.message, /already in this notebook; nothing was added/);
  const otherCommit = await call("open_from_commons", {
    notebook: o.notebook,
    base_version: more.version,
    path: `${E1}/rule-tests.l4`,
    ref: "v1",
  });
  assert.deepEqual(otherCommit.added, []);
  assert.match(
    otherCommit.message,
    new RegExp(
      `already in this notebook, from commit ${A.slice(0, 12)}, not ${C.slice(0, 12)}: to change commit, delete those cells`,
    ),
  );

  const missing = await call("open_from_commons", { path: `${E1}/broken.l4` });
  assert.equal(missing._isError, true);
  assert.match(missing.error, /imports nowhere/);
});

test("one notebook (the bridge): open_from_commons needs base_version and replaces an empty notebook", async (t) => {
  const store = openStore(path.join(tmpRoot, "one"));
  const server = createServer({
    store,
    engineDir,
    commons: { fetchFn: fakeFetch().fn },
    skillDirs: [],
  });
  t.after(() => server.close());
  const call = rpcOf(server);
  const tool = await toolNamed(server, "open_from_commons");
  assert.deepEqual(tool.inputSchema.required, ["path", "base_version"]);
  assert.equal("notebook" in tool.inputSchema.properties, false);
  const o = await call("open_from_commons", {
    base_version: 0,
    path: `${S}/encodings/enc2/only.l4`,
  });
  assert.doesNotMatch(
    o.tell_the_person || "",
    /deleted/,
    "the notebook on the person's own computer is never deleted, so its reply says nothing of it",
  );
  assert.equal(o._isError, false, JSON.stringify(o));
  assert.equal(o.notebook, undefined);
  assert.match(o.warning, /written for L4 unstable/);
  assert.deepEqual(
    (await call("read")).cells.map((x) => x.id),
    ["commons", "only"],
  );
  assert.ok(
    fs
      .readFileSync(path.join(store.dir, "notebook.l4"), "utf8")
      .includes("`twice` MEANS n TIMES 2"),
  );
});

test("read_commons reads one small file and says which commit; refuses a folder and a big file", async (t) => {
  const server = createServer({
    store: openStore(path.join(tmpRoot, "two")),
    commons: { fetchFn: fakeFetch().fn },
    skillDirs: [],
  });
  t.after(() => server.close());
  const call = rpcOf(server);
  const n = await call("read_commons", { path: `${E1}/NOTES.md` });
  assert.deepEqual(
    [n.commit, n.ref, n.text],
    [A, "main", files[`${E1}/NOTES.md`]],
  );
  const folder = await call("read_commons", { path: E1 });
  assert.equal(folder._isError, true);
  assert.match(
    folder.error,
    /no file .* A folder cannot be listed here: an encoding's encoding\.json names its files/,
  );
  const huge = await call("read_commons", { path: `${E1}/HUGE.md` });
  assert.equal(huge._isError, true);
  assert.match(
    huge.error,
    new RegExp(`over the ${LIMITS.readBytes}-byte limit`),
  );
  assert.match(
    (await call("read_commons", { path: "../etc/passwd" })).error,
    /not a path inside legalese\/commons/,
  );
});

test("commons: false offers neither tool", async (t) => {
  const server = createServer({
    store: openStore(path.join(tmpRoot, "three")),
    commons: false,
    skillDirs: [],
  });
  t.after(() => server.close());
  assert.equal(await toolNamed(server, "open_from_commons"), undefined);
  assert.equal(await toolNamed(server, "read_commons"), undefined);
  assert.match(
    (await rpcOf(server)("read_commons", { path: `${E1}/NOTES.md` })).error,
    /unknown tool/,
  );
});
