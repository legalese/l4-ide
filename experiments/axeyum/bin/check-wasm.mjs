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

// the one assertion at a place, as the web editor asks for it (l4_prove_at, positions from 0)
const source = `${claim(TRUE)}\n#ASSERT 1 PLUS 1 EQUALS 2\n\n#ASSERT x AT MOST\n    1\n`;
const at = async (line, column, ask, text = source) =>
  JSON.parse(
    await l4.l4_prove_at(text, "claim.l4", line, column, "stand-in", ask, 10),
  );
const places = ({ start, end }) =>
  [start, end].map((p) => `${p.line}:${p.character}`).join(" to ");
const never = () => {
  throw new Error("asked");
};
const unsat = () => ({ ok: "unsat\n" });
check(
  "a proof at a place",
  await at(3, 2, unsat).then((r) => [
    places(r.range),
    r.settled,
    r.text.split("\n\n"),
  ]),
  [
    `3:0 to 3:${`#ASSERT ${TRUE}`.length}`,
    true,
    [
      "\u2705 assertion is proved",
      "No value of what it reads makes it FALSE or makes it RAISE.",
      "The evaluator agreed at 12 sample points.",
      "Asked in an equivalent form.",
    ],
  ],
);
// x is 5 there, as 500 hundredths in the question about everyday values, and L4 runs it
check(
  "a counterexample, on the second line of an assertion",
  await at(8, 4, () => ({
    ok: "sat\n((l4x0h 500) (|l4.defined| true) (|l4.goal| false))\n",
  })).then((r) => [places(r.range), r.settled, r.text.split("\n\n")]),
  [
    "7:0 to 8:5",
    true,
    [
      "\u274c assertion is refuted",
      "Counterexample: x = 5.",
      "The evaluator agrees: the assertion is FALSE there.",
    ],
  ],
);
check(
  "why nothing can be asked, where the question cannot be put",
  await at(
    3,
    2,
    never,
    "§ `A`\n    GIVEN x IS A STRING\n\n#ASSERT STRINGLENGTH x GREATER THAN 0\n",
  ).then((r) => [r.settled, r.text.split("\n\n")]),
  [
    false,
    [
      "\u2754 assertion is undecided",
      "Out of fragment: a call to `STRINGLENGTH`.",
    ],
  ],
);
check(
  "no answer from the solver",
  await at(3, 2, () => ({ error: "timeout after 5s" })).then((r) => [
    r.settled,
    r.text.split("\n\n"),
  ]),
  [false, ["\u2754 assertion is undecided", "Timeout after 10s."]],
);
// where there is something to prove, in an editor's columns: `税` is one there and two in L4
const list = async (text) =>
  JSON.parse(await l4.l4_prove_places(text, "claim.l4")).map(places);
check("the places to prove", await list(source), ["3:0 to 3:33", "7:0 to 8:5"]);
const wide =
  "§ `A`\n    GIVEN `税` IS A NUMBER\n\n#ASSERT `税` AT MOST 1 ; #ASSERT `税` AT MOST 2\n";
check("two on a line, with wide characters", await list(wide), [
  "3:0 to 3:21",
  "3:24 to 3:45",
]);
check(
  "the second of them",
  await at(3, 24, unsat, wide).then((r) => places(r.range)),
  "3:24 to 3:45",
);
check(
  "no place in a source with an error",
  await list(source.replace("x PLUS x", "x PLUS y")),
  [],
);
for (const [what, line, text] of [
  ["a declaration", 1, source],
  ["what the evaluator decides", 5, source],
  ["a line past the end", 99, source],
  ["a source with an error", 3, source.replace("x PLUS x", "x PLUS y")],
])
  check(`nothing is asked about ${what}`, await at(line, 2, never, text), null);

// a rule of a library, which the safety check does not read
check(
  "an imported rule",
  await at(
    6,
    0,
    unsat,
    "IMPORT daydate\n\n§ `A`\n    GIVEN a IS A DATE\n          b IS A DATE\n\n#ASSERT (a `is before` b) EQUALS (a LESS THAN b)\n",
  ).then((r) => r.text.split("\n\n").at(-1)),
  "Imported rules followed without the safety check, which reads only this file: `__LT__`, `is before`.",
);

// L4 checks a proof at sample points, which takes it longer here than the 3 seconds that 1 a question gives
const bigMonth = readFileSync(
  new URL(
    "../../../jl4/tests-cli/fixtures/prove/dates-big-month.l4",
    import.meta.url,
  ),
  "utf8",
);
check(
  "L4's own limit",
  JSON.parse(
    await l4.l4_prove_at(bigMonth, "slow.l4", 13, 0, "stand-in", unsat, 1),
  ).text.split("\n\n")[1],
  "There was no verdict within 3 seconds, the solver's time and L4's own together.",
);

// the evaluator is at work on this file for much longer than the 5 seconds that the edited text may take
const long = readFileSync(
  new URL(
    "../../../jl4/tests-cli/fixtures/prove/eval-limit-after.l4",
    import.meta.url,
  ),
  "utf8",
);
const old = list(long);
const sameOld = list(long);
const edited = await Promise.race([
  list(wide),
  new Promise((ok) => setTimeout(ok, 5000, "still waiting")),
]);
check("an edited text does not wait for the one before", edited, [
  "3:0 to 3:21",
  "3:24 to 3:45",
]);
check("and that one is given up", await Promise.all([old, sameOld]), [[], []]);
process.exit(failed ? 1 : 0);
