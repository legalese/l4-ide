/** The N/A note beside an IMPLIES rule's lamps has its room reserved (DESIGN §25.4, §25.8).
 *
 * When a rule's scope is definitively false the lamps stay dark and a sentence is drawn to
 * the right of them. The layout used to reserve only the 74 px (`COIL_LABEL`) that the words
 * "complies" and "in breach" need, so the sentence ran off the end of the picture, and, with
 * the rule inside an OR or an AND, through the wire or the box that follows it.
 *
 * What is defended here:
 *   - the whole note fits, with exactly the room it needs and a 7 px gap after it (at least
 *     that, top to bottom), whatever the text measurer (the estimator, a wide font, the
 *     character grid) and whichever way the rule is drawn (left to right, top to bottom);
 *   - a picture that draws no note is exactly as wide as it always was (the widths below
 *     were measured on the code before the change), and so is a picture whose note is
 *     narrower than the lamp labels' room;
 *   - the room is reserved when, and only when, a note is drawn: a matrix of readings, each
 *     either drawing a note with exactly that room or drawing none and keeping the old width;
 *   - an OR's exit wire and an AND's next box start after the note, and the character grid
 *     neither outruns the scene nor overwrites the next box.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  layout,
  defaultViewSpec,
  estimateMetrics,
  monoMetrics,
  sceneToAscii,
  PIXEL_GEOMETRY,
  ASCII_GEOMETRY,
  CELL_W,
} from "../src/index.js";
import type {
  Geometry,
  Grounding,
  IRExpr,
  NodeId,
  Orient,
  Scene,
  ScenePrim,
  TextMetrics,
  UBoolValue,
} from "../src/index.js";

const T = "TrueV" as UBoolValue;
const F = "FalseV" as UBoolValue;
const NOTE_SIZE = 11;
// The gap between the lamp and the note, kept again after its last character (decided by
// Claude 2026-12-01, pending Meng's review: the second one; the first was already 7 px).
const NOTE_GAP = 7;
const NOTE_DEFINITE = "N/A — the rule does not reach this case";
const NOTE_ON_READING = "N/A — on this reading of the unanswered facts";

let c = 0;
const nid = () => ++c;
const leaf = (label: string): IRExpr => ({
  $type: "UBoolVar",
  id: nid(),
  label,
  atomId: label,
});
const and = (args: IRExpr[], label?: string): IRExpr => ({
  $type: "And",
  id: nid(),
  args,
  label,
});
const or = (args: IRExpr[], label?: string): IRExpr => ({
  $type: "Or",
  id: nid(),
  args,
  label,
});
const not = (negand: IRExpr): IRExpr => ({
  $type: "Not",
  id: nid(),
  negand,
});

/** A fresh copy of the rule from `implies.test.ts`, with the ids of the four leaves. */
const mkRule = () => {
  const upper = leaf("upper floor");
  const side = leaf("side elevation");
  const glazed = leaf("obscure-glazed");
  const shut = leaf("non-opening");
  const rule: IRExpr = {
    $type: "Implies",
    id: nid(),
    scope: and([upper, side], "A.3 covers"),
    requirement: and([glazed, shut], "A.3 requirement met"),
    seam: "IMPLIES",
  };
  return {
    rule,
    upper: upper.id,
    side: side.id,
    glazed: glazed.id,
    shut: shut.id,
  };
};

interface Cfg {
  name: string;
  tm: TextMetrics;
  k: Geometry;
}
const proportional = (em: number): TextMetrics => ({
  width: (t, s) => Math.max(1, t.length) * s * em,
  lineHeight: (s) => s * 1.4,
});
const CFGS: Cfg[] = [
  { name: "estimator", tm: estimateMetrics, k: PIXEL_GEOMETRY },
  // a font 25% wider than the estimator (a font so narrow that the note is narrower than the
  // room the lamp labels already had is its own test, below)
  { name: "wide font", tm: proportional(0.7), k: PIXEL_GEOMETRY },
  { name: "character grid", tm: monoMetrics(), k: ASCII_GEOMETRY },
];
const EST = CFGS[0]!;
const GRID = CFGS[2]!;

interface Draw {
  vals?: [NodeId, UBoolValue][];
  grounding?: Grounding;
  orient?: Orient;
  showCurrent?: boolean;
}
const draw = (body: IRExpr, cfg: Cfg, o: Draw = {}): Scene =>
  layout(
    { id: nid(), name: "f", params: [], body },
    defaultViewSpec({
      valuation: new Map(o.vals ?? []),
      showCurrent: o.showCurrent ?? true,
      grounding: o.grounding ?? "none",
      orient: o.orient ?? "LR",
    }),
    cfg.tm,
    cfg.k,
  );

type Text = Extract<ScenePrim, { kind: "text" }>;
type Curve = Extract<ScenePrim, { kind: "curve" }>;
type Box = Extract<ScenePrim, { kind: "box" }>;
const notes = (s: Scene): Text[] =>
  s.prims.filter((p): p is Text => p.kind === "text" && p.tag === "note");
const noteOf = (s: Scene): Text => {
  const n = notes(s);
  assert.equal(n.length, 1, "exactly one note");
  return n[0]!;
};
const reachOf = (n: Text, cfg: Cfg) =>
  n.at.x + cfg.tm.width(n.text, n.size ?? 14);
const near = (a: number, b: number, msg?: string) =>
  assert.ok(Math.abs(a - b) < 1e-6, `${msg ?? ""} ${a} vs ${b}`);

/** the two readings that draw a note, as `Draw` options for a rule built by `mkRule` */
const definite = (r: ReturnType<typeof mkRule>): Draw => ({
  vals: [
    [r.upper, F],
    [r.side, T],
  ],
});
const onReading = (r: ReturnType<typeof mkRule>): Draw => ({
  vals: [
    [r.glazed, T],
    [r.shut, T],
  ],
  grounding: "closed",
});
const READINGS = [
  { text: NOTE_DEFINITE, of: definite },
  { text: NOTE_ON_READING, of: onReading },
];

/* ------------------------------------------------------------------ the note fits */

for (const cfg of CFGS)
  for (const reading of READINGS)
    for (const orient of ["LR", "TB"] as const)
      test(`${cfg.name}, ${orient}: "${reading.text.slice(0, 20)}…" fits, with ${orient === "LR" ? "exactly" : "at least"} the room it needs`, () => {
        const r = mkRule();
        const s = draw(r.rule, cfg, { ...reading.of(r), orient });
        const n = noteOf(s);
        assert.equal(n.text, reading.text);
        const need = reachOf(n, cfg) + NOTE_GAP + cfg.k.MARGIN;
        // Top to bottom, the lamps hang off the requirement's out-port, which sits on its
        // last box and not at the right edge of its block, so the note starts left of the
        // column that was reserved and the picture keeps some room to spare (a rule with a
        // seam is not designed for top to bottom yet, DESIGN §28.3). Never less than needed.
        if (orient === "LR")
          near(
            s.size.w,
            need,
            "the scene ends a gap and a margin after the note",
          );
        else
          assert.ok(
            s.size.w >= need - 1e-6,
            `scene ${s.size.w} wide, the note needs ${need}`,
          );
      });

/* ----------------------------------------------- no note, no change (baseline widths) */

// Measured on `unstable` before this change, for the rule above: every reading that draws no
// note. A change that widens a rule which draws no note moves these.
const QUIET: [string, (r: ReturnType<typeof mkRule>) => Draw][] = [
  [
    "scope unknown",
    (r) => ({
      vals: [
        [r.glazed, T],
        [r.shut, T],
      ],
    }),
  ],
  [
    "complies",
    (r) => ({
      vals: [
        [r.upper, T],
        [r.side, T],
        [r.glazed, T],
        [r.shut, T],
      ],
    }),
  ],
  [
    "in breach",
    (r) => ({
      vals: [
        [r.upper, T],
        [r.side, T],
        [r.glazed, T],
        [r.shut, F],
      ],
    }),
  ],
  // the scope is false, but with the current display off no note is drawn
  [
    "scope false, current display off",
    (r) => ({ ...definite(r), showCurrent: false }),
  ],
];
const BASELINE: [Cfg, number, number][] = [
  [EST, 974, 277.2],
  [GRID, 917, 274],
];

test("a rule that draws no note is exactly as wide as it was before", () => {
  for (const [name, of] of QUIET)
    for (const [cfg, w, h] of BASELINE) {
      const r = mkRule();
      const s = draw(r.rule, cfg, of(r));
      assert.deepEqual(notes(s), [], `${name}: no note`);
      near(s.size.w, w, `${name}, ${cfg.name}, width`);
      near(s.size.h, h, `${name}, ${cfg.name}, height`);
    }
});

test("a rule that draws a note is as wide as the quiet one plus what the note needs beyond the lamp labels' room", () => {
  for (const cfg of [EST, GRID]) {
    const quiet = mkRule();
    const q = draw(quiet.rule, cfg, {
      vals: [
        [quiet.glazed, T],
        [quiet.shut, T],
      ],
    });
    const r = mkRule();
    const s = draw(r.rule, cfg, definite(r));
    const n = noteOf(s);
    near(
      s.size.w - q.size.w,
      2 * NOTE_GAP + cfg.tm.width(n.text, n.size ?? 14) - cfg.k.COIL_LABEL,
      cfg.name,
    );
    assert.ok(s.size.w > q.size.w, "wider than the quiet picture");
  }
});

test("a note narrower than the lamp labels' room leaves the width where it was", () => {
  // a font so narrow that the whole sentence is shorter than "complies"'s room
  const cfg: Cfg = {
    name: "tiny font",
    tm: proportional(0.05),
    k: PIXEL_GEOMETRY,
  };
  const quiet = mkRule();
  const q = draw(quiet.rule, cfg, {
    vals: [
      [quiet.glazed, T],
      [quiet.shut, T],
    ],
  });
  const r = mkRule();
  const s = draw(r.rule, cfg, definite(r));
  assert.equal(notes(s).length, 1, "the note is still drawn");
  near(s.size.w, q.size.w, "and the picture is no wider");
});

/* -------------------------- the room is reserved when, and only when, a note is drawn */

test("across every reading, a drawn note has exactly its room and a quiet picture keeps the old width", () => {
  let withNote = 0;
  let quiet = 0;
  for (const grounding of ["none", "closed", "open"] as const)
    for (const showCurrent of [true, false])
      for (const scope of [T, F, undefined])
        for (const req of [T, F, undefined]) {
          const r = mkRule();
          const vals: [NodeId, UBoolValue][] = [];
          if (scope) vals.push([r.upper, scope], [r.side, T]);
          if (req) vals.push([r.glazed, req], [r.shut, T]);
          const s = draw(r.rule, EST, { vals, grounding, showCurrent });
          const where = `${grounding}, current ${showCurrent}, scope ${scope ?? "?"}, requirement ${req ?? "?"}`;
          const ns = notes(s);
          if (ns.length === 0) {
            quiet++;
            near(s.size.w, 974, where);
          } else {
            withNote++;
            assert.equal(ns.length, 1, where);
            const n = ns[0]!;
            near(
              s.size.w,
              reachOf(n, EST) + NOTE_GAP + PIXEL_GEOMETRY.MARGIN,
              where,
            );
          }
        }
  // the matrix reaches both kinds, or it proves nothing
  assert.ok(
    withNote > 0 && quiet > 0,
    `${withNote} with a note, ${quiet} quiet`,
  );
});

/* -------------------------------------------------------------------- nested rules */

test("in an OR, the rung's exit wire starts after the note, not through it", () => {
  for (const reading of READINGS) {
    const r = mkRule();
    const other = leaf("some other route to compliance");
    const s = draw(or([r.rule, other], "any route"), EST, reading.of(r));
    const n = noteOf(s);
    assert.equal(n.text, reading.text);
    // the curves that leave the axis of the rule's own row, to the right of the lamps
    const exits = s.prims.filter(
      (p): p is Curve =>
        p.kind === "curve" &&
        Math.abs(p.from.y - n.at.y) < 1e-6 &&
        p.from.x >= n.at.x,
    );
    assert.ok(exits.length > 0, "the rung has an exit wire");
    for (const e of exits)
      assert.ok(
        e.from.x >= reachOf(n, EST) + NOTE_GAP - 1e-6,
        `exit wire starts at ${e.from.x}, the note ends at ${reachOf(n, EST)}`,
      );
  }
});

test("in an AND, the next box starts after the note, not under it", () => {
  for (const reading of READINGS) {
    const r = mkRule();
    const after = leaf("filed on time");
    const s = draw(and([r.rule, after], "whole rule"), EST, reading.of(r));
    const n = noteOf(s);
    const next = s.prims.find(
      (p): p is Box => p.kind === "box" && p.id === after.id,
    );
    assert.ok(next, "the next box is drawn");
    assert.ok(
      next.rect.x >= reachOf(n, EST) + NOTE_GAP - 1e-6,
      `next box at ${next.rect.x}, the note ends at ${reachOf(n, EST)}`,
    );
  }
});

/* ---------------------------------------- a sibling's fan does not cross the note */

/** An OR inside an AND inside an OR: the inner OR holds the rule and, as its other rung, a
 *  taller OR of three. The rule's rung is the wider one, and the other rung's connector banks
 *  across the column on its way to the OR's out-port, through the rule's note unless the OR
 *  takes its bus lanes (found in review, in 10 of 1,800 random shapes; this is one of them,
 *  cut down to what it needs). */
const mkNested = () => {
  const holder = leaf("holder");
  const required = leaf("a served notice");
  const within = leaf("within");
  const rule: IRExpr = {
    $type: "Implies",
    id: nid(),
    scope: holder,
    requirement: required,
  };
  const fee = leaf("fee notice");
  const filed = leaf("notice filed the charity fee Singapore");
  const a = leaf("of side time");
  const sibling = or([
    fee,
    filed,
    and([a, leaf("filed time")], "filed the notice Singapore"),
  ]);
  const body = or([
    leaf("Singapore within window"),
    and([within, or([rule, sibling])]),
  ]);
  const rest: [NodeId, UBoolValue][] = [
    [within.id, T],
    [fee.id, F],
    [filed.id, T],
    [a.id, F],
  ];
  return { body, holder: holder.id, required: required.id, rest };
};

/** How many connectors pass through the ink of the note (rising 0.78 of its size above the
 *  baseline, the rest below), sampled finely. */
const curvesThroughNote = (s: Scene, cfg: Cfg): number => {
  const n = noteOf(s);
  const w = cfg.tm.width(n.text, n.size ?? 14);
  const size = n.size ?? 14;
  let through = 0;
  for (const p of s.prims) {
    if (p.kind !== "curve") continue;
    for (let i = 1; i < 400; i++) {
      const t = i / 400;
      const u = 1 - t;
      const x =
        u * u * u * p.from.x +
        3 * u * u * t * p.c1.x +
        3 * u * t * t * p.c2.x +
        t * t * t * p.to.x;
      const y =
        u * u * u * p.from.y +
        3 * u * u * t * p.c1.y +
        3 * u * t * t * p.c2.y +
        t * t * t * p.to.y;
      if (
        x > n.at.x + 1 &&
        x < n.at.x + w - 1 &&
        y > n.at.y - 0.78 * size &&
        y < n.at.y + 0.22 * size
      ) {
        through++;
        break;
      }
    }
  }
  return through;
};

test("in an OR inside an AND inside an OR, no connector is drawn through the note", () => {
  const definite = mkNested();
  const s1 = draw(definite.body, EST, {
    vals: [[definite.holder, F], ...definite.rest],
  });
  assert.equal(noteOf(s1).text, NOTE_DEFINITE);
  assert.equal(curvesThroughNote(s1, EST), 0, "the definite wording");
  const reading = mkNested();
  const s2 = draw(reading.body, EST, {
    vals: reading.rest,
    grounding: "closed",
  });
  assert.equal(noteOf(s2).text, NOTE_ON_READING);
  assert.equal(curvesThroughNote(s2, EST), 0, "the wording on a reading");
});

/** The rule beside a NOT in the inner OR, cut down from another shape in the review. The NOT
 *  rung's connector reaches the note's height from the side. In the nest above the connector
 *  climbs to the note's row from below, so a solid rectangle put under the text clears it
 *  too; this shape pins that the rectangle is on the ink. */
const mkBesideNot = () => {
  const scope = leaf("days");
  const rule: IRExpr = {
    $type: "Implies",
    id: nid(),
    scope,
    requirement: leaf("non-opening time notice side"),
  };
  const vehicle = leaf("vehicle");
  const premises = leaf("premises on");
  const body = or([premises, and([vehicle, or([rule, not(leaf("upper a"))])])]);
  const vals: [NodeId, UBoolValue][] = [
    [scope.id, F],
    [vehicle.id, T],
    [premises.id, F],
  ];
  return { body, vals };
};

test("beside a NOT in an OR, no connector is drawn through the note either", () => {
  const b = mkBesideNot();
  const s = draw(b.body, EST, { vals: b.vals });
  assert.equal(noteOf(s).text, NOTE_DEFINITE);
  assert.equal(curvesThroughNote(s, EST), 0);
});

test("the same nest with no note is drawn as it was before", () => {
  // Measured on `unstable` before the change: 865.68 px wide, 49 prims (16 curves, 11
  // wires). The bus lanes are taken only because a note stands in the way of a connector.
  const q = mkNested();
  const s = draw(q.body, EST, {
    vals: [[q.holder, T], [q.required, T], ...q.rest],
  });
  assert.deepEqual(notes(s), []);
  near(s.size.w, 865.68, "width");
  assert.equal(s.prims.length, 49);
  assert.equal(s.prims.filter((p) => p.kind === "curve").length, 16);
  assert.equal(s.prims.filter((p) => p.kind === "wire").length, 11);
});

/* ------------------------------------------------------------------- the grid */

const widestLine = (a: string) =>
  Math.max(...a.split("\n").map((l) => l.length));
/** `sceneToAscii` drops the scene's left margin (13 columns), so the picture is that much
 *  narrower than the scene; count it back. With `clearRight`, also require the 13-column
 *  right margin to be clear, which holds where nothing is drawn after the rule (a rule that is
 *  the whole decision; an AND ends in a power terminal inside that margin). */
const assertInsideScene = (a: string, s: Scene, clearRight: boolean) => {
  const margin = ASCII_GEOMETRY.MARGIN / CELL_W;
  assert.ok(
    widestLine(a) + (clearRight ? 2 : 1) * margin <= s.size.w / CELL_W,
    `${widestLine(a)} columns drawn after a ${margin}-column left margin, in a scene ${s.size.w / CELL_W} columns wide`,
  );
};

test("character grid: the text does not outrun the scene", () => {
  for (const reading of READINGS) {
    const r = mkRule();
    const s = draw(r.rule, GRID, reading.of(r));
    const a = sceneToAscii(s);
    assert.ok(a.includes(reading.text), "the whole note is there");
    assertInsideScene(a, s, true);
  }
});

test("character grid: in an AND the note does not overwrite the next box", () => {
  for (const reading of READINGS) {
    const r = mkRule();
    const s = draw(
      and([r.rule, leaf("filed on time")], "whole rule"),
      GRID,
      reading.of(r),
    );
    const a = sceneToAscii(s);
    assert.ok(a.includes(reading.text), "the whole note is there");
    assert.ok(a.includes("filed on time"), "and so is the next box's label");
    assertInsideScene(a, s, false);
  }
});
