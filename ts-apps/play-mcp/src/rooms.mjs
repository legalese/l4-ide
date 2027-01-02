// Many notebooks on one server: each lives in <root>/<code>/ (see store.mjs).
// The code IS the capability: whoever has it can read and write that notebook, so it is long and random
// (12 characters from a 32-letter alphabet without look-alikes: 60 bits), and listing notebooks is not offered.
import fs from "node:fs";
import path from "node:path";
import crypto from "node:crypto";
import { openStore } from "./store.mjs";

const ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789" + "k"; // 32 symbols: no i, l, o, 0, 1 ('k' twice keeps the length a power of two)
export const CODE_RE = /^[a-z2-9]{4}-[a-z2-9]{4}-[a-z2-9]{4}$/;

export function newCode() {
  const b = crypto.randomBytes(12);
  const s = [...b].map((x) => ALPHABET[x & 31]).join("");
  return `${s.slice(0, 4)}-${s.slice(4, 8)}-${s.slice(8, 12)}`;
}

export function openRooms(root, { maxRooms = 500, ttlDays = 30 } = {}) {
  fs.mkdirSync(root, { recursive: true });
  const cache = new Map();
  const dirOf = (code) => path.join(root, code);
  const sweep = () => {
    const cutoff = Date.now() - ttlDays * 86_400_000;
    for (const name of fs.readdirSync(root)) {
      if (!CODE_RE.test(name)) continue;
      try {
        if (
          fs.statSync(path.join(dirOf(name), "notebook.json")).mtimeMs < cutoff
        ) {
          fs.rmSync(dirOf(name), { recursive: true, force: true });
          cache.delete(name);
        }
      } catch {
        /* no state file yet */
      }
    }
  };
  return {
    ttlDays,
    /** A store for an existing notebook, or a thrown error that says what is wrong with the code. */
    get(code) {
      if (typeof code !== "string" || !CODE_RE.test(code))
        throw new Error(
          `"${String(code).slice(0, 40)}" is not a notebook code; a code looks like abcd-efgh-jkmn. Ask the person for the code shown on their notebook page, or call new_notebook.`,
        );
      if (!fs.existsSync(dirOf(code)))
        throw new Error(
          `there is no notebook ${code} (notebooks are kept for ${ttlDays} days after their last change); call new_notebook to start one`,
        );
      if (!cache.has(code)) cache.set(code, openStore(dirOf(code)));
      return cache.get(code);
    },
    async create(firstText = "") {
      sweep();
      const n = fs.readdirSync(root).filter((x) => CODE_RE.test(x)).length;
      if (n >= maxRooms)
        throw new Error(
          `this server already holds ${n} notebooks, its limit; try again later`,
        );
      let code;
      do {
        code = newCode();
      } while (fs.existsSync(dirOf(code)));
      const store = openStore(dirOf(code));
      await store.mutate((s) => {
        s.cells[0].text = firstText;
        return { state: s, result: null };
      });
      cache.set(code, store);
      return code;
    },
  };
}
