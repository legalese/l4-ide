// L4 Notebook extension launcher: settles PLAY_MCP_DIR, then runs the bridge (app/bin/stdio.mjs) unchanged.
// Why it exists: the MCPB reference code (@anthropic-ai/mcpb 2.1.2, dist/shared/config.js, getMcpConfigForManifest) passes a
// folder picker's DEFAULT through without substituting the ${DOCUMENTS} inside it, although the MCPB spec says defaults
// support it (measured 2026-12-03: the default "${DOCUMENTS}/L4 Notebook" arrived literally). A folder the person picks is a
// real path and passes through untouched.
import os from "node:os";
import path from "node:path";

const home = os.homedir();
const dirs = {
  HOME: home,
  DOCUMENTS: path.join(home, "Documents"),
  DESKTOP: path.join(home, "Desktop"),
  DOWNLOADS: path.join(home, "Downloads"),
};
const given = process.env.PLAY_MCP_DIR || "";
let dir = given.replace(
  /\$\{(HOME|DOCUMENTS|DESKTOP|DOWNLOADS)\}/g,
  (_, k) => dirs[k],
);
if (!dir || dir.includes("${") || !path.isAbsolute(dir)) {
  dir = path.join(dirs.DOCUMENTS, "L4 Notebook");
  process.stderr.write(
    `[l4-notebook launcher] notebook folder ${JSON.stringify(given)} is not an absolute path; using ${dir}\n`,
  );
}
process.env.PLAY_MCP_DIR = dir;
await import("./app/bin/stdio.mjs");
