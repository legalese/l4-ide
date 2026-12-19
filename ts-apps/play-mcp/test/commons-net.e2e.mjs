// open_from_commons against the REAL legalese/commons, over the network: a regression test asked for on 2026-12-03.
// The 16 multi-file encodings below are the ones the l4-notebook skill's stitch claim was measured on (the first 16 files that
// import a sibling, in a seeded random sample of 80 of commons main 5c5fb2f5aa8e). Stitched by hand on build 112, 15 checked
// clean and g8-tests-reg4.l4 gave 9 errors (re-measured 2026-12-03). This runs each through open_from_commons into a new
// notebook at that commit and asserts the same cell count and the same outcome, so a change in the stitch shows as a failure.
// It also opens one Singapore file by BRANCH name, to exercise ref resolution.
//   node test/commons-net.e2e.mjs        PLAY_MCP_ENGINE_DIR (required)   PLAY_MCP_TEST_TMP (optional)
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createServer } from "../src/tools.mjs";
import { openRooms } from "../src/rooms.mjs";

const engineDir = process.env.PLAY_MCP_ENGINE_DIR;
if (!engineDir) {
  console.error(
    "PLAY_MCP_ENGINE_DIR is required: this test is about what checks",
  );
  process.exit(2);
}
const tmp = fs.mkdtempSync(
  path.join(
    process.env.PLAY_MCP_TEST_TMP || os.tmpdir(),
    "play-mcp-commons-net-",
  ),
);
const REF = "5c5fb2f5aa8e";
// [path, files the stitch brings in, errors]  (from the hand stitch of 2026-12-03)
const SAMPLE = [
  [
    "subjects/br/lindb-1942/encodings/legalese-sonnet-5.5/tests-rejected-readings.l4",
    3,
    0,
  ],
  [
    "subjects/il/hvac-work-licensing-2025/encodings/legalese-full-sonnet-5.5/g8-tests-reg4.l4",
    8,
    9,
  ],
  [
    "subjects/au/wa/transfer-of-land-act-1893/encodings/naive-2026-10/tla-cases-title.l4",
    2,
    0,
  ],
  [
    "subjects/sg/securities-and-futures-act-2001/encodings/legalese-sonnet-5.5/sfac-tests-243.l4",
    3,
    0,
  ],
  [
    "subjects/ca/employment-insurance-act/encodings/legalese-sonnet-5.5/ei7-seat.l4",
    10,
    0,
  ],
  [
    "subjects/ca/employment-insurance-act/encodings/legalese-sonnet-5.5/ei7-related-2003-2010.l4",
    3,
    0,
  ],
  [
    "subjects/au/acts-interpretation-act-1901/encodings/legalese-sonnet-5.5/au-part2-definitions.l4",
    2,
    0,
  ],
  [
    "subjects/il/defamation-prohibition-law-5725-1965/encodings/legalese-2026-11-il-80/df80-tests-controls.l4",
    3,
    0,
  ],
  ["subjects/br/codigo-penal-1940/encodings/legalese-2026-09/cp-pena.l4", 2, 0],
  [
    "subjects/br/lei-6404-1976/encodings/legalese-sonnet-5.5/br3-cap10-sec2-direitos-essenciais.l4",
    3,
    0,
  ],
  [
    "subjects/il/national-insurance-law-consolidated-version-5755-1995/encodings/legalese-2026-10-il-33/nii-il33-tests-ml.l4",
    11,
    0,
  ],
  [
    "subjects/il/hvac-work-licensing-2025/encodings/legalese-full-sonnet-5.5/g8-tests-fees.l4",
    8,
    0,
  ],
  ["subjects/nz/telecommunications-act-2001/encodings/tel-goal.l4", 5, 0],
  [
    "subjects/sg/sale-of-food-act-1973/encodings/legalese-aswathy/sfa-definitions.l4",
    2,
    0,
  ],
  [
    "subjects/sg/companies-act-1967/encodings/legalese-sonnet-5.5/sgm-tests-schedules.l4",
    3,
    0,
  ],
  [
    "subjects/ca/criminal-code/encodings/legalese-sonnet-5.5/ccc7-tests-s183-definitions.l4",
    4,
    0,
  ],
];
const server = createServer({
  rooms: openRooms(tmp),
  publicUrl: "https://notebook.example",
  engineDir,
  engineTimeoutMs: 120_000,
  skillDirs: [],
});
const call = async (name, args) => {
  const res = await server.handleRpc(
    {
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: { name, arguments: args },
    },
    "e2e",
  );
  return { ...res.result.structuredContent, _isError: res.result.isError };
};
let failures = 0,
  ran = 0;
const verdict = (ok, line) => {
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"} ${line}`);
};
try {
  for (const [p, nFiles, nErrors] of SAMPLE) {
    const t0 = performance.now();
    const o = await call("open_from_commons", { path: p, ref: REF });
    const ms = Math.round(performance.now() - t0);
    if (o._isError) {
      verdict(false, `${p}: ${o.error}`);
      continue;
    }
    ran++;
    const got = [o.added.length, o.check.errors ?? `check: ${o.check.error}`];
    verdict(
      got[0] === nFiles && got[1] === nErrors,
      `${p.split("/").slice(1, 3).join("/")} ${p.split("/").pop()}: ${got[0]} files (want ${nFiles}), ${got[1]} errors (want ${nErrors}), ${ms} ms, notebook ${o.notebook}`,
    );
    const r = await call("read", { notebook: o.notebook });
    assert.equal(r.cells.length, nFiles + 1, "a first cell, then one per file");
    assert.ok(
      r.cells[0].text.includes(`commit ${REF}`),
      "the first cell names the commit",
    );
  }
  // By branch name: the Singapore online-harms encodings live on a branch, not on main (as at 2026-12-03).
  const sg = await call("open_from_commons", {
    path: "subjects/sg/protection-from-harassment-act-2014/encodings/ladders-sonnet-5.5/pha-s3-tests.l4",
    ref: "commons-encode/sg-online-harms-ladders",
  });
  if (sg._isError) verdict(false, `POHA by branch: ${sg.error}`);
  else {
    ran++;
    const first = (await call("read", { notebook: sg.notebook })).cells[0].text;
    verdict(
      sg.check.errors === 0 &&
        /^[0-9a-f]{40}$/.test(sg.commit) &&
        /Required attribution: This Singapore legislation is subject to the copyright/.test(
          first.replace(/\n--\s+/g, " "),
        ),
      `POHA pha-s3-tests.l4 by branch: commit ${sg.commit.slice(0, 12)}, ${sg.added.length} files, ${sg.check.errors} errors; first cell carries the SSO attribution`,
    );
  }
} finally {
  await server.close();
  fs.rmSync(tmp, { recursive: true, force: true });
}
console.log(`${ran} opened of ${SAMPLE.length + 1}; ${failures} failed`);
process.exit(failures || ran !== SAMPLE.length + 1 ? 1 : 0);
