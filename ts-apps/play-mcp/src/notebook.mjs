// The notebook core of the Play-MCP spike: pure functions over a plain state object, no I/O.
//
// A notebook is an ordered list of cells {id, text, rev}. `rev` is the notebook version at which the cell last changed.
// The notebook has ONE version, bumped once per accepted batch of edits.
//
// Concurrency rule (the "version pin"):
//   A batch carries base_version, the version the editor last saw.
//   If base_version is behind, the batch is still accepted when every cell it touches is unchanged since base_version
//   (cell.rev <= base_version): edits to DIFFERENT cells merge.
//   If any touched cell changed (or was deleted) since, nothing is applied and the reply is a conflict that carries the current notebook.
//   A batch is all-or-nothing: one bad op rejects the whole batch and leaves the state untouched.
//
// Loud failures only: every refusal says which op, which cell and why.

export const MAX_HISTORY = 50;

export function newState() {
  return {
    version: 0,
    nextId: 2,
    cells: [{ id: "c1", text: "", rev: 0 }],
    selection: null,
    history: [],
  };
}

/** The one file the engine checks: cell bodies in order, one blank line between, a final newline. */
export function stitch(cells) {
  const spans = [];
  const parts = [];
  let line = 1;
  for (const c of cells) {
    const body = c.text.replace(/\s+$/, "");
    if (body === "") {
      spans.push({ id: c.id, firstLine: line, lastLine: line - 1 });
      continue;
    }
    const n = body.split("\n").length;
    spans.push({ id: c.id, firstLine: line, lastLine: line + n - 1 });
    parts.push(body);
    line += n + 1; // the blank separator line
  }
  return { text: parts.length ? parts.join("\n\n") + "\n" : "", spans };
}

/** Which cell holds stitched line `line` (1-based), and the line within that cell. null for a separator line. */
export function locate(spans, line) {
  for (const s of spans)
    if (line >= s.firstLine && line <= s.lastLine)
      return { cell: s.id, line: line - s.firstLine + 1 };
  return null;
}

const clone = (s) => structuredClone(s);

function fail(code, message, extra = {}) {
  return { ok: false, conflict: false, code, message, ...extra };
}

function view(state) {
  return {
    version: state.version,
    cells: state.cells.map(({ id, text, rev }) => ({ id, text, rev })),
    selection: state.selection,
  };
}
export { view };

/**
 * Apply a batch of ops. Returns {ok:true, state, version, changed} (the NEW state) or {ok:false, ...} with the state untouched.
 * ops: {op:'replace', cell, text} | {op:'edit', cell, old_text, new_text} | {op:'insert', after, id?, text} | {op:'delete', cell}
 *   insert.after is a cell id, or null for the start of the notebook.
 *   edit.old_text must occur exactly once in the cell.
 */
export function applyBatch(
  state,
  baseVersion,
  ops,
  actor = "unknown",
  now = new Date().toISOString(),
) {
  if (
    !Number.isInteger(baseVersion) ||
    baseVersion < 0 ||
    baseVersion > state.version
  )
    return fail(
      "bad_base",
      `base_version must be an integer from 0 to ${state.version}; got ${JSON.stringify(baseVersion)}`,
    );
  if (!Array.isArray(ops) || ops.length === 0)
    return fail("no_ops", "ops must be a non-empty array");

  const before = new Map(state.cells.map((c) => [c.id, c]));
  const draft = clone(state);
  const created = new Set();
  const touched = new Set();
  const changed = new Set();
  const gone = new Set();

  const need = (opIx, id, role) => {
    if (typeof id !== "string")
      return fail("bad_op", `op ${opIx}: ${role} must be a cell id (a string)`);
    if (created.has(id)) return null;
    if (gone.has(id))
      return fail(
        "bad_op",
        `op ${opIx}: cell ${id} was deleted earlier in this batch`,
      );
    if (!before.has(id)) {
      // A cell that was deleted since the editor last read is a conflict; an id that never existed is the caller's mistake.
      // (History is capped, so a long-ago deletion reads as a mistake: the message still names the real cell ids.)
      if (state.history.some((h) => h.deleted && h.deleted.includes(id)))
        return {
          ok: false,
          conflict: true,
          code: "cell_gone",
          cells: [id],
          current: view(state),
          message: `op ${opIx}: cell ${id} was deleted; the notebook is now at version ${state.version}. Nothing was applied.`,
        };
      return fail(
        "unknown_cell",
        `op ${opIx}: there is no cell ${JSON.stringify(id)}; the cells are ${state.cells.map((c) => c.id).join(", ")}`,
      );
    }
    return null;
  };

  for (let i = 0; i < ops.length; i++) {
    const o = ops[i];
    if (!o || typeof o !== "object")
      return fail("bad_op", `op ${i}: not an object`);
    const find = (id) => draft.cells.find((c) => c.id === id);
    switch (o.op) {
      case "replace": {
        const e = need(i, o.cell, "cell");
        if (e) return e;
        if (typeof o.text !== "string")
          return fail("bad_op", `op ${i}: replace needs text (a string)`);
        if (!created.has(o.cell)) touched.add(o.cell);
        find(o.cell).text = o.text;
        changed.add(o.cell);
        break;
      }
      case "edit": {
        const e = need(i, o.cell, "cell");
        if (e) return e;
        if (
          typeof o.old_text !== "string" ||
          o.old_text === "" ||
          typeof o.new_text !== "string"
        )
          return fail(
            "bad_op",
            `op ${i}: edit needs old_text (non-empty) and new_text (strings)`,
          );
        const cell = find(o.cell);
        const first = cell.text.indexOf(o.old_text);
        if (first < 0)
          return fail(
            "no_match",
            `op ${i}: old_text does not occur in cell ${o.cell}`,
            { cell: o.cell, op: i },
          );
        if (cell.text.indexOf(o.old_text, first + 1) >= 0)
          return fail(
            "ambiguous",
            `op ${i}: old_text occurs more than once in cell ${o.cell}; include more context`,
            { cell: o.cell, op: i },
          );
        if (!created.has(o.cell)) touched.add(o.cell);
        cell.text =
          cell.text.slice(0, first) +
          o.new_text +
          cell.text.slice(first + o.old_text.length);
        changed.add(o.cell);
        break;
      }
      case "insert": {
        if (typeof o.text !== "string")
          return fail("bad_op", `op ${i}: insert needs text (a string)`);
        let at = 0;
        if (o.after !== null && o.after !== undefined) {
          const e = need(i, o.after, "after");
          if (e) return e;
          at = draft.cells.findIndex((c) => c.id === o.after) + 1;
        }
        let id = o.id;
        if (id === undefined) {
          // Skip ids already taken by a caller-chosen id, so a generated id never collides.
          do {
            id = `c${draft.nextId++}`;
          } while (draft.cells.some((c) => c.id === id) || gone.has(id));
        } else if (typeof id !== "string" || !/^[A-Za-z0-9_-]{1,32}$/.test(id))
          return fail("bad_op", `op ${i}: id must match [A-Za-z0-9_-]{1,32}`);
        if (draft.cells.some((c) => c.id === id) || gone.has(id))
          return fail("bad_op", `op ${i}: id ${id} is already in use`);
        draft.cells.splice(at, 0, { id, text: o.text, rev: 0 });
        created.add(id);
        changed.add(id);
        break;
      }
      case "delete": {
        const e = need(i, o.cell, "cell");
        if (e) return e;
        if (draft.cells.length === 1)
          return fail(
            "last_cell",
            `op ${i}: cannot delete the only cell; replace its text with an empty string instead`,
          );
        if (!created.has(o.cell)) touched.add(o.cell);
        draft.cells = draft.cells.filter((c) => c.id !== o.cell);
        gone.add(o.cell);
        created.delete(o.cell);
        changed.delete(o.cell);
        break;
      }
      default:
        return fail(
          "bad_op",
          `op ${i}: unknown op ${JSON.stringify(o.op)}; use replace, edit, insert or delete`,
        );
    }
  }

  // The pin: every cell this batch touched must be unchanged since base_version.
  const stale = [...touched].filter((id) => before.get(id).rev > baseVersion);
  if (stale.length)
    return {
      ok: false,
      conflict: true,
      code: "cell_changed",
      cells: stale,
      base_version: baseVersion,
      current: view(state),
      message: `cell(s) ${stale.join(", ")} changed since version ${baseVersion}; the notebook is now at version ${state.version}. Nothing was applied. Re-read, then redo the edit on the current text.`,
    };

  draft.version = state.version + 1;
  for (const c of draft.cells) if (changed.has(c.id)) c.rev = draft.version;
  if (
    draft.selection &&
    !draft.cells.some((c) => c.id === draft.selection.cell)
  )
    draft.selection = null;
  draft.history.push({
    version: draft.version,
    actor,
    at: now,
    changed: [...changed],
    deleted: [...gone],
  });
  if (draft.history.length > MAX_HISTORY)
    draft.history.splice(0, draft.history.length - MAX_HISTORY);
  return {
    ok: true,
    state: draft,
    version: draft.version,
    changed: [...changed],
    deleted: [...gone],
  };
}

/** Where the person is working; does NOT bump the version (a cursor move must never conflict with an edit). */
export function setSelection(
  state,
  sel,
  actor,
  now = new Date().toISOString(),
) {
  const draft = clone(state);
  if (sel === null) {
    draft.selection = null;
    return { ok: true, state: draft };
  }
  if (
    !sel ||
    typeof sel.cell !== "string" ||
    !draft.cells.some((c) => c.id === sel.cell)
  )
    return fail(
      "bad_selection",
      `selection.cell must name an existing cell; got ${JSON.stringify(sel && sel.cell)}`,
    );
  const num = (v) => (Number.isInteger(v) && v >= 1 ? v : null);
  draft.selection = {
    cell: sel.cell,
    line_from: num(sel.line_from),
    line_to: num(sel.line_to),
    actor,
    at: now,
  };
  return { ok: true, state: draft };
}
