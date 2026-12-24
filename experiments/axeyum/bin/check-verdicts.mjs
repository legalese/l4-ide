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
      ["prove", "--solver", solver, "--timeout", timeout, "--json", file],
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
        // L4.Prove.Engine's exitFor
        const any = (test) => records.some(test);
        const status = any((r) => r.verdict === "encoding defect")
          ? 4
          : any((r) => r.verdict === "refuted" || r.fails === true)
            ? 2
            : any((r) => r.verdict === "unknown")
              ? 3
              : 0;
        const was = error ? (error.code ?? error.signal) : 0;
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
const nameOf = (file) =>
  args.length === 1 && file.startsWith(join(args[0], "/"))
    ? file.slice(join(args[0], "/").length)
    : join(basename(dirname(file)), basename(file));
await Promise.all(
  Array.from({ length: jobs }, async () => {
    for (let file; (file = waiting.shift()); ) {
      const run = {};
      for (const solver of ["z3", "axeyum"]) {
        run[solver] = await prove(solver, file);
        time[solver] += run[solver].seconds;
        if (run[solver].wrong)
          wrong.push([nameOf(file), solver, run[solver].wrong]);
      }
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
