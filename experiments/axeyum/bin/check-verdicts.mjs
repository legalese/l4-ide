#!/usr/bin/env node
// Run `l4 prove` on every file with z3 and with Axeyum, and compare what they say of each #ASSERT.
//   check-verdicts.mjs --l4 L4 [--timeout S] [--jobs N] [--z3-at-least N] [--axeyum-at-least N] [--out FILE.tsv] [FILE.l4 or DIR ...]
// Z3_EXE and AXEYUM_EXE name the solvers, as for `l4 prove`. The default is every file under
// jl4/tests-cli/fixtures/prove. Exit status 1 if one solver proves what the other refutes, if a run of l4 did not come to
// its end (its exit status is not the one its records call for), or if a solver settles fewer questions than
// it has to: with a solver that says nothing, nothing would be compared.
import { execFile } from "node:child_process";
import { readdirSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { cpus } from "node:os";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const args = process.argv.slice(2);
const opt = (name, otherwise) =>
  args.includes(name) ? args.splice(args.indexOf(name), 2)[1] : otherwise;
const l4 = opt("--l4", "l4");
const timeout = opt("--timeout", "5");
const jobs = Number(opt("--jobs", Math.max(1, cpus().length >> 1)));
const atLeast = {
  z3: Number(opt("--z3-at-least", 1)),
  axeyum: Number(opt("--axeyum-at-least", 1)),
};
const out = opt("--out");
if (!args.length)
  args.push(
    fileURLToPath(
      new URL("../../../jl4/tests-cli/fixtures/prove", import.meta.url),
    ),
  );
const files = args.flatMap((a) =>
  statSync(a).isDirectory()
    ? readdirSync(a, { recursive: true })
        .filter((f) => f.endsWith(".l4"))
        .sort()
        .map((f) => join(a, f))
    : [a],
);

// Some of the files hold a rule that calls itself for ever, to test these limits of the evaluator. Without
// them one run of such a file takes more than 5 GB, and a few at once more than GitHub's machine has.
const limits = ["--eval-timeout", "20", "--max-eval-memory-mb", "1000"];
// the files that meet one of them; in any other that would turn answers into unknowns without a word
const meetsLimit = new Set([
  "eval-limit.l4",
  "eval-limit-after.l4",
  "dates-big-month.l4",
]);

// what the assertion does for every input, as each verdict says; a proof whose premises never hold is one
const says = {
  proved: "holds",
  vacuous: "holds",
  refuted: "fails",
  unknown: "",
  "encoding defect": "",
};

// the questions of a file by position, how long they took, and what was wrong with the run, if anything
const prove = (solver, file) =>
  new Promise((done) => {
    const started = performance.now();
    execFile(
      l4,
      ["prove", "--solver", solver, "--timeout", timeout, "--json"]
        .concat(limits)
        .concat(file),
      { maxBuffer: 1 << 28 },
      (error, stdout, stderr) => {
        const seconds = (performance.now() - started) / 1000;
        const answer = (found, wrong) => done({ found, seconds, wrong });
        let records;
        try {
          records = stdout
            .split("\n")
            .filter(Boolean)
            .map((l) => JSON.parse(l));
        } catch (e) {
          return answer(new Map(), `${e}`);
        }
        const found = new Map();
        const strange = [];
        for (const r of records) {
          if (r.verdict === "decided") continue;
          if (!(r.verdict in says)) strange.push(r.verdict);
          found.set(`${r.line}:${r.column}`, r);
        }
        if (strange.length)
          return answer(found, `a verdict it does not know: ${strange}`);
        // 1 where the evaluator met one of its limits, and else L4.Prove.Engine's exitFor
        const any = (test) => records.some(test);
        const stopped = any((r) => /stopped at a limit/.test(r.reason ?? ""));
        if (stopped && !meetsLimit.has(basename(file)))
          return answer(found, "the evaluator met one of its limits");
        const status = stopped
          ? 1
          : any((r) => r.verdict === "encoding defect")
            ? 4
            : any((r) => r.verdict === "refuted" || r.fails === true)
              ? 2
              : any((r) => r.verdict === "unknown")
                ? 3
                : 0;
        if (error?.signal)
          return answer(
            found,
            `l4 was killed (${error.signal}), perhaps for want of memory: this says nothing about the solvers`,
          );
        const was = error ? error.code : 0;
        if (was !== status)
          return answer(
            found,
            `exit ${was}, not ${status}: ${stderr.trim() || error?.message}`,
          );
        if (
          !records.length &&
          /^\s*#ASSERT\b(?! REFUSED)/m.test(readFileSync(file, "utf8"))
        )
          return answer(found, "no record of its #ASSERTs");
        answer(found);
      },
    );
  });

const rows = [];
const wrong = [];
const time = { z3: 0, axeyum: 0 };
const waiting = [...files];
const working = new Set();
// GitHub shuts down a machine that has run out of memory, and that ends this from outside
for (const signal of ["SIGTERM", "SIGINT"])
  process.on(signal, () => {
    console.log(
      `KILLED (${signal}) with ${waiting.length} files still to do, while at work on ${[...working].join(", ")}.`,
    );
    console.log("No verdicts were compared: this is not a disagreement.");
    process.exit(signal === "SIGTERM" ? 143 : 130);
  });
const nameOf = (file) =>
  args.length === 1 && file.startsWith(join(args[0], "/"))
    ? file.slice(join(args[0], "/").length)
    : join(basename(dirname(file)), basename(file));
await Promise.all(
  Array.from({ length: jobs }, async () => {
    for (let file; (file = waiting.shift()); ) {
      const run = {};
      working.add(nameOf(file));
      for (const solver of ["z3", "axeyum"]) {
        run[solver] = await prove(solver, file);
        time[solver] += run[solver].seconds;
        if (run[solver].wrong)
          wrong.push([nameOf(file), solver, run[solver].wrong]);
      }
      working.delete(nameOf(file));
      const [z3, axeyum] = [run.z3.found, run.axeyum.found];
      for (const at of new Set([...z3.keys(), ...axeyum.keys()])) {
        const [a, b] = [z3.get(at), axeyum.get(at)];
        rows.push([nameOf(file), at, a?.verdict, b?.verdict, b?.reason]);
      }
    }
  }),
);
rows.sort((a, b) =>
  `${a[0]}:${a[1]}`.localeCompare(`${b[0]}:${b[1]}`, "en", { numeric: true }),
);
if (out)
  writeFileSync(
    out,
    rows
      .map(
        (r) =>
          r.map((c) => `${c ?? "-"}`.replace(/\s+/g, " ")).join("\t") + "\n",
      )
      .join(""),
  );

const settled = {
  z3: rows.filter((r) => says[r[2]]).length,
  axeyum: rows.filter((r) => says[r[3]]).length,
};
console.log(
  `${files.length} files, ${rows.length} questions, ${timeout} s each`,
);
console.log(`z3 settles ${settled.z3}, in ${time.z3.toFixed(0)} s`);
console.log(
  `Axeyum settles ${settled.axeyum} and leaves ${rows.length - settled.axeyum}, in ${time.axeyum.toFixed(0)} s`,
);
const defect = (v) => v === "encoding defect";
let failed = false;
for (const [what, list] of [
  [
    "OPPOSITE VERDICTS",
    rows.filter((r) => says[r[2]] && says[r[3]] && says[r[2]] !== says[r[3]]),
  ],
  ["asked of one solver only", rows.filter((r) => !r[2] || !r[3])],
  // some files show what `l4 prove` says of its own known defects, and there a solver that is late says nothing
  [
    "encoding defects where the other solver has a verdict",
    rows.filter(
      (r) => (defect(r[2]) && says[r[3]]) || (defect(r[3]) && says[r[2]]),
    ),
  ],
  ["runs that went wrong", wrong],
]) {
  console.log(`${what}: ${list.length}`);
  for (const row of list) console.log("  " + row.join("  "));
  failed ||= list.length > 0;
}
for (const solver of ["z3", "axeyum"])
  if (settled[solver] < atLeast[solver]) {
    console.log(
      `${solver} settles fewer than the ${atLeast[solver]} it has to`,
    );
    failed = true;
  }
process.exit(failed ? 1 : 0);
