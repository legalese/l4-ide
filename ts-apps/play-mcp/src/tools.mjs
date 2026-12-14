// The Play-MCP tools, transport-agnostic: both front doors (stdio, HTTP) call handleRpc.
// No MCP SDK: the protocol surface used here is small, and a dependency would touch the repo's lockfile.
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { applyBatch, setSelection, stitch, locate, view } from "./notebook.mjs";
import { createEngine } from "./engine.mjs";
import { createRenderer } from "./stategraph.mjs";
import { loadSkills, frontmatter, SKILLS_EXT } from "./skills.mjs";
import { renderLadder } from "./render.mjs";
import {
  createProcesses,
  pageEntry,
  LIMIT_NOTE as PROCESS_LIMIT_NOTE,
} from "./processes.mjs";
import { createCommons, layout, LIMITS as COMMONS_LIMITS } from "./commons.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
export const DEFAULT_SKILL_DIR = path.resolve(here, "../skill/l4-notebook");
// Newest first. 2024-11-05 is kept because a client that asks for it and is answered with a newer version may hang up.
export const SUPPORTED_PROTOCOLS = [
  "2026-07-28",
  "2025-11-25",
  "2025-06-18",
  "2025-03-26",
  "2024-11-05",
];
const SERVER_INFO = { name: "l4-notebook", version: "0.0.2-spike" };
const INSTRUCTIONS =
  "The L4 Notebook: L4 that a lawyer is editing in their browser at the same time, with a logic map of each rule. Load the l4-notebook skill, or call get_guide once, before anything else.";
const FIRST = "Call get_guide first if you have not in this conversation. ";
const MAX_DIAG_TEXT = 8000;

const RO = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: false,
};
const actor = {
  type: "string",
  description: "Who is calling: leave it out when you are Claude.",
};
const notebook = {
  type: "string",
  description:
    "The notebook code, like abcd-efgh-jkmn: the one shown on the person's notebook page, or the one new_notebook returned.",
};
const BASE_TOOLS = [
  {
    name: "get_guide",
    annotations: { ...RO, title: "How to write L4 and use this notebook" },
    description:
      "How to draft L4 from English (with checked examples) and how to read and edit this notebook safely while the person edits it too. Call this once, before any other tool, unless the l4-notebook skill is already loaded.",
    inputSchema: {
      type: "object",
      properties: {},
      additionalProperties: false,
    },
  },
  {
    name: "read",
    annotations: { ...RO, title: "Read the notebook" },
    description:
      FIRST +
      "Returns the notebook: its version, its cells in order ({id, text}), where the person is working (selection), and the latest changes with who made them. Pass since_version to get only {unchanged:true} when nothing has changed.",
    inputSchema: {
      type: "object",
      properties: { since_version: { type: "integer", minimum: 0 }, actor },
      additionalProperties: false,
    },
  },
  {
    name: "edit",
    annotations: {
      readOnlyHint: false,
      destructiveHint: true,
      idempotentHint: false,
      openWorldHint: false,
      title: "Edit the notebook",
    },
    description:
      FIRST +
      'Applies a batch of ops all-or-nothing. base_version is the version you last read. ops: {op:"replace",cell,text} | {op:"edit",cell,old_text,new_text} (old_text must occur exactly once in the cell) | {op:"insert",after,text,id?} (after = a cell id, or null for the start) | {op:"delete",cell}. If a cell you touch changed since base_version, NOTHING is applied and the reply carries the current notebook: re-read and redo the edit on the new text.',
    inputSchema: {
      type: "object",
      required: ["base_version", "ops"],
      additionalProperties: false,
      properties: {
        base_version: { type: "integer", minimum: 0 },
        ops: {
          type: "array",
          minItems: 1,
          items: {
            type: "object",
            required: ["op"],
            properties: {
              op: {
                type: "string",
                enum: ["replace", "edit", "insert", "delete"],
              },
              cell: { type: "string" },
              after: { type: ["string", "null"] },
              id: { type: "string" },
              text: { type: "string" },
              old_text: { type: "string" },
              new_text: { type: "string" },
            },
          },
        },
        actor,
      },
    },
  },
  {
    name: "check",
    annotations: { ...RO, title: "Type-check the notebook" },
    description:
      FIRST +
      "Type-checks the whole notebook as one L4 file with the real L4 engine. Returns the version it checked and every diagnostic with its cell, line and message. An empty list means it type-checks, NOT that it says what the law says.",
    inputSchema: {
      type: "object",
      properties: { actor },
      additionalProperties: false,
    },
  },
  {
    name: "run",
    annotations: { ...RO, title: "Run the #EVAL and #ASSERT lines" },
    description:
      FIRST +
      "Evaluates every #EVAL and #ASSERT line in the notebook and returns each result with its cell and line. A rule that never finishes is stopped after 20 seconds.",
    inputSchema: {
      type: "object",
      properties: { actor },
      additionalProperties: false,
    },
  },
  {
    name: "draw",
    annotations: { ...RO, title: "Logic map of a function" },
    description:
      FIRST +
      "The logic maps (ladder diagrams) the person sees. With no function: lists the functions that have a map. With function: returns that map's structure (its boxes and how they connect).",
    inputSchema: {
      type: "object",
      properties: {
        function: { type: "string" },
        svg: {
          type: "boolean",
          description: "Used by the browser page; Claude does not need it.",
        },
        actor,
      },
      additionalProperties: false,
    },
  },
  {
    name: "set_selection",
    annotations: {
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
      title: "Say where the person is working",
    },
    description:
      "Used by the browser page to say which cell and lines the person has selected. Claude does not need to call this.",
    inputSchema: {
      type: "object",
      properties: {
        cell: { type: ["string", "null"] },
        line_from: { type: "integer" },
        line_to: { type: "integer" },
        actor,
      },
      additionalProperties: false,
    },
  },
  {
    name: "probe_limits",
    annotations: { ...RO, title: "Spike only: measure tool-call limits" },
    description:
      "SPIKE ONLY, for measuring this client's limits: waits `seconds`, then returns a text of exactly `bytes` characters that ends with END-OF-PROBE-<bytes>. Report whether you received that end marker. Call it only when the person asks you to measure limits.",
    inputSchema: {
      type: "object",
      required: ["bytes", "seconds"],
      additionalProperties: false,
      properties: {
        bytes: { type: "integer", minimum: 0, maximum: 20000000 },
        seconds: { type: "number", minimum: 0, maximum: 600 },
      },
    },
  },
];
const NEW_NOTEBOOK = {
  name: "new_notebook",
  annotations: {
    readOnlyHint: false,
    destructiveHint: false,
    idempotentHint: false,
    openWorldHint: false,
    title: "Start a new notebook",
  },
  description:
    FIRST +
    "Starts a new, empty notebook and returns its code and the link the person opens in their browser to see it, edit it and see its logic maps. Give the person the link. Use this only when the person has no notebook yet; if they have one, ask for the code shown on their page.",
  inputSchema: {
    type: "object",
    properties: {
      text: { type: "string", description: "Optional L4 for the first cell." },
    },
    additionalProperties: false,
  },
};
// legalese/commons: the server fetches an encoding itself, so its text does not pass through Claude.
const commonsRef = {
  type: "string",
  description:
    "A branch of legalese/commons (default main), a tag, or a commit id.",
};
const commonsL4 = {
  type: "string",
  description:
    "The path of one .l4 file inside legalese/commons, like subjects/sg/protection-from-harassment-act-2014/encodings/ladders-sonnet-5.5/pha-s3-tests.l4.",
};
const COMMONS_RO = {
  readOnlyHint: true,
  destructiveHint: false,
  idempotentHint: true,
  openWorldHint: true,
};
const READ_COMMONS = {
  name: "read_commons",
  annotations: { ...COMMONS_RO, title: "Read a file from commons" },
  description:
    FIRST +
    `Reads one small text file (up to ${COMMONS_LIMITS.readBytes / 1024} KB) from legalese/commons, the public library of laws encoded in L4, at one commit: a subject's subject.json or SOURCE-LICENSE.md, or an encoding's encoding.json (its modules and tests name the encoding's .l4 files) or NOTES.md. Folders cannot be listed. Returns the commit it read.`,
  inputSchema: {
    type: "object",
    required: ["path"],
    additionalProperties: false,
    properties: {
      path: {
        type: "string",
        description:
          "A path inside legalese/commons, like subjects/sg/protection-from-harassment-act-2014/subject.json.",
      },
      ref: commonsRef,
    },
  },
};
const OPEN_WHAT =
  "Brings an L4 encoding from legalese/commons into the notebook without you sending its text: give the path of one .l4 file. The server fetches it and every file it imports from its folder, all at one commit, and adds them one cell per file (cell ids from the file names; line n of a cell is line n of the file), each after the files it imports, after a first cell that names the subject, the encoding, the commit, its status and the licence of the legal text it quotes. Then it type-checks the notebook. A file already in the notebook is not added twice. Tell the person what it opened and its status, and do not restyle it unless they ask.";
const OPEN_ONE = {
  name: "open_from_commons",
  annotations: {
    readOnlyHint: false,
    destructiveHint: false,
    idempotentHint: false,
    openWorldHint: true,
    title: "Open an encoding from commons",
  },
  description:
    FIRST +
    OPEN_WHAT +
    " The cells go at the end of the notebook (an empty notebook is replaced); base_version is the version you last read.",
  inputSchema: {
    type: "object",
    required: ["path", "base_version"],
    additionalProperties: false,
    properties: {
      path: commonsL4,
      ref: commonsRef,
      base_version: { type: "integer", minimum: 0 },
      actor,
    },
  },
};
const OPEN_MANY = {
  ...OPEN_ONE,
  description:
    FIRST +
    OPEN_WHAT +
    " Without notebook it starts a NEW notebook holding the encoding and returns its link: give the person the link. With notebook and base_version (the version you last read) it adds the cells at the end of that notebook.",
  inputSchema: {
    type: "object",
    required: ["path"],
    additionalProperties: false,
    properties: {
      path: commonsL4,
      ref: commonsRef,
      notebook: {
        ...notebook,
        description:
          "Leave out to start a new notebook; or the code of the notebook to add to.",
      },
      base_version: { type: "integer", minimum: 0 },
      actor,
    },
  },
};

// A server with a drawing engine (PLAY_MCP_DRAW_ENGINE_DIR) offers `draw` a second kind; one without it does not mention it.
const withProcessKind = (t) => ({
  ...t,
  description:
    t.description +
    ' With kind "process": the process graph of a regulative rule (PARTY ... MUST/MAY ... HENCE/LEST), as the compiler draws it. With no function it lists the rules that have one; with function it returns the Graphviz DOT, the same graph as a structure (states and transitions, each with its label), and the build of the engine that drew it. ' +
    PROCESS_LIMIT_NOTE,
  inputSchema: {
    ...t.inputSchema,
    properties: {
      kind: {
        type: "string",
        enum: ["logic_map", "process"],
        description:
          "logic_map (the default): the ladder diagram of a decision function. process: the state graph of a regulative rule.",
      },
      ...t.inputSchema.properties,
    },
  },
});

const NO_NOTEBOOK_ARG = new Set(["get_guide", "probe_limits", "new_notebook"]);
/** The tool list for a mode: with rooms, every notebook tool takes `notebook` (required) and new_notebook exists.
 *  probe_limits (the last of BASE_TOOLS) is offered only when asked for (PLAY_MCP_PROBE_LIMITS=1): ruled 2026-12-04,
 *  "stop offering the connection-test tool". A call to it when it is not offered is refused like any unknown tool. */
export function toolsFor(
  multi,
  withCommons = true,
  probeLimits = false,
  withProcesses = false,
) {
  const commonsTools = withCommons
    ? [multi ? OPEN_MANY : OPEN_ONE, READ_COMMONS]
    : [];
  const probe = probeLimits ? [BASE_TOOLS.at(-1)] : [];
  const base = withProcesses
    ? BASE_TOOLS.map((t) => (t.name === "draw" ? withProcessKind(t) : t))
    : BASE_TOOLS;
  if (!multi) return [...base.slice(0, -1), ...commonsTools, ...probe];
  const withNb = base.map((t) =>
    NO_NOTEBOOK_ARG.has(t.name)
      ? t
      : {
          ...t,
          inputSchema: {
            ...t.inputSchema,
            properties: { notebook, ...t.inputSchema.properties },
            required: ["notebook", ...(t.inputSchema.required || [])],
          },
        },
  );
  return [
    withNb[0],
    NEW_NOTEBOOK,
    ...withNb.slice(1, -1),
    ...commonsTools,
    ...probe,
  ]; // probe_limits takes no notebook
}
export const TOOLS = BASE_TOOLS;

// Every result says resultType 'complete' (the 2026-07-28 shape), as the MCP server seen loading a skill does;
// lists also carry its cache fields. Older clients ignore both.
const ok = (id, result) => ({
  jsonrpc: "2.0",
  id,
  result: { resultType: "complete", ...result },
});
const CACHE = { ttlMs: 300000, cacheScope: "public" };
const err = (id, code, message, data) => ({
  jsonrpc: "2.0",
  id,
  error: { code, message, ...(data ? { data } : {}) },
});
const toolResult = (obj, isError = false) => ({
  content: [{ type: "text", text: JSON.stringify(obj) }],
  structuredContent: obj,
  isError,
});
const textResult = (text) => ({
  content: [{ type: "text", text }],
  isError: false,
});

/**
 * store: from openStore. engineDir: dir with jl4-core.{mjs,wasm}. rendererDir: dir with the ladder renderer's core/ and svg/.
 * drawEngineDir: a SECOND engine, an unstable build that exports l4_state_graph_by_name, used only to draw process graphs
 * (without it there is no Processes block, no `kind: "process"` and nothing else changes). stategraphDir: a copy of the
 * @viz-js/viz package that turns their DOT into SVG (stategraph.mjs), run in a worker thread with a time limit.
 * maxDotBytes and graphvizTimeoutMs: the limits on one graph (stategraph.mjs); drawRate: [calls, window in ms] per address to the
 * drawing engine (processes.mjs); tests change them.
 * skillDirs: skill directories to serve over MCP (default: this package's l4-notebook skill; [] serves none).
 * commons: options for createCommons (tests pass {fetchFn}), or false to offer no commons tools.
 */
export function createServer({
  store,
  rooms,
  publicUrl,
  pageUrl = null,
  engineDir,
  rendererDir,
  drawEngineDir,
  stategraphDir,
  maxDotBytes,
  graphvizTimeoutMs,
  drawRate,
  skillDirs = [DEFAULT_SKILL_DIR],
  log = () => {},
  callLog = null,
  engineTimeoutMs = 20_000,
  commons: commonsOpts = {},
  probeLimits = process.env.PLAY_MCP_PROBE_LIMITS === "1",
}) {
  const engine = engineDir
    ? createEngine(engineDir, { timeoutMs: engineTimeoutMs, log })
    : null;
  const drawEngine = drawEngineDir
    ? createEngine(drawEngineDir, {
        timeoutMs: engineTimeoutMs,
        log,
        versionFiles: ["wasm-version.txt", "version.txt"], // a CI artifact has the second
      })
    : null;
  const E = (fn, args) => {
    if (!engine)
      throw new Error(
        "no L4 engine configured (PLAY_MCP_ENGINE_DIR is not set)",
      );
    return engine.call(fn, args);
  };
  if (!store === !rooms)
    throw new Error(
      "createServer needs exactly one of store (one notebook) or rooms (many)",
    );
  const multi = !!rooms;
  const pageLink = () => (typeof pageUrl === "function" ? pageUrl() : pageUrl);
  const commons = commonsOpts === false ? null : createCommons(commonsOpts);
  const TOOL_LIST = toolsFor(multi, !!commons, probeLimits, !!drawEngine);
  /** The notebook a call is about. */
  const S = (args) => (multi ? rooms.get(args.notebook) : store);
  const viewCache = new Map(); // dir -> {version, value}
  // How many errors the main engine's check found, per notebook version: the page's `view` and the process drawings both
  // need it, and a check of a big notebook takes seconds.
  const errorsCache = new Map(); // dir -> {version, errors}
  const errorCount = async (store, s, text) => {
    const hit = errorsCache.get(store.dir);
    if (hit && hit.version === s.version) return hit.errors;
    const diags = JSON.parse(await E("l4_check", [text]));
    const errors = diags.filter((d) => d.severity === 1).length;
    errorsCache.set(store.dir, { version: s.version, errors });
    return errors;
  };
  const renderer =
    drawEngine && stategraphDir
      ? createRenderer(stategraphDir, { timeoutMs: graphvizTimeoutMs, log })
      : null;
  const processes = createProcesses({
    drawEngine,
    render: renderer ? (dot) => renderer.render(dot) : null,
    errorCount,
    maxDotBytes,
    rate: drawRate,
  });
  const skills = loadSkills(skillDirs);
  log(
    `skills: ${skills.skills.map((s) => s.uri).join(", ") || "none"} (${skills.totalBytes} bytes)`,
  );
  const capabilities = {
    tools: { listChanged: false },
    ...(skills.skills.length
      ? { resources: {}, extensions: { [SKILLS_EXT]: {} } }
      : {}),
  };

  const guideText = () => {
    const dir = skillDirs[0] ?? DEFAULT_SKILL_DIR;
    const { body } = frontmatter(
      fs.readFileSync(path.join(dir, "SKILL.md"), "utf8"),
    );
    const extra = path.join(dir, "l4-guide.md");
    return (
      body +
      (fs.existsSync(extra)
        ? "\n\n# l4-guide.md\n\n" + fs.readFileSync(extra, "utf8")
        : "")
    );
  };

  // LSP-shaped range (0-based) in the stitched file -> {cell, line} (1-based within the cell).
  const where = (spans, range) => {
    if (!range || !range.start) return { cell: null, line: null };
    const at = locate(spans, range.start.line + 1);
    return at
      ? { cell: at.cell, line: at.line, column: range.start.character + 1 }
      : { cell: null, line: range.start.line + 1 };
  };
  const capDiags = (list) => {
    const out = [];
    let n = 0;
    for (const d of list) {
      n += d.message.length;
      if (n > MAX_DIAG_TEXT) {
        out.push({
          cell: null,
          line: null,
          severity: "info",
          message: `${list.length - out.length} more diagnostics not shown; fix these first`,
        });
        break;
      }
      out.push(d);
    }
    return out;
  };

  // draw with kind "process": the state graph of a regulative rule, from the drawing engine. DOT and structure for Claude;
  // the SVG only when asked for (the page gets its drawings from `processes`).
  const strip = (n) => String(n).replaceAll("`", "");
  async function drawProcess(args) {
    if (!processes.available)
      return {
        error:
          "this server has no engine for process graphs (PLAY_MCP_DRAW_ENGINE_DIR is not set)",
        isError: true,
      };
    const { function: fn, svg } = args;
    const store = S(args);
    const s = store.read();
    const base = { version: s.version, kind: "process" };
    let l;
    try {
      l = await processes.list(store, s);
    } catch (e) {
      if (e?.busy || e?.rateLimited)
        return {
          ...base,
          ...(e.busy ? { busy: true } : { rateLimited: true }),
          error: e.message,
          isError: true,
        };
      throw e;
    }
    if (l.errors > 0)
      return {
        ...base,
        error: `the notebook has ${l.errors} error${l.errors === 1 ? "" : "s"}, so no process graph is drawn: call check and fix them first`,
        isError: true,
      };
    const names = l.functions.map((f) => f.function);
    const left =
      l.omitted > 0
        ? ` (${l.omitted} more rules are over the limit of ${names.length} per notebook and are not drawn)`
        : "";
    if (fn === undefined)
      return {
        ...base,
        engine: processes.engineVersion(),
        functions: names,
        ...(l.omitted > 0 ? { omitted: l.omitted, note: left.trim() } : {}),
      };
    const want = names.find((n) => n === fn || strip(n) === strip(fn));
    if (!want)
      return {
        ...base,
        error: `no process graph for ${JSON.stringify(fn)}; rules with one: ${names.join(", ") || "none"}${left}`,
        isError: true,
      };
    let d;
    try {
      d = await processes.draw(store, s, want, { svg: !!svg });
    } catch (e) {
      if (e?.busy || e?.rateLimited)
        return {
          ...base,
          ...(e.busy ? { busy: true } : { rateLimited: true }),
          error: e.message,
          isError: true,
        };
      throw e;
    }
    if (d.error)
      return { ...base, function: want, error: d.error, isError: true };
    return {
      ...base,
      function: want,
      engine: d.engine,
      dot: d.dot,
      structure: d.structure,
      ...(d.structure.states.some((x) => x.dead_end)
        ? { limit: PROCESS_LIMIT_NOTE }
        : {}),
      ...(svg ? { svg: d.svg ?? null, svg_error: d.svgError } : {}),
    };
  }

  const tools = {
    get_guide: () => ({ __text: guideText() }),
    read: (args = {}) => {
      const store = S(args);
      const { since_version } = args;
      const s = store.read();
      if (Number.isInteger(since_version) && since_version === s.version)
        return { unchanged: true, version: s.version };
      return {
        ...view(s),
        recent: s.history.slice(-5),
        ...(multi
          ? {}
          : {
              file: path.join(store.dir, "notebook.l4"),
              ...(pageLink() ? { page: pageLink() } : {}),
            }),
      };
    },
    edit: async (args) =>
      S(args).mutate((s) => {
        const { base_version, ops, actor: who } = args;
        const r = applyBatch(s, base_version, ops, who || "claude");
        if (!r.ok) return { result: { ...r, isError: true } };
        return {
          state: r.state,
          result: {
            ok: true,
            version: r.version,
            changed: r.changed,
            deleted: r.deleted,
          },
        };
      }),
    check: async (args = {}) => {
      const s = S(args).read();
      const { text, spans } = stitch(s.cells);
      const diags = JSON.parse(await E("l4_check", [text]));
      return {
        version: s.version,
        engine: engine.version,
        clean: diags.length === 0,
        errors: diags.filter((d) => d.severity === 1).length,
        warnings: diags.filter((d) => d.severity === 2).length,
        diagnostics: capDiags(
          diags.map((d) => ({
            ...where(spans, d.range),
            severity:
              d.severity === 1
                ? "error"
                : d.severity === 2
                  ? "warning"
                  : "info",
            message: d.message,
          })),
        ),
      };
    },
    run: async (args = {}) => {
      const s = S(args).read();
      const { text, spans } = stitch(s.cells);
      const out = JSON.parse(await E("l4_eval", [text]));
      if (!out.success && out.diagnostics)
        return {
          version: s.version,
          ran: false,
          diagnostics: capDiags(
            out.diagnostics.map((d) => ({
              ...where(spans, d.range),
              message: d.message,
            })),
          ),
        };
      return {
        version: s.version,
        ran: true,
        results: (out.results || []).map((r) => ({
          ...where(spans, r.range),
          result: r.result,
          success: r.success,
        })),
      };
    },
    draw: async (args = {}) => {
      const { function: fn, svg, kind } = args;
      if (kind !== undefined && kind !== "logic_map" && kind !== "process")
        return {
          error: `kind must be "logic_map" or "process", not ${JSON.stringify(kind)}`,
          isError: true,
        };
      if (kind === "process") return drawProcess(args);
      const s = S(args).read();
      const { text } = stitch(s.cells);
      const uri = "file:///notebook.l4";
      const lenses = JSON.parse(
        await E("l4_code_lenses", [text, uri, s.version]),
      );
      const names = lenses
        .filter((l) => l.command.id === "l4.visualize")
        .map((l) => l.command.arguments[1]);
      if (fn === undefined) return { version: s.version, functions: names };
      const want = names.find(
        (n) => n === fn || n.replaceAll("`", "") === fn.replaceAll("`", ""),
      );
      if (!want)
        return {
          version: s.version,
          error: `no drawable function ${JSON.stringify(fn)}; drawable: ${names.join(", ") || "none"}`,
          isError: true,
        };
      const ladder = JSON.parse(
        await E("l4_visualize_by_name", [text, uri, s.version, want, false]),
      );
      if (svg) {
        if (!ladder.funDecl)
          return {
            version: s.version,
            function: want,
            error: ladder.error || "no map for this function",
            isError: true,
          };
        return {
          version: s.version,
          function: want,
          svg: await renderLadder(rendererDir, ladder.funDecl),
        };
      }
      return { version: s.version, function: want, ladder };
    },
    set_selection: async (args) =>
      S(args).mutate((s) => {
        const { cell, line_from, line_to, actor: who } = args;
        const r = setSelection(
          s,
          cell == null ? null : { cell, line_from, line_to },
          who || "page",
        );
        return r.ok
          ? { state: r.state, result: { ok: true } }
          : { result: { ...r, isError: true } };
      }),
    new_notebook: async ({ text } = {}) => {
      if (!multi)
        return {
          error:
            "this server holds one notebook; use read and edit without a code",
          isError: true,
        };
      if (
        text !== undefined &&
        (typeof text !== "string" || text.length > 100_000)
      )
        return {
          error: "text must be a string of at most 100,000 characters",
          isError: true,
        };
      const code = await rooms.create(text || "");
      const link = `${publicUrl || ""}/n/${code}`;
      return {
        notebook: code,
        link,
        version: 0,
        tell_the_person: `Open ${link} in your browser. You will see the notebook there, can edit it yourself, and will see a logic map of each rule. It is on a test server and is deleted ${rooms.ttlDays} days after the last change, so do not put anything confidential in it.`,
      };
    },
    read_commons: async ({ path: p, ref } = {}) => commons.read(p, ref),
    open_from_commons: async (args = {}) => {
      const { path: p, ref, base_version, actor: who } = args;
      const intoNew =
        multi &&
        (args.notebook === undefined ||
          args.notebook === null ||
          args.notebook === "");
      if (!intoNew && !Number.isInteger(base_version))
        return {
          error: `base_version is required to add an encoding to a notebook: read the notebook, then pass the version you read${multi ? " (or leave out notebook to start a new one)" : ""}`,
          isError: true,
        };
      if (!intoNew) S(args); // a bad notebook code is reported before anything is fetched
      const g = await commons.gather(p, ref); // the network, outside the notebook's lock; throws, loudly, on any missing or oversized file
      let code = null,
        store,
        base = base_version;
      if (intoNew) {
        code = await rooms.create("");
        store = rooms.get(code);
        base = 0;
      } else store = S(args);
      // The layout is computed inside the lock, against the cells as they are now, so ids and "already here" cannot go stale.
      const r = await store.mutate((s) => {
        const plan = layout(g, s.cells);
        if (!plan.header)
          return { result: { ok: true, version: s.version, plan } };
        const empty = s.cells.every((c) => c.text.trim() === "");
        const ops = [];
        let after = s.cells.at(-1).id;
        for (const c of [plan.header, ...plan.cells]) {
          ops.push({ op: "insert", after, id: c.id, text: c.text });
          after = c.id;
        }
        if (empty)
          for (const c of s.cells) ops.push({ op: "delete", cell: c.id });
        const a = applyBatch(s, base, ops, who || "claude");
        return a.ok
          ? { state: a.state, result: { ok: true, version: a.version, plan } }
          : { result: { ...a, plan: undefined } };
      });
      if (!r.ok) return { ...r, isError: true };
      const { plan } = r;
      const link = code ? `${publicUrl || ""}/n/${code}` : null;
      const about = {
        ...(code ? { notebook: code, link } : {}),
        version: r.version,
        commit: g.commit,
        ref: g.ref,
        opened: g.root,
        subject: g.subject,
        encoding: g.encoding,
      };
      if (!plan.header) {
        const other = [
          ...new Set(
            plan.already.map((a) => a.commit).filter((c) => c !== g.commit),
          ),
        ];
        return {
          ...about,
          added: [],
          already_in_notebook: plan.already,
          message: `${g.root} and everything it imports are already in this notebook${other.length ? `, from commit ${other.map((c) => c.slice(0, 12)).join(" and ")}, not ${g.commit.slice(0, 12)}: to change commit, delete those cells and open it again` : ""}; nothing was added`,
        };
      }
      let check;
      try {
        const c = await tools.check(code ? { notebook: code } : args);
        check = {
          version: c.version,
          clean: c.clean,
          errors: c.errors,
          warnings: c.warnings,
          first: c.diagnostics.slice(0, 5),
        };
      } catch (e) {
        check = {
          error: `the check did not finish: ${String(e?.message || e).slice(0, 200)}`,
        };
      }
      const deps = plan.cells.length - 1;
      const what = `${g.root.split("/").pop()}${deps ? ` and the ${deps} file${deps === 1 ? "" : "s"} it imports` : ""}`;
      const from = g.encoding
        ? ` from the ${g.encoding.name} encoding of the ${g.subject.name}${g.encoding.status ? ` (status ${g.encoding.status})` : ""}`
        : g.subject
          ? ` from the ${g.subject.name}`
          : "";
      return {
        ...about,
        header_cell: plan.header.id,
        added: plan.cells.map((c) => ({ cell: c.id, file: c.path })),
        already_in_notebook: plan.already,
        licence: g.licencePath
          ? { file: g.licencePath, ...(g.licence || {}) }
          : null,
        ...(g.encoding?.target && g.encoding.target !== "main"
          ? {
              warning: `this encoding was written for L4 ${g.encoding.target}; the notebook's checker reads main`,
            }
          : {}),
        check,
        tell_the_person:
          `${link ? `Open ${link} in your browser. ` : ""}The notebook now holds ${what}${from}, from legalese/commons at commit ${g.commit.slice(0, 12)}. Its first new cell, ${plan.header.id}, names the source and the licence of the legal text it quotes.` +
          // ruled 2026-12-04: the same notice as new_notebook's, wherever notebooks are deleted (the shared server)
          (multi
            ? ` The notebook is on a test server and is deleted ${rooms.ttlDays} days after the last change, so do not put anything confidential in it.`
            : ""),
      };
    },
    /** Page only (not offered to Claude): diagnostics, #EVAL results and every map as SVG, for one version, cached. */
    view: async (args = {}) => {
      const store = S(args);
      const s = store.read();
      const hit = viewCache.get(store.dir);
      if (hit && hit.version === s.version) return hit.value;
      const { text, spans } = stitch(s.cells);
      const uri = "file:///notebook.l4";
      const diags = JSON.parse(await E("l4_check", [text]));
      errorsCache.set(store.dir, {
        version: s.version,
        errors: diags.filter((d) => d.severity === 1).length,
      });
      const diagnostics = capDiags(
        diags.map((d) => ({
          ...where(spans, d.range),
          severity:
            d.severity === 1 ? "error" : d.severity === 2 ? "warning" : "info",
          message: d.message,
        })),
      );
      const maps = [],
        results = [];
      if (!diags.some((d) => d.severity === 1)) {
        const ev = JSON.parse(await E("l4_eval", [text]));
        for (const r of ev.results || [])
          results.push({
            ...where(spans, r.range),
            result: r.result,
            success: r.success,
          });
        const lenses = JSON.parse(
          await E("l4_code_lenses", [text, uri, s.version]),
        );
        for (const l of lenses.filter((x) => x.command.id === "l4.visualize")) {
          const name = l.command.arguments[1];
          const lad = JSON.parse(
            await E("l4_visualize_by_name", [
              text,
              uri,
              s.version,
              name,
              false,
            ]),
          );
          let svg = null,
            error = null;
          if (lad.funDecl) {
            try {
              svg = await renderLadder(rendererDir, lad.funDecl);
            } catch (e) {
              error = String(e.message || e);
            }
          } else error = lad.error || "no map";
          maps.push({
            function: name,
            cell: where(spans, {
              start: {
                line: (l.range?.startLineNumber ?? 1) - 1,
                character: 0,
              },
            }).cell,
            svg,
            error,
          });
        }
      }
      const value = {
        version: s.version,
        clean: diags.length === 0,
        diagnostics,
        results,
        maps,
      };
      viewCache.set(store.dir, { version: s.version, value });
      return value;
    },
    /**
     * Page only (not offered to Claude): the Processes block. Without a drawing engine: {available:false}, and the page shows
     * no block. {list:true} gives the rules that have a process graph; {function} draws one; neither draws them all
     * (one engine call each). Drawn from the notebook as the server holds it, and only when the main check has no errors.
     */
    processes: async (args = {}) => {
      if (!processes.available) return { available: false };
      if (!args.list && args.function === undefined)
        return {
          available: true,
          error:
            "processes needs list or function: there is no call that draws every rule at once",
          isError: true,
        };
      const store = S(args);
      const s = store.read();
      try {
        const l = await processes.list(store, s);
        const base = {
          available: true,
          version: s.version,
          engine: processes.engineVersion(),
          errors: l.errors,
          omitted: l.omitted,
        };
        if (l.errors > 0) return { ...base, functions: [], processes: [] };
        if (args.list) return { ...base, functions: l.functions };
        const f = l.functions.find((x) => x.function === args.function);
        if (!f)
          return {
            ...base,
            functions: l.functions,
            error: `no process graph for ${JSON.stringify(args.function)}`,
            isError: true,
          };
        const d = await processes.draw(store, s, f.function, { svg: true });
        return {
          ...base,
          functions: l.functions,
          processes: [pageEntry(f, d)],
        };
      } catch (e) {
        // The drawing engine has its hands full: the page waits and asks again, and does not show this as a figure's error.
        if (e?.busy || e?.rateLimited)
          return {
            available: true,
            ...(e.busy ? { busy: true } : { rateLimited: true }),
            error: e.message,
            isError: true,
          };
        throw e;
      }
    },
    probe_limits: async ({ bytes, seconds }) => {
      if (multi && (bytes > 4_000_000 || seconds > 300))
        return {
          error:
            "on this shared server probe_limits stops at 4,000,000 bytes and 300 seconds",
          isError: true,
        };
      await new Promise((r) => setTimeout(r, Math.round(seconds * 1000)));
      // Starts and ends with a marker, so the receiver can say whether it saw the whole text (a cut loses the END marker).
      const head = `probe ${bytes} bytes after ${seconds}s: `,
        tail = ` END-OF-PROBE-${bytes}`;
      if (bytes <= head.length + tail.length)
        return { __text: "x".repeat(bytes) };
      return {
        __text: head + "x".repeat(bytes - head.length - tail.length) + tail,
      };
    },
  };

  /** Handle one JSON-RPC message. Returns a response object, or null for a notification. */
  async function handleRpc(msg, transport) {
    if (!msg || typeof msg !== "object" || msg.jsonrpc !== "2.0")
      return err(msg?.id ?? null, -32600, "not a JSON-RPC 2.0 request");
    const { id, method, params = {} } = msg;
    const isNote = id === undefined;
    try {
      switch (method) {
        case "initialize": {
          const asked = params.protocolVersion;
          const protocolVersion = SUPPORTED_PROTOCOLS.includes(asked)
            ? asked
            : SUPPORTED_PROTOCOLS[0];
          log(
            `initialize from ${JSON.stringify(params.clientInfo)} asking ${asked}, answering ${protocolVersion} (${transport})`,
          );
          callLog?.({
            method,
            transport,
            client: params.clientInfo,
            asked,
            answered: protocolVersion,
          });
          return ok(id, {
            protocolVersion,
            serverInfo: SERVER_INFO,
            capabilities,
            instructions: INSTRUCTIONS,
          });
        }
        case "server/discover": // the 2026-07-28 stateless handshake
          callLog?.({ method, transport, meta: params._meta });
          return ok(id, {
            resultType: "complete",
            supportedVersions: SUPPORTED_PROTOCOLS,
            capabilities,
            instructions: INSTRUCTIONS,
            _meta: { "io.modelcontextprotocol/serverInfo": SERVER_INFO },
          });
        case "ping":
          return isNote ? null : ok(id, {});
        case "tools/list":
          return ok(id, { ...CACHE, tools: TOOL_LIST });
        case "prompts/list":
          return ok(id, { ...CACHE, prompts: [] });
        case "resources/templates/list":
          return ok(id, { ...CACHE, resourceTemplates: [] });
        case "resources/list":
          return ok(id, {
            ...CACHE,
            resources: [...skills.files.keys()].map((uri) => ({
              uri,
              name: uri.split("/").pop(),
              mimeType: skills.files.get(uri).mimeType,
            })),
          });
        case "resources/read": {
          const f = skills.files.get(params.uri);
          callLog?.({ method, transport, uri: params.uri, found: !!f });
          if (!f)
            return err(id, -32602, "Resource not found", {
              uri: String(params.uri).slice(0, 120),
            });
          return ok(id, {
            ...CACHE,
            contents: [{ uri: params.uri, mimeType: f.mimeType, text: f.text }],
          });
        }
        case "skills/list":
          callLog?.({ method, transport });
          return ok(id, { ...CACHE, skills: skills.skills });
        case "skills/get": {
          const s = skills.skills.find((k) => k.uri === params.uri);
          callLog?.({ method, transport, uri: params.uri, found: !!s });
          return s
            ? ok(id, { ...CACHE, skill: s })
            : err(id, -32602, "Unknown skill", {
                uri: String(params.uri).slice(0, 120),
              });
        }
        case "tools/call": {
          const name = params.name,
            args = params.arguments || {};
          const t0 = performance.now();
          if (!TOOL_LIST.some((t) => t.name === name))
            return ok(
              id,
              toolResult(
                { error: `unknown tool ${JSON.stringify(name)}` },
                true,
              ),
            );
          let out,
            failed = false;
          try {
            out = await tools[name](args);
          } catch (e) {
            failed = true;
            out = { error: String((e && e.message) || e) };
          }
          let res;
          if (out && typeof out.__text === "string")
            res = textResult(out.__text);
          else {
            const isError = failed || out?.isError === true;
            if (out && "isError" in out) delete out.isError;
            res = toolResult(out, isError);
          }
          callLog?.({
            method,
            transport,
            tool: name,
            ms: Math.round(performance.now() - t0),
            argBytes: JSON.stringify(args).length,
            resultBytes: res.content[0].text.length,
            isError: res.isError,
            version: out?.version,
            conflict: out?.conflict || undefined,
            actor: args.actor,
          });
          return ok(id, res);
        }
        default:
          if (isNote) {
            callLog?.({ method, transport, note: true });
            return null;
          } // notifications/initialized, notifications/cancelled, ...
          callLog?.({ method, transport, unknown: true });
          return err(id, -32601, `method not found: ${method}`);
      }
    } catch (e) {
      log(`error in ${method}: ${(e && e.stack) || e}`);
      return isNote ? null : err(id, -32603, String((e && e.message) || e));
    }
  }
  /** The page's own door: the same tools by name (plus view), JSON in and out, no JSON-RPC. */
  const PAGE_TOOLS = new Set([
    "read",
    "edit",
    "set_selection",
    "view",
    "new_notebook",
    "draw",
    "processes",
  ]);
  async function handlePage(name, args) {
    if (!PAGE_TOOLS.has(name))
      return { status: 404, body: { error: `no page call ${name}` } };
    const t0 = performance.now();
    let out,
      failed = false;
    try {
      out = await tools[name]({ ...args, actor: "page" });
    } catch (e) {
      failed = true;
      out = { error: String((e && e.message) || e) };
    }
    const isError = failed || out?.isError === true;
    if (out && "isError" in out) {
      out = { ...out };
      delete out.isError;
    }
    callLog?.({
      method: "page",
      tool: name,
      ms: Math.round(performance.now() - t0),
      isError,
      version: out?.version,
      conflict: out?.conflict || undefined,
      notebook: args.notebook,
    });
    // An address that has used up its share of the drawing engine is answered 429, whichever route it came by.
    return {
      status: out?.rateLimited ? 429 : 200,
      body: { ...out, isError },
    };
  }
  return {
    handleRpc,
    handlePage,
    tools,
    multi,
    close: () =>
      Promise.all([engine?.close(), drawEngine?.close(), renderer?.close()]),
  };
}

/** Append-only JSON-lines call log, one line per call, beside the notebook. */
export function fileCallLog(dir) {
  const file = path.join(dir, "calls.jsonl");
  return (rec) => {
    try {
      fs.appendFileSync(
        file,
        JSON.stringify({
          at: new Date().toISOString(),
          pid: process.pid,
          ...rec,
        }) + "\n",
      );
    } catch {
      /* logging must never break a call */
    }
  };
}
