import test from "node:test";
import assert from "node:assert/strict";
import {
  newState,
  applyBatch,
  stitch,
  locate,
  setSelection,
} from "../src/notebook.mjs";

// Build a notebook with cells a, b, c at version 3 (a: rev 1, b: rev 2, c: rev 3).
function three() {
  let s = newState();
  let r = applyBatch(s, 0, [{ op: "replace", cell: "c1", text: "A" }], "t");
  s = r.state;
  r = applyBatch(
    s,
    1,
    [{ op: "insert", after: "c1", id: "b", text: "B" }],
    "t",
  );
  s = r.state;
  r = applyBatch(s, 2, [{ op: "insert", after: "b", id: "c", text: "C" }], "t");
  s = r.state;
  return s;
}
const text = (s, id) => s.cells.find((c) => c.id === id).text;

test("a fresh notebook has one empty cell at version 0", () => {
  const s = newState();
  assert.equal(s.version, 0);
  assert.equal(s.cells.length, 1);
  assert.equal(s.cells[0].text, "");
});

test("an accepted batch bumps the version once and stamps only the changed cells", () => {
  const s = three();
  assert.equal(s.version, 3);
  assert.deepEqual(
    s.cells.map((c) => [c.id, c.rev]),
    [
      ["c1", 1],
      ["b", 2],
      ["c", 3],
    ],
  );
});

test("stale base, DIFFERENT cells: merges", () => {
  const s = three(); // at version 3
  const r = applyBatch(
    s,
    1,
    [{ op: "replace", cell: "c", text: "C2" }],
    "claude",
  ); // based on version 1: c1 has rev 1 (<=1), c has rev 3 (>1)
  assert.equal(r.ok, false);
  assert.equal(r.conflict, true); // c changed at 3, so this one IS a conflict
  const r2 = applyBatch(
    s,
    2,
    [{ op: "replace", cell: "b", text: "B2" }],
    "claude",
  ); // b has rev 2 <= base 2
  assert.equal(r2.ok, true);
  assert.equal(r2.version, 4);
  assert.equal(text(r2.state, "b"), "B2");
  assert.equal(text(r2.state, "c"), "C");
});

test("stale base, SAME cell: conflict, nothing applied, the current notebook comes back", () => {
  const s = three();
  const r = applyBatch(
    s,
    2,
    [{ op: "replace", cell: "c", text: "mine" }],
    "claude",
  );
  assert.equal(r.ok, false);
  assert.equal(r.conflict, true);
  assert.equal(r.code, "cell_changed");
  assert.deepEqual(r.cells, ["c"]);
  assert.equal(r.current.version, 3);
  assert.equal(text(r.current, "c"), "C");
  assert.equal(text(s, "c"), "C"); // the input state is untouched
});

test("all-or-nothing: a good op followed by a bad op applies neither", () => {
  const s = three();
  const r = applyBatch(
    s,
    3,
    [
      { op: "replace", cell: "b", text: "X" },
      { op: "edit", cell: "c", old_text: "nope", new_text: "y" },
    ],
    "claude",
  );
  assert.equal(r.ok, false);
  assert.equal(r.code, "no_match");
  assert.equal(text(s, "b"), "B");
});

test("edit needs exactly one match", () => {
  let s = three();
  s = applyBatch(
    s,
    3,
    [{ op: "replace", cell: "b", text: "aa bb aa" }],
    "t",
  ).state;
  assert.equal(
    applyBatch(
      s,
      4,
      [{ op: "edit", cell: "b", old_text: "aa", new_text: "z" }],
      "t",
    ).code,
    "ambiguous",
  );
  const r = applyBatch(
    s,
    4,
    [{ op: "edit", cell: "b", old_text: "bb", new_text: "z" }],
    "t",
  );
  assert.equal(r.ok, true);
  assert.equal(text(r.state, "b"), "aa z aa");
});

test("a deleted cell is a conflict; an id that never existed is a plain error", () => {
  let s = three();
  s = applyBatch(s, 3, [{ op: "delete", cell: "b" }], "t").state; // version 4
  const gone = applyBatch(
    s,
    3,
    [{ op: "replace", cell: "b", text: "x" }],
    "claude",
  );
  assert.equal(gone.conflict, true);
  assert.equal(gone.code, "cell_gone");
  const typo = applyBatch(
    s,
    4,
    [{ op: "replace", cell: "zzz", text: "x" }],
    "claude",
  );
  assert.equal(typo.conflict, false);
  assert.equal(typo.code, "unknown_cell");
});

test("insert after a cell that is unchanged since base merges even when other cells changed", () => {
  const s = three();
  const r = applyBatch(
    s,
    1,
    [{ op: "insert", after: "c1", text: "NEW" }],
    "claude",
  ); // c1.rev 1 <= base 1... and insert does not touch content
  assert.equal(r.ok, true);
  assert.equal(r.state.cells.map((c) => c.id).join(), "c1,c2,b,c");
});

test("a generated id skips an id the caller already chose", () => {
  let s = newState();
  s = applyBatch(
    s,
    0,
    [{ op: "insert", after: "c1", id: "c2", text: "mine" }],
    "t",
  ).state; // takes the name the counter is about to issue
  const r = applyBatch(
    s,
    1,
    [{ op: "insert", after: "c2", text: "generated" }],
    "t",
  );
  assert.equal(r.ok, true);
  assert.equal(r.state.cells.map((c) => c.id).join(), "c1,c2,c3");
});

test("ops later in a batch may use cells created earlier in it", () => {
  const s = three();
  const r = applyBatch(
    s,
    3,
    [
      { op: "insert", after: "c", id: "d", text: "D" },
      { op: "edit", cell: "d", old_text: "D", new_text: "DD" },
    ],
    "t",
  );
  assert.equal(r.ok, true);
  assert.equal(text(r.state, "d"), "DD");
});

test("the last cell cannot be deleted; bad bases and empty batches are refused", () => {
  const s = newState();
  assert.equal(
    applyBatch(s, 0, [{ op: "delete", cell: "c1" }], "t").code,
    "last_cell",
  );
  assert.equal(
    applyBatch(s, 5, [{ op: "replace", cell: "c1", text: "x" }], "t").code,
    "bad_base",
  );
  assert.equal(applyBatch(s, 0, [], "t").code, "no_ops");
  assert.equal(applyBatch(s, 0, [{ op: "frobnicate" }], "t").code, "bad_op");
});

test("stitch: bodies joined by one blank line, spans match, locate maps a line back to its cell", () => {
  const cells = [
    { id: "a", text: "l1\nl2\n\n" },
    { id: "e", text: "   " },
    { id: "b", text: "l3" },
  ];
  const { text: t, spans } = stitch(cells);
  assert.equal(t, "l1\nl2\n\nl3\n");
  assert.deepEqual(spans, [
    { id: "a", firstLine: 1, lastLine: 2 },
    { id: "e", firstLine: 4, lastLine: 3 },
    { id: "b", firstLine: 4, lastLine: 4 },
  ]);
  assert.deepEqual(locate(spans, 2), { cell: "a", line: 2 });
  assert.deepEqual(locate(spans, 4), { cell: "b", line: 1 });
  assert.equal(locate(spans, 3), null); // the separator
  assert.equal(stitch([{ id: "x", text: "" }]).text, "");
});

test("selection never bumps the version, and a deleted cell clears it", () => {
  let s = three();
  const r = setSelection(s, { cell: "b", line_from: 1, line_to: 2 }, "page");
  s = r.state;
  assert.equal(s.version, 3);
  assert.equal(s.selection.cell, "b");
  assert.equal(setSelection(s, { cell: "nope" }, "page").code, "bad_selection");
  s = applyBatch(s, 3, [{ op: "delete", cell: "b" }], "t").state;
  assert.equal(s.selection, null);
});

test("a long random interleaving never loses an accepted edit and never lets a stale same-cell edit through", () => {
  // Two editors with their own idea of the base. Model: the notebook is the truth; an accepted edit must show up.
  // mulberry32: a power-of-two LCG has a low bit that just alternates, which made the first draft of this test a strict two-actor rota.
  let s = three();
  let seed = 12345;
  const rnd = (n) => {
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) % n;
  };
  const lastSeen = { claude: s.version, page: s.version };
  let accepted = 0,
    conflicts = 0;
  for (let i = 0; i < 400; i++) {
    const who = rnd(2) ? "claude" : "page";
    const ids = s.cells.map((c) => c.id);
    const id = ids[rnd(ids.length)];
    const marker = `[${who}${i}]`;
    const base = lastSeen[who];
    const r = applyBatch(
      s,
      base,
      [{ op: "replace", cell: id, text: marker }],
      who,
    );
    if (r.ok) {
      s = r.state;
      accepted++;
      lastSeen[who] = s.version;
      assert.equal(text(s, id), marker);
    } else {
      assert.equal(r.conflict, true);
      conflicts++;
      assert.ok(s.cells.find((c) => c.id === id).rev > base);
      lastSeen[who] = r.current.version;
    }
  }
  assert.ok(
    accepted > 50 && conflicts > 50,
    `accepted ${accepted}, conflicts ${conflicts}: the run must exercise both paths`,
  );
});
