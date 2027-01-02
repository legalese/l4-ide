// File-backed store: the notebook lives in a directory, so it does not matter whether Chat and an artifact page reach
// ONE server process or two (the desktop app's behaviour here is not documented): every call reads the file, and every
// change takes a lock, re-reads, applies, and replaces the file atomically.
//
//   <dir>/notebook.json   the state (version, cells, selection, history)
//   <dir>/notebook.l4     the stitched file, rewritten on every change: a plain file the person owns
//   <dir>/.lock/          a directory taken with mkdir (atomic); a lock older than 10 s is treated as abandoned
import fs from "node:fs";
import path from "node:path";
import { newState, stitch } from "./notebook.mjs";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export function openStore(dir) {
  fs.mkdirSync(dir, { recursive: true });
  const stateFile = path.join(dir, "notebook.json");
  const l4File = path.join(dir, "notebook.l4");
  const lockDir = path.join(dir, ".lock");

  const readState = () => {
    try {
      return JSON.parse(fs.readFileSync(stateFile, "utf8"));
    } catch (e) {
      if (e && e.code === "ENOENT") return newState();
      throw new Error(
        `notebook.json in ${dir} cannot be read (${e.message}); it was NOT overwritten`,
      );
    }
  };
  const replace = (file, content) => {
    const tmp = `${file}.${process.pid}.tmp`;
    fs.writeFileSync(tmp, content);
    fs.renameSync(tmp, file);
  };
  async function lock() {
    const t0 = Date.now();
    for (;;) {
      try {
        fs.mkdirSync(lockDir);
        return;
      } catch (e) {
        if (!e || e.code !== "EEXIST") throw e;
        try {
          if (Date.now() - fs.statSync(lockDir).mtimeMs > 10_000) {
            fs.rmdirSync(lockDir);
            continue;
          }
        } catch {
          /* it was released meanwhile */
        }
        if (Date.now() - t0 > 5_000)
          throw new Error(
            `could not take the notebook lock in ${dir} within 5 s`,
          );
        await sleep(5 + Math.random() * 15);
      }
    }
  }

  return {
    dir,
    read: readState,
    /** fn(state) returns {state?: newState, result}. The new state, when given, is written before the lock is released. */
    async mutate(fn) {
      await lock();
      try {
        const before = readState();
        const out = fn(before);
        if (out.state) {
          replace(stateFile, JSON.stringify(out.state));
          replace(l4File, stitch(out.state.cells).text);
        }
        return out.result;
      } finally {
        try {
          fs.rmdirSync(lockDir);
        } catch {
          /* already gone */
        }
      }
    },
  };
}
