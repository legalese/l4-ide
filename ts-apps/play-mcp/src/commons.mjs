// legalese/commons, read over HTTPS at one commit: the server does the import-closure stitch that the l4-notebook skill
// teaches, so Claude does not have to send an encoding's text through `edit`.
// Only this one public repository is reachable: the URL is built from a checked path and a resolved commit, never taken
// from the caller.
//
// Failures, sorted by how they show:
//   Loud: a missing file or sibling import, a file or encoding over the size caps, an unknown branch, GitHub unreachable:
//         each is a thrown Error whose message says which file and why; nothing is put in the notebook.
//   Silent, by design: an IMPORT whose name is one of the engine's libraries is taken as that library and not fetched,
//         even if the encoding has a file of the same name beside it.
//         A file deleted by the person since an earlier open is not noticed: the trailing `-- from commons:` line in a cell
//         is what marks a file as already in the notebook, so deleting that line makes the next open add the file again
//         (and `check` then reports the duplicate definitions, loudly).
//         A file is matched by path, not commit: opening it again at another commit keeps the notebook's copy (the
//         first cell and the result name the commit that copy came from).
import { posix } from "node:path";

export const REPO = "legalese/commons";
const RAW = `https://raw.githubusercontent.com/${REPO}`;
const REFS_URL = `https://github.com/${REPO}.git/info/refs?service=git-upload-pack`;
const UA = { "user-agent": "l4-notebook-spike" };

// The libraries the notebook's engine embeds, build 112 (20261118-e4f4bf30): `git ls-tree --name-only e4f4bf30 jl4-core/libraries/`.
export const BUILD_112_LIBRARIES = new Set([
  "actus-core",
  "actus-daycount",
  "actus-events",
  "actus-schedule",
  "actus-state",
  "actus-terms",
  "actus",
  "currency",
  "date-compat",
  "datetime",
  "daydate",
  "excel-date",
  "holdings",
  "jurisdiction",
  "legal-persons",
  "llm",
  "math",
  "prelude",
  "time",
  "timezone",
]);

// The largest of 16 sampled multi-file encodings stitched to 278 KB; a notebook much larger than that is slow to check.
export const LIMITS = {
  fileBytes: 256 * 1024,
  totalBytes: 512 * 1024,
  files: 40,
  readBytes: 200 * 1024,
};

const SEG_RE = /^[A-Za-z0-9._-]+$/;
const REF_RE = /^[A-Za-z0-9._/-]{1,200}$/;
const IMPORT_RE = /^IMPORT[ \t]+(`[^`\n]+`|[^\s`]+)[ \t]*(--.*)?\r?$/gm;
export const MARK = "-- from commons: ";

const short = (sha) => sha.slice(0, 12);
const bytes = (s) => Buffer.byteLength(s, "utf8");

/** A path inside the repository: segments of letters, digits, `.`, `_` and `-`; no `.` or `..` segment; no leading `/`. */
export function checkPath(p) {
  if (typeof p !== "string" || p.length === 0 || p.length > 400)
    throw new Error(
      "path must be a path inside legalese/commons, like subjects/sg/protection-from-harassment-act-2014/subject.json",
    );
  const segs = p.split("/");
  if (segs.some((s) => s === "" || s === "." || s === ".." || !SEG_RE.test(s)))
    throw new Error(
      `${JSON.stringify(p.slice(0, 120))} is not a path inside legalese/commons: write it like subjects/sg/protection-from-harassment-act-2014/subject.json (no leading /, no .. , no spaces)`,
    );
  return p;
}

/** The module names a file IMPORTs, in order, backticks removed. */
export function importsOf(text) {
  return [...text.matchAll(IMPORT_RE)].map((m) => m[1].replaceAll("`", ""));
}

/** Where a sibling import lives: the importer's folder, as the L4 tools resolve it. */
function siblingPath(dir, name) {
  const p = posix.normalize(posix.join(dir, `${name}.l4`));
  if (p.startsWith("..") || p.startsWith("/"))
    throw new Error(`IMPORT ${name} points outside legalese/commons`);
  return checkPath(p);
}

/**
 * subjects/<jur>/<act>/encodings/<name>/... -> the subject and encoding folders, or null outside a subject.
 * A jurisdiction may nest (subjects/au/wa/transfer-of-land-act-1893/...), and a file may sit in encodings/ itself (no encoding folder).
 */
export function placeOf(p) {
  const i = p.indexOf("/encodings/");
  if (!p.startsWith("subjects/") || i < 0) return null;
  const subjectDir = p.slice(0, i),
    rest = p.slice(i + "/encodings/".length),
    j = rest.indexOf("/");
  return j > 0
    ? {
        subjectDir,
        encoding: rest.slice(0, j),
        encodingDir: `${subjectDir}/encodings/${rest.slice(0, j)}`,
      }
    : { subjectDir, encoding: null, encodingDir: null };
}

/**
 * From a SOURCE-LICENSE.md: its terms line and its attribution, each as one plain sentence with its label, or null.
 * The files differ by jurisdiction (surveyed 2026-12-03 at 5c5fb2f5aa8e): the terms bullet is **License** (sg, au),
 * **Terms** (ca), **Copyright** or **Copyright owner** (il, nz); the attribution is a "Required attribution" or
 * "Required notice and attribution" section (a quotation or a paragraph), or an **Attribution** bullet (il).
 * A file in none of these shapes (br, je) gives null for that part, and the first cell then only names the file.
 */
export function licenceSummary(md) {
  if (typeof md !== "string") return null;
  const plain = (s) =>
    s
      .replace(/\*\*/g, "")
      .replace(/`/g, "")
      .replace(/\[([^\]]+)\]\(([^)]+)\)/g, "$1 ($2)")
      .replace(/\s+/g, " ")
      .trim();
  const lines = md.split("\n");
  const bullet = (label) => {
    const re = new RegExp(`^\\s*[-*]\\s+\\*\\*${label}\\*\\*\\s*:?`, "i");
    const i = lines.findIndex((l) => re.test(l));
    if (i < 0) return null;
    const parts = [lines[i].replace(re, "")];
    for (let j = i + 1; j < lines.length && /^\s{2,}\S/.test(lines[j]); j++)
      parts.push(lines[j]);
    return plain(parts.join(" "));
  };
  let licence = null;
  for (const [label, name] of [
    ["Licen[cs]e", "License"],
    ["Terms", "Terms"],
    ["Copyright", "Copyright"],
    ["Copyright owner", "Copyright owner"],
  ]) {
    const t = bullet(label);
    if (t) {
      licence = `${name}: ${t}`;
      break;
    }
  }
  let attribution = null;
  const ai = lines.findIndex((l) =>
    /^#+\s*Required (notice and )?attribution/i.test(l),
  );
  if (ai >= 0) {
    const body = [];
    for (let j = ai + 1; j < lines.length && !/^#/.test(lines[j]); j++)
      body.push(lines[j]);
    const quoted = body
      .filter((l) => /^>/.test(l))
      .map((l) => l.replace(/^>\s?/, ""));
    const para =
      body
        .join("\n")
        .trim()
        .split(/\n\s*\n/)[0] || "";
    const text = plain(quoted.length ? quoted.join(" ") : para);
    if (text) attribution = `Required attribution: ${text}`;
  }
  if (!attribution) {
    const t = bullet("Attribution");
    if (t) attribution = `Attribution: ${t}`;
  }
  return licence || attribution ? { licence, attribution } : null;
}

const STATUS_GLOSS = {
  draft: "draft: it makes no claim to say what the law says",
  "adversarially-reviewed":
    "adversarially reviewed: it passed machine gates and an independent review",
  reviewed: "reviewed: signed off by a named domain expert",
};

/**
 * One comment line per item, not wrapped: the page's cell box wraps long lines itself, and a hard wrap at any fixed width
 * was wrapped again there (seen at 100 columns in a box about 62 wide, 2026-12-03).
 */
const comment = (text) => [`-- ${text.replace(/\s+/g, " ").trim()}`];

const safeJson = (t) => {
  try {
    return t == null ? null : JSON.parse(t);
  } catch {
    return null;
  }
};

/**
 * fetchFn: the fetch to use (tests pass a fake). libraries: module names the engine embeds.
 */
export function createCommons({
  fetchFn = globalThis.fetch,
  libraries = BUILD_112_LIBRARIES,
  timeoutMs = 15_000,
  now = () => new Date(),
} = {}) {
  const cache = new Map();
  let cacheBytes = 0;
  let refs = null;

  async function get(url, maxBytes) {
    let r;
    try {
      r = await fetchFn(url, {
        headers: UA,
        signal: AbortSignal.timeout(timeoutMs),
      });
    } catch (e) {
      throw new Error(
        `could not reach GitHub (${e?.name === "TimeoutError" ? "no answer in " + timeoutMs / 1000 + " s" : e?.message || e}); try again later`,
      );
    }
    if (r.status === 404) return { status: 404 };
    if (!r.ok)
      throw new Error(
        `GitHub answered ${r.status} for ${url.replace(RAW + "/", "")}; try again later`,
      );
    const len = Number(r.headers?.get?.("content-length"));
    if (Number.isFinite(len) && len > maxBytes)
      return { status: 413, bytes: len };
    const text = await r.text();
    if (bytes(text) > maxBytes) return { status: 413, bytes: bytes(text) };
    return { status: 200, text };
  }

  /** One file at one commit; commits never change, so answers (including "not there") are cached. */
  async function file(commit, p, maxBytes) {
    const key = `${commit}:${p}`;
    const hit = cache.get(key);
    if (hit)
      return hit.status === 200 && bytes(hit.text) > maxBytes
        ? { status: 413, bytes: bytes(hit.text) }
        : hit;
    const f = await get(`${RAW}/${commit}/${p}`, maxBytes);
    if (f.status !== 413) {
      if (cacheBytes > 32 * 1024 * 1024) {
        cache.clear();
        cacheBytes = 0;
      }
      cache.set(key, f);
      cacheBytes += f.text ? bytes(f.text) : 64;
    }
    return f;
  }

  /** A branch or tag name to its commit (from git's own ref list, which needs no API key); a hex name is taken as a commit. */
  async function resolveRef(ref = "main") {
    if (ref === undefined || ref === null || ref === "") ref = "main";
    if (
      typeof ref !== "string" ||
      !REF_RE.test(ref) ||
      ref.split("/").some((s) => s === "" || s === "." || s === "..")
    )
      throw new Error(
        "ref must be a branch name (like main), a tag, or a commit id",
      );
    if (/^[0-9a-f]{7,40}$/.test(ref)) return { commit: ref, ref, label: null };
    if (!refs || Date.now() - refs.at > 60_000) {
      let r;
      try {
        r = await fetchFn(REFS_URL, {
          headers: UA,
          signal: AbortSignal.timeout(timeoutMs),
        });
      } catch (e) {
        throw new Error(
          `could not reach GitHub to look up ${ref} (${e?.message || e}); try again later`,
        );
      }
      if (!r.ok)
        throw new Error(
          `GitHub answered ${r.status} when asked for the branches of legalese/commons; try again later`,
        );
      const map = new Map();
      for (const m of (await r.text()).matchAll(
        /([0-9a-f]{40}) (refs\/(?:heads|tags)\/[^\s\0^]+)(\^\{\})?/g,
      )) {
        if (m[3])
          map.set(m[2], m[1]); // a peeled tag names the commit itself
        else if (!map.has(m[2])) map.set(m[2], m[1]);
      }
      refs = { at: Date.now(), map };
    }
    const head = refs.map.get(`refs/heads/${ref}`),
      tag = refs.map.get(`refs/tags/${ref}`);
    if (!head && !tag)
      throw new Error(
        `legalese/commons has no branch or tag ${JSON.stringify(ref)}`,
      );
    return head
      ? {
          commit: head,
          ref,
          label: `the tip of branch ${ref} on ${now().toISOString().slice(0, 10)}`,
        }
      : { commit: tag, ref, label: `tag ${ref}` };
  }

  /** read_commons: one small text file. */
  async function read(p, ref) {
    checkPath(p);
    const at = await resolveRef(ref);
    const f = await file(at.commit, p, LIMITS.readBytes);
    if (f.status === 404)
      throw new Error(
        `there is no file ${p} in legalese/commons at ${at.ref === at.commit ? at.commit : `${at.ref} (${short(at.commit)})`}. A folder cannot be listed here: an encoding's encoding.json names its files (modules, tests)`,
      );
    if (f.status === 413)
      throw new Error(
        `${p} is ${f.bytes} bytes, over the ${LIMITS.readBytes}-byte limit for read_commons`,
      );
    return {
      commit: at.commit,
      ref: at.ref,
      path: p,
      bytes: bytes(f.text),
      text: f.text,
    };
  }

  /** Network half of open_from_commons: the file, everything it imports from commons (in an order where each comes after what it imports), and the subject's papers. */
  async function gather(p, ref) {
    checkPath(p);
    if (!p.endsWith(".l4"))
      throw new Error(
        `${p} is not an .l4 file: open_from_commons opens L4; read other files with read_commons`,
      );
    const at = await resolveRef(ref);
    const where =
      at.ref === at.commit ? at.commit : `${at.ref} (${short(at.commit)})`;
    const order = [],
      seen = new Set(),
      libs = [];
    let total = 0;
    const visit = async (q, from) => {
      if (seen.has(q)) return;
      seen.add(q);
      if (seen.size > LIMITS.files)
        throw new Error(
          `${p} brings in more than ${LIMITS.files} files; open a smaller module`,
        );
      const f = await file(at.commit, q, LIMITS.fileBytes);
      if (f.status === 404)
        throw new Error(
          from
            ? `${posix.basename(from)} imports ${posix.basename(q, ".l4")}, which is not in its folder in legalese/commons at ${where}; nothing was opened`
            : `there is no file ${q} in legalese/commons at ${where}`,
        );
      if (f.status === 413)
        throw new Error(
          `${q} is ${f.bytes} bytes, over the ${LIMITS.fileBytes}-byte limit for one file; nothing was opened`,
        );
      total += bytes(f.text);
      if (total > LIMITS.totalBytes)
        throw new Error(
          `${p} and the files it imports come to more than ${LIMITS.totalBytes} bytes, over the limit for one notebook; open a smaller module`,
        );
      for (const name of importsOf(f.text)) {
        if (libraries.has(name)) {
          if (!libs.includes(name)) libs.push(name);
        } else await visit(siblingPath(posix.dirname(q), name), q);
      }
      order.push({ path: q, text: f.text });
    };
    await visit(p, null);
    const place = placeOf(p);
    let subject = null,
      encoding = null,
      licence = null,
      licencePath = null;
    if (place) {
      const none = { status: 404 };
      const [sj, ej, sl, el] = await Promise.all([
        file(at.commit, `${place.subjectDir}/subject.json`, LIMITS.readBytes),
        place.encodingDir
          ? file(
              at.commit,
              `${place.encodingDir}/encoding.json`,
              LIMITS.readBytes,
            )
          : none,
        file(
          at.commit,
          `${place.subjectDir}/SOURCE-LICENSE.md`,
          LIMITS.readBytes,
        ),
        place.encodingDir
          ? file(
              at.commit,
              `${place.encodingDir}/SOURCE-LICENSE.md`,
              LIMITS.readBytes,
            )
          : none,
      ]);
      const s = safeJson(sj.text),
        e = safeJson(ej.text);
      subject = {
        path: place.subjectDir,
        name:
          s?.display_name || s?.citation || place.subjectDir.split("/").pop(),
        status: s?.status ?? null,
      };
      encoding = place.encodingDir
        ? {
            path: place.encodingDir,
            name: e?.id || place.encoding,
            target: e?.target ?? null,
            status: e?.status ?? null,
          }
        : null;
      const lic = sl.status === 200 ? sl : el.status === 200 ? el : null;
      licencePath = lic
        ? lic === sl
          ? `${place.subjectDir}/SOURCE-LICENSE.md`
          : `${place.encodingDir}/SOURCE-LICENSE.md`
        : null;
      licence = lic ? licenceSummary(lic.text) : null;
    }
    return {
      commit: at.commit,
      ref: at.ref,
      label: at.label,
      root: p,
      files: order,
      libraries: libs,
      subject,
      encoding,
      licence,
      licencePath,
    };
  }

  return { read, gather, resolveRef };
}

/**
 * Pure half of open_from_commons: given what gather() fetched and the notebook's current cells, the cells to add.
 * A file already in the notebook (a cell ending in its `-- from commons:` line) is not added again; its importers point at
 * that cell. Returns {header, cells:[{id, path, text}], already:[{path, cell}]}; header is null when nothing is new.
 */
export function layout(g, existingCells = []) {
  const taken = new Set(existingCells.map((c) => c.id));
  const already = new Map(); // path -> {cell, commit}: the commit the notebook's copy came from, which may not be g.commit
  for (const f of g.files) {
    for (const x of existingCells) {
      const l = x.text
        .split("\n")
        .find((y) => y.startsWith(`${MARK}${f.path} at `));
      if (l) {
        already.set(f.path, {
          cell: x.id,
          commit: l.slice(`${MARK}${f.path} at `.length).trim(),
        });
        break;
      }
    }
  }
  const alreadyList = () =>
    [...already].map(([path, a]) => ({ path, cell: a.cell, commit: a.commit }));
  const idFor = (base) => {
    const b = (
      base.replace(/[^A-Za-z0-9_-]/g, "-").replace(/^-+|-+$/g, "") || "file"
    ).slice(0, 28);
    let id = b,
      n = 2;
    while (taken.has(id)) id = `${b}-${n++}`;
    taken.add(id);
    return id;
  };
  const fresh = g.files.filter((f) => !already.has(f.path));
  if (!fresh.length) return { header: null, cells: [], already: alreadyList() };
  const headerId = idFor("commons");
  const cellOf = new Map([...already].map(([path, a]) => [path, a.cell]));
  for (const f of fresh)
    cellOf.set(f.path, idFor(posix.basename(f.path, ".l4")));

  const cells = fresh.map((f) => {
    const dir = posix.dirname(f.path);
    const text = f.text
      .replace(IMPORT_RE, (_line, raw) => {
        const name = raw.replaceAll("`", "");
        const target = g.libraries.includes(name)
          ? null
          : cellOf.get(posix.normalize(posix.join(dir, `${name}.l4`)));
        return target
          ? `-- IMPORT ${raw}  (its text is cell ${target}, above)`
          : `-- IMPORT ${raw}  (in cell ${headerId}, the first of these cells)`;
      })
      .replace(/\s+$/, "");
    // The marker goes LAST, so line n of the cell is line n of the file in commons.
    return {
      id: cellOf.get(f.path),
      path: f.path,
      text: `${text}\n\n${MARK}${f.path} at ${g.commit}`,
    };
  });

  const root = posix.basename(g.root);
  const deps = fresh.length - 1;
  const lines = [
    ...comment(
      `From legalese/commons (https://github.com/legalese/commons), commit ${g.commit}${g.label ? ` (${g.label})` : ""}.`,
    ),
    ...(g.subject
      ? comment(
          `Subject: ${g.subject.name} (${g.subject.path})${g.subject.status ? `, status ${STATUS_GLOSS[g.subject.status] || g.subject.status}` : ""}.`,
        )
      : []),
    ...(g.encoding
      ? comment(
          `Encoding: ${g.encoding.name}${g.encoding.target ? `, written for L4 ${g.encoding.target}` : ""}${g.encoding.status ? `, status ${g.encoding.status}` : ""}. Its NOTES.md says how it reads the law.`,
        )
      : []),
    ...(g.encoding?.target && g.encoding.target !== "main"
      ? comment(
          `This encoding was written for L4 ${g.encoding.target}; this notebook's checker reads L4 main, so it may not check here.`,
        )
      : []),
    ...comment(
      `Opened: ${root}${deps ? ` and the ${deps} file${deps === 1 ? "" : "s"} it imports` : ""}, ${deps ? "one cell each below, each after the files it imports" : "in the cell below"}${already.size ? ` (${[...already].map(([p, a]) => `${posix.basename(p)}${a.commit === g.commit ? "" : ` from commit ${short(a.commit)}`}`).join(", ")} already in this notebook)` : ""}.`,
    ),
    ...(g.licence?.licence
      ? comment(
          `The legal text quoted in these files, as ${g.licencePath} states its terms: "${g.licence.licence}"`,
        )
      : g.licencePath
        ? comment(
            `The terms of the legal text quoted in these files are in ${g.licencePath}.`,
          )
        : g.subject
          ? comment("This subject has no SOURCE-LICENSE.md at this commit.")
          : []),
    ...(g.licence?.attribution ? comment(g.licence.attribution) : []),
  ];
  const header = {
    id: headerId,
    text: [
      ...lines,
      ...(g.libraries.length
        ? ["", ...g.libraries.map((l) => `IMPORT ${l}`)]
        : []),
    ].join("\n"),
  };
  return { header, cells, already: alreadyList() };
}
