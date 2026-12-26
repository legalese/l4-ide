/** flip.ts — the FLIP's pure half.
 *
 * The algorithm is a MOVE of code that worked in two demos, so the risk here is not "is it
 * right" but "did the move change it". Fixtures are hand-built `Scene` literals, same seam
 * discipline as `svg.test.ts`: nothing in this file touches `layout`, metrics or a DOM.
 */
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import {
  flipGroups,
  flipIndex,
  flipKeyFor,
  flipMoves,
  invertFlip,
} from "../src/flip.js";
import type { Pos } from "../src/flip.js";
import { sceneToSvg } from "../src/index.js";
import type { Scene, ScenePrim } from "@repo/ladder-core";

const scene = (...prims: ScenePrim[]): Scene => ({
  size: { w: 400, h: 200 },
  prims,
});

const box = (id: number, x: number, y: number): ScenePrim => ({
  kind: "box",
  id,
  rect: { x, y, w: 80, h: 30 },
  role: "leaf",
  state: "live",
});

const label = (id: number | undefined, x: number, y: number): ScenePrim => ({
  kind: "text",
  at: { x, y },
  text: "t",
  anchor: "start",
  state: "live",
  ...(id === undefined ? {} : { id }),
});

test("flipIndex keys boxes off rect and labelled texts off at", () => {
  const idx = flipIndex(scene(box(7, 10, 20), label(9, 30, 40)));
  assert.deepEqual(idx.get("box:7"), { x: 10, y: 20 });
  assert.deepEqual(idx.get("label:9"), { x: 30, y: 40 });
  assert.equal(idx.size, 2);
});

test("flipIndex skips text with no id — inert prose has no data-fnid to match", () => {
  const idx = flipIndex(scene(label(undefined, 5, 5), box(1, 0, 0)));
  assert.deepEqual([...idx.keys()], ["box:1"]);
});

test("flipKeyFor: a rect is a box, anything else is a label, case-insensitively", () => {
  assert.equal(flipKeyFor("rect", "3"), "box:3");
  assert.equal(flipKeyFor("RECT", "3"), "box:3");
  assert.equal(flipKeyFor("text", "3"), "label:3");
  assert.equal(flipKeyFor("tspan", "3"), "label:3");
});

test("flipMoves inverts a displacement: the delta points BACK to where it was", () => {
  const old = new Map<string, Pos>([["box:1", { x: 100, y: 50 }]]);
  const next = new Map<string, Pos>([["box:1", { x: 130, y: 20 }]]);
  assert.deepEqual(flipMoves(old, next), [
    { key: "box:1", kind: "move", dx: -30, dy: 30 },
  ]);
});

test("flipMoves: new keys appear, unmoved keys are silent, vanished keys are ignored", () => {
  const old = new Map<string, Pos>([
    ["box:1", { x: 0, y: 0 }],
    ["box:2", { x: 5, y: 5 }],
  ]);
  const next = new Map<string, Pos>([
    ["box:1", { x: 0, y: 0 }], // unmoved
    ["box:3", { x: 9, y: 9 }], // new
    // box:2 is gone — iteration is over `next`, so there is no exit animation. That is
    // what the demos did before the move, and preserving it is the point.
  ]);
  assert.deepEqual(flipMoves(old, next), [{ key: "box:3", kind: "appear" }]);
});

test("scale multiplies the delta — the parameter a screen-space caller would need", () => {
  const old = new Map<string, Pos>([["label:4", { x: 10, y: 10 }]]);
  const next = new Map<string, Pos>([["label:4", { x: 20, y: 30 }]]);
  assert.deepEqual(flipMoves(old, next, 2), [
    { key: "label:4", kind: "move", dx: -20, dy: -40 },
  ]);
  // and the default is 1, which is what the controller passes: a CSS transform inside an
  // <svg> is resolved in USER units, so a content-space delta is already correct there.
  assert.deepEqual(flipMoves(old, next)[0], {
    key: "label:4",
    kind: "move",
    dx: -10,
    dy: -20,
  });
});

/* ------------------------------------------------ a box and its half line move together */

/**
 * The elements `#playFlip` sees, as plain objects: one per tag of the emitted SVG that has a
 * `data-fnid` or a `data-for`, built from the real `sceneToSvg` text so that renaming either
 * attribute in `svg.ts` breaks this file. No DOM is needed to pair them or to invert them.
 */
interface Fake {
  tagName: string;
  attrs: Record<string, string>;
  getAttribute(name: string): string | null;
  style: { transition: string; transform: string; opacity: string };
}
const elementsOf = (svg: string): Fake[] =>
  [...svg.matchAll(/<(\w+)((?: [\w-]+="[^"]*")*)\s*\/?>/g)]
    .map((m) => {
      const attrs = Object.fromEntries(
        [...m[2]!.matchAll(/ ([\w-]+)="([^"]*)"/g)].map((a) => [a[1]!, a[2]!]),
      );
      return {
        tagName: m[1]!,
        attrs,
        getAttribute: (n: string) => attrs[n] ?? null,
        style: { transition: "", transform: "", opacity: "" },
      };
    })
    .filter((e) => "data-fnid" in e.attrs || "data-for" in e.attrs);

/** A TRUE leaf draws a half line beside its box; a FALSE one under a NOT draws one too. */
const leafBox = (id: number, x: number, y: number): ScenePrim => ({
  kind: "box",
  id,
  rect: { x, y, w: 100, h: 30 },
  role: "leaf",
  state: "live",
  act: { t: "value", id },
});

test("the emitted half line names its box, so flipGroups puts it under the box's key", () => {
  const els = elementsOf(sceneToSvg(scene(leafBox(1, 10, 20))));
  assert.deepEqual(
    els.map((e) => e.tagName),
    ["rect", "path"],
    "a TRUE leaf is a wash rect and a half line",
  );
  const g = flipGroups(els);
  assert.deepEqual([...g.keys()], ["box:1"]);
  assert.deepEqual(
    g.get("box:1")!.map((e) => e.tagName),
    ["rect", "path"],
  );
});

test("a box that moves takes its half line with it: same transform, same transition, nothing left behind", () => {
  const before = scene(leafBox(1, 10, 20), leafBox(2, 10, 100));
  const after = scene(leafBox(1, 60, 80), leafBox(2, 10, 100));
  const els = elementsOf(sceneToSvg(after));
  const play = invertFlip(
    flipMoves(flipIndex(before), flipIndex(after)),
    flipGroups(els),
  );
  const of = (id: string) =>
    els.filter((e) => (e.attrs["data-fnid"] ?? e.attrs["data-for"]) === id);
  assert.equal(of("1").length, 2);
  for (const e of of("1")) {
    assert.equal(e.style.transform, "translate(-50px, -60px)", e.tagName);
    assert.equal(e.style.transition, "none", e.tagName);
  }
  assert.equal(play.length, 2, "both are played back");
  // the box that did not move, and its half line, are not touched
  for (const e of of("2"))
    assert.deepEqual(e.style, { transition: "", transform: "", opacity: "" });
});

test("a box that appears fades in with its half line", () => {
  const before = scene(leafBox(1, 10, 20));
  const after = scene(leafBox(1, 10, 20), leafBox(2, 200, 20));
  const els = elementsOf(sceneToSvg(after));
  invertFlip(flipMoves(flipIndex(before), flipIndex(after)), flipGroups(els));
  const two = els.filter(
    (e) => (e.attrs["data-fnid"] ?? e.attrs["data-for"]) === "2",
  );
  assert.equal(two.length, 2);
  for (const e of two) assert.equal(e.style.opacity, "0", e.tagName);
  for (const e of els.filter(
    (x) => (x.attrs["data-fnid"] ?? x.attrs["data-for"]) === "1",
  ))
    assert.equal(
      e.style.opacity,
      "",
      "a box that was already there is not faded",
    );
});

test("a box that goes away, half line and all, is simply gone: no exit animation, nothing to invert", () => {
  const before = scene(leafBox(1, 10, 20), leafBox(2, 200, 20));
  const after = scene(leafBox(1, 10, 20));
  const els = elementsOf(sceneToSvg(after));
  const play = invertFlip(
    flipMoves(flipIndex(before), flipIndex(after)),
    flipGroups(els),
  );
  assert.deepEqual(play, []);
});

test("a labelled text and a box with the same id stay apart; a text's key never takes a half line", () => {
  const g = flipGroups([
    {
      tagName: "rect",
      getAttribute: (n: string) => (n === "data-fnid" ? "5" : null),
    },
    {
      tagName: "text",
      getAttribute: (n: string) => (n === "data-fnid" ? "5" : null),
    },
    {
      tagName: "path",
      getAttribute: (n: string) => (n === "data-for" ? "5" : null),
    },
  ]);
  assert.deepEqual([...g.keys()].sort(), ["box:5", "label:5"]);
  assert.deepEqual(
    g.get("box:5")!.map((e) => e.tagName),
    ["rect", "path"],
  );
  assert.deepEqual(
    g.get("label:5")!.map((e) => e.tagName),
    ["text"],
  );
});

test("the controller pairs through flipGroups and plays through invertFlip, and queries both attributes", () => {
  // `#playFlip` needs a browser, which this package's tests deliberately do not have (see
  // controller.test.ts), so what is pinned here is the wiring: the controller's FLIP selects
  // `[data-for]` as well as `[data-fnid]` and sends them through the two pure functions
  // above. The browser behaviour itself was checked in headless Chromium when this was fixed.
  const src = readFileSync(
    new URL("../src/controller.ts", import.meta.url),
    "utf8",
  );
  assert.match(
    src,
    /querySelectorAll<SVGElement>\(\s*"\[data-fnid\],\[data-for\]"/,
  );
  assert.match(src, /flipGroups\(/);
  assert.match(src, /invertFlip\(/);
});
