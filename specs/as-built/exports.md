# `l4 export` and `l4 import`: what every format has in common

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and tests, and runs of its `l4`.
`main` (release 1.7.126) has none of it: `l4 export bpmn sale.l4` is "Invalid argument `bpmn'", exit status 1.

A bank draws its decisions in DMN; a benefits office computes in OpenFisca.
An export writes the rules of one L4 file for such a program, so that nobody writes them twice.
No format holds all of L4, so the rules are mostly about the rest.
A rule says what is right, and "Ours" under it says where our build does otherwise.

```text
$ l4 export bpmn sale.l4 -o sale.bpmn --fidelity-report
l4 export: BPMN 2.0 could not carry everything this module says — 2 blocking, 1 lossy, 3 advisory
l4 export:   blocking (the notation has no form for it; a fallback was emitted): F1
l4 export: fidelity report written to sale.fidelity.txt
```

## The rules

- B1. `l4 export FORMAT FILE` writes, `l4 import FORMAT FILE` reads.
  Each format has its own options: `--flavor`, of `dmn`, is "Invalid option" for `bpmn`, exit status 1.
- B2. The file and its imports are checked first, as by `l4 check`.
  After an error nothing is written, exit 1; a warning stops nothing.
- B3. Standard output has only the document, which `-o FILE` writes to `FILE`; every message is on standard error.
- B4. What a format cannot carry, it refuses or reports (see the table).
  - Refused: nothing is written, a `FILE` that was there stays as it was, exit 1.
    The message names each rule with a fault and the construct.
  - Reported: the document is written, and each loss is a note in the _fidelity report_.
- B5. A note has a code, the element of the document, a sentence, what is lost, and a severity:
  `blocking`, the format has no form for it, and something else stands there; `lossy`, part of what the source said is gone; `advisory`, nothing that it said is gone.
- B6. `dmn`, `dmn-md`, `bpmn` and `docassemble` report, and always print the number of notes; the others only refuse.
  `--fidelity-report` adds the whole report: beside `-o sale.bpmn` in a file that no other export writes, otherwise on standard error.
  `docassemble` always gives it, without the option.
  Ours writes `sale.fidelity.txt` for each format, so the report on `sale.dmn` replaces that on `sale.bpmn` (legalese/l4-ide#1493).
- B7. The exit status is 0 also with `blocking` notes, which most exports have, and `bpmn` always.
  `--fail-on blocking` (`lossy`, `advisory`; `none` if not given) makes it 1 for a note of that severity or a worse one; the document is still written.
- B8. Nothing to export, such as no `@export` rule, is a refusal.

## The formats

| Format                 | Takes                                                                                    | What it cannot carry                       | Which program reads it in CI                             |
| ---------------------- | ---------------------------------------------------------------------------------------- | ------------------------------------------ | -------------------------------------------------------- |
| [`dmn`](export-dmn.md) | every decision of the file, marked `@export` or not, but for samples that only tests use | reported                                   | KIE and Camunda                                          |
| `dmn-md`               | the same                                                                                 | reported                                   | none                                                     |
| `bpmn`                 | one contract rule                                                                        | reported; `UNTIL` and `EXPIRES` refused    | Camunda Modeler's reader, a checker of our own, and jBPM |
| `openfisca`            | `@export` rules, which may call only each other                                          | refused                                    | none                                                     |
| `catala`               | `@export` rules, and those that they call                                                | refused                                    | Catala 1.3.0                                             |
| `blawx`                | the same                                                                                 | refused                                    | none                                                     |
| `docassemble`          | the same                                                                                 | some refused (`REFUSE`), the rest reported | none                                                     |
| `yscript`              | the same, without inputs                                                                 | refused                                    | none; we have none that does                             |

OpenFisca 45.0.4 runs the ten examples with `L4_OPENFISCA_CHECK=1`: by hand on 2026-12-29 it agreed with L4 on all.
The formats that go by `@export` say nothing of the rules that they leave out.
`catala`, `blawx`, `docassemble` and `yscript` keep the `@ref` of an `@export` rule; the others leave it out and say nothing (#1493).
`catala` and `blawx` leave out that of every other rule, `docassemble` that of a rule with inputs, and `blawx` also that of an `@export` rule with a description.
`docassemble` and `blawx` refuse the types and rules of an `IMPORT`, but for a few of the standard libraries, which [their page](export-docassemble-catala-blawx.md) names; ours takes a rule of any other file for one of those if it has the same name (#1622, #1626).
`export blawx -o a.blawx` also writes `a.pl`.
`l4 import blawx a.blawx` prints L4 or refuses, and does not take back all that the export writes.

More: [BPMN, yscript and OpenFisca](export-bpmn-yscript-openfisca.md); [docassemble, Catala and Blawx](export-docassemble-catala-blawx.md); [the users' pages](../../doc/exports/README.md).

## Who decided, and what it needs

Meng ruled B1 on 2026-09-24, and that a view of the file, such as `l4 trace`, is no export, that a format is named after its notation, and that the older commands (`l4 yscript`, `l4 export --to=bpmn`) go, with no other name kept.
For the rest the record names nobody.
It needs nothing that `main` lacks.

## What it touches

- For each construct of L4: which exports refuse it, which report it, and which test shows that none drops it in silence?
- Do two things of one name in two sections stay two, and one with a second name (`AKA`) one?
- Is the value given to a call still in the document, and the `@ref` of the rule?
- Is what the report calls lost worked out?
  Ours says "nothing the source said" where a duty is missing.

## Known faults

An export drops or changes something, and says nothing or too little: legalese/l4-ide#1493, legalese/l4-ide#1492.
Those of three formats stand on [their page](export-bpmn-yscript-openfisca.md).

## Tests to take

`jl4/tests-cli/CliTest/DmnBpmn.hs` has B3 to B8, with the files `export-*.l4` in `jl4/tests-cli/fixtures/`.
`export-nothing`, `export-advisory-only` and `export-blocking-only` pass `l4 check` on `main`.

## The design record

- [CLI-SURFACE-SPEC](../todo/CLI-SURFACE-SPEC.md), C1 to C5, holds; C6 is open.
- [BACKEND-PORTFOLIO-SPEC §4](../proposals/BACKEND-PORTFOLIO-SPEC.md#4-shared-invariants-owned-here--p1): a proposal of what each export should keep to; its table of formats is of August 2026.
- [FIDELITY-SEVERITY-AXIS-SPEC](../todo/FIDELITY-SEVERITY-AXIS-SPEC.md): a second scale, `--fail-on-effect`; ruled, not built.
