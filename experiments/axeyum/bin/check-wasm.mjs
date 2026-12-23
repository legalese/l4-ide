#!/usr/bin/env node
// What l4_prove does with whatever a page's solver gives back, with stand-ins for the solver:
// no Axeyum is needed. Exit 1 if anything differs.   check-wasm.mjs
import { readFileSync } from "node:fs";
import { loadL4, prove } from "../web/l4.mjs";

const l4 = await loadL4(
  await WebAssembly.compile(
    readFileSync(new URL("../out/l4/jl4-core.wasm", import.meta.url)),
  ),
  (await import("../out/l4/jl4-core.mjs")).default,
);
const claim = (assertion) =>
  `§ \`A claim\`\n    GIVEN x IS A NUMBER\n\n#ASSERT ${assertion}\n`;
const run = (assertion, ask) =>
  prove(l4, {
    source: claim(assertion),
    file: "claim.l4",
    solver: "stand-in",
    version: "stand-in 0",
    seconds: 10,
    ask,
  });
let failed = 0;
const check = (what, got, wanted) => {
  const [g, w] = [got, wanted].map((v) =>
    JSON.stringify(v, (_, x) => (typeof x === "bigint" ? `${x}n` : x)),
  );
  if (g !== w) failed++;
  console.log(
    `${g === w ? "ok" : "WRONG"}  ${what}${g === w ? "" : `\n  got ${g}\n  not ${w}`}`,
  );
};

const TRUE = "x PLUS x EQUALS 2 TIMES x";
const answers = {
  "a proof": [() => ({ ok: "unsat\n" }), "proved", null],
  "an error": [() => ({ error: "too hard" }), "unknown", "too hard"],
  "a rejection": [() => Promise.reject("it died"), "unknown", "it died"],
  "an exception": [
    () => {
      throw new Error("broken");
    },
    "unknown",
    "Error: broken",
  ],
  "an error beside an undefined answer": [
    () => ({ ok: undefined, error: "timed out" }),
    "unknown",
    "timed out",
  ],
  "an answer that is no string": [
    () => ({ ok: ["unsat"] }),
    "unknown",
    "the page gave no answer from the solver",
  ],
  nothing: [
    () => undefined,
    "unknown",
    "the page gave no answer from the solver",
  ],
  "a bare string": [
    () => "unsat",
    "unknown",
    "the page gave no answer from the solver",
  ],
};
for (const [what, [ask, verdict, reason]] of Object.entries(answers)) {
  const { rows } = await run(TRUE, async (...a) => ask(...a));
  check(what, [rows[0].verdict, rows[0].reason], [verdict, reason]);
}

// a counterexample past 2^53: the claim holds at 10^20, which is where rounding would put it
const big = await run(
  "x AT MOST 100000000000000000001 OR x GREATER THAN 100000000000000000005",
  async (script) =>
    script.includes("everyday")
      ? { error: "none there" }
      : {
          ok: `sat\n(${[...script.matchAll(/\(get-value \((.*)\)\)/g)][0][1]
            .split(" ")
            .map(
              (n) =>
                `(${n} ${n === "|l4.goal|" ? "false" : n === "|l4.defined|" ? "true" : "100000000000000000003.0"})`,
            )
            .join(" ")})\n`,
        },
);
check(
  "a large counterexample",
  [big.rows[0].verdict, big.rows[0].witness?.[0].value],
  ["refuted", { den: 1, num: 100000000000000000003n }],
);
check(
  "the line for it",
  big.lines[0].includes('"num":100000000000000000003'),
  true,
);

// two files at once, the first answered last
const slow = (ms, ok) => () =>
  new Promise((done) => setTimeout(() => done(ok), ms));
const two = await Promise.all([
  run(TRUE, slow(200, { ok: "unsat\n" })),
  run(TRUE, slow(20, { error: "too hard" })),
]);
check(
  "two at once",
  two.map((r) => r.rows[0].verdict),
  ["proved", "unknown"],
);
process.exit(failed ? 1 : 0);
