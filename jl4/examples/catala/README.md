# `l4 export catala` exhibits

Seventeen L4 sources and the literate Catala they compile to, plus the
`--boolean-only` rendering of one of them. The goldens under `expected/` are
byte-for-byte what `l4 export catala <file>.l4` prints, and `jl4/tests-cli/CliTest/Catala.hs`
pins them. An eighteenth source, `imported-domain.l4`, is never compiled on its
own — it is what `imports.l4` imports, and `l4 export catala` refuses it correctly for
carrying no exported decision. `not-ok/` holds eight sources that `l4 export catala`
**refuses**, each because emitting it would have made the Catala say something
other than the L4 says; `tests-cli` pins the refusals.

The goldens have been run through the real toolchain: the 12 of the branch that first made the check, on 2026-10-30, with Catala 1.3.0 and with Catala built from upstream commit `fdf4ccd5`, which reports itself as 1.2.1 and which 1.3.0 contains, and all 15 of 2026-12-02 with Catala 1.3.0 in CI (GitHub Actions run 46857485172: 529 tests passed).
The CI job `catala-validate` checks them whenever a change touches them.
It is not the 1.2.1 release.
On the release, `clerk test` failed 41 of the 83 tests of those 12 goldens (run 41010257517), because the release prints JSON numbers as decimals (`0.25`) where the goldens' `catala-test-cli` blocks hold exact fractions (`"1/4"`), and it crashes on a result that holds an enumerated value.
`doc/exports/catala.md`, "Which Catala to check it with", has the install route and the numbers.
The remarks in these sources and in `jl4-core/src/L4/Catala/` about what Catala accepts or refuses (module names, lines that start with `>`, fieldless structures, scope calls outside a scope) give the same result on the 1.2.1 release as on that commit, checked 2026-10-30, though the wording of the fieldless-structure error differs.
The remarks about JSON output in `jl4/app/L4/Cli/Catala.hs` are the ones that differ.
The repeatable way to run them through it is the R9 harness, which finds the toolchain on PATH,
in `CATALA_EXE`/`CLERK_EXE`, or in an opam switch, and skips with one line when
it finds none:

```
node etc/validate-catala.mjs
```

It runs three layers. `catala typecheck` says the emitted module is
well-formed and well-typed. `catala proof` says no two rungs of a Mode B
exception ladder can fire at once — the one check that would notice if the
ladder builder started emitting siblings instead of a linear chain; its
`NoEmptyError` half is reported but not enforced, because Z3 cannot encode our
structures and reports false positives (see the header of the harness, and
§8.4). `clerk test` is the interesting one: it re-runs each `#[test]`
scope and compares the ` ```catala-test-cli ` blocks, whose expected values were
computed by **L4's** evaluator, along with each exception ladder's witness
gate (R4, §8.4): test scopes that call the emitted scope itself at up to
eight inputs per realisable combination of the ladder's leaf conditions (`a OR b` is two). A green `clerk test` is therefore evidence that the two
languages agree on those points — the middle tier of the OpenFisca doc's
three-tier claim ladder (golden / executed round-trip / law-validated), never
the third.

A generated test scope declares no inputs, so it cannot call a decision that
reads a section `GIVEN` or an `ASSUME`. For those, a hand-written file of the
same name under `tests/` is appended to the staged copy of the golden before
anything runs (`tests/defaults.catala_en` pins the `context` default of the
section `GIVEN` in `defaults.l4`, omitted and supplied; the `ASSUME` there is a
plain `input`, which every scope supplies). It is never written into
a golden, and its expected values are worked out from the source and said so,
not computed by L4's evaluator.

| file           | what it exercises                                                                                                                       |
| -------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `benefit.l4`   | spec Appendix A: `UNLESS` proviso → exception ladder, `WHERE` → `let … in`, a cross-decision call, one `#EVAL`                            |
| `bands.l4`     | a three-band rate table with nested guards — the case that pins the ladder's priority direction — plus `#ASSERT`                          |
| `many-bands.l4` | a nine-band rate table: nine atomic conditions, past the old grid's cap of eight, gated at the ten combinations an income realises (R-V10) |
| `statute.l4`   | the R8 weave: `§`/`§§` headings, inert scaffolding as law text, `@ref` citations, `@export <desc>` → `#[description]`, an enum + `CONSIDER` |
| `flat-tax.l4`  | a port of `../openfisca/flat-tax.l4`: R11 elides the never-inspected `period` string                                                     |
| `household.l4` | a port of `../openfisca/household.l4`: `LIST OF` group entity, `sum`∘`map` absorbed by R5, two R11 elisions                              |
| `tariff.l4`    | `CONSIDER` on an enumeration → `match`, and `TYPICALLY` → a `context` variable with an in-scope default (R10)                             |
| `registry.l4` | R3's dates: `YMD` to native construction and the lenient `Date day month year` through the emitted day-granular helper (§8.3) |
| `export-chain.l4` | the `@export`-everything hatch, and a section `GIVEN` threaded transitively as a scope `input` (§8.1.1) |
| `imports.l4` | the import closure: an imported record, an imported enumeration reached only through that record's field, and an imported helper lowered to a toplevel (R1) |
| `all-string-record.l4` | a record every field of which is a `STRING`, so R11 elides the structure itself and the field that carried it (§8.11 addendum) |
| `fixtures.l4` | directives that test against NAMED fixtures — nullary, unary, and a helper wrapping an exported call — each reached only from a directive (§8.1.3); its last two directives are skipped on purpose, so the golden also pins their numbering |
| `or-leaves.l4` | an exception `a OR b OR c` beside a twelve-constructor enum: the gate's conditions are the leaves, so dropping `b` or `c` from the shipped rule fails `clerk test` (§8.4) |
| `guarded-leaf.l4` | a leaf that raises (`10 / instalments` at zero) where its rung is decided by the first leaf: the gate stays at rung level, says why, and still tests zero (§8.4) |
| `raising-witness.l4` | a rule that raises at an input the gate would test: one gate falls back to the rungs and its note quotes the error and the input, and one cannot be built, which stderr says, quoting the error (§8.4) |
| `raising-helper.l4` | a ladder whose later condition divides by zero, through a rule it calls, where the first condition already gives the answer: no gate is built, and the reference rendering is emitted instead of the ladder, as for a division written in the condition; a control whose first arm another input reaches keeps its gate; and a rule whose first condition, as written, another input makes hold gets its gate at rung level (§8.4) |

The two ports compile **unchanged** from their OpenFisca originals — the same
L4 file feeds both backends, and what makes it Catala-clean is R11 rather than
any edit. The originals stay where they are (the OpenFisca goldens pin them);
these copies exist so this directory is self-contained.

The module name Catala sees comes from the **output file's** basename, with its
first letter capitalised — not a CamelCasing of it, so no file named
`flat-tax.catala_en` can host any module at all. These goldens are named after
their L4 sources, so the harness stages each one, under the name its own
`> Module` line claims, in its own numbered scratch subdirectory
(`flat-tax.catala_en` declares `Module FlatTax`, and is staged as
`06-flat-tax/FlatTax.catala_en`).
Each golden keeps its own directory so that two staged files can never overwrite one another.
The number matters: Catala 1.3.0's `clerk test` silently skips a directory whose name is another staged directory's name plus a dash and a suffix, as `bands-boolean-only` is of `bands`.
No two goldens may declare the same module, because 1.3.0's clerk stops with "Conflicting module name".
`bands.catala_en` and `bands-boolean-only.catala_en` are two renderings of one source, so the second is generated with `-o bands_boolean_only.catala_en` and says `> Module Bands_boolean_only`.
The other goldens are compared against stdout, where the module name comes from the L4 basename.

`l4 export catala -o` rejects an output basename that cannot be a Catala module name,
rather than writing a file the toolchain will refuse.

### `not-ok/`

| file                             | why it is refused                                                                                              |
| -------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `otherwise-not-last.l4`          | an `OTHERWISE` before a `WHEN` shadows it under first-match; an if/else chain assembled arms-then-default would not |
| `otherwise-not-last-enum.l4`     | the same, over constructor patterns, where Catala's `-- anything` must be written last                          |
| `local-name-shadow.l4`           | two `WHERE` locals mangle to one Catala identifier, and Catala's `let` shadows silently                         |
| `elided-string-compared.l4`      | whole-record equality reads the field R11 elided, so Catala compares a narrower record than L4 does (§8.11)      |
| `enum-constructor-collision.l4`  | two enumerations' constructors mangle to one capitalised name, which Catala reports as ambiguous                 |
| `export-chain-broken.l4` | an un-`@export`ed caller of an `@export`ed callee: the scope call would land outside any scope, which `catala typecheck` rejects (§8.1.1) |
| `export-chain-combinator.l4` | the same condition at the other emission site — an `@export`ed decision passed as a combinator's function argument |
| `duplicate-type-name.l4` | two imported modules each declare a `Thing`; L4 tells them apart by unique and one flat Catala namespace cannot (§8.1.2). Its two sibling modules are `duplicate-type-{a,b}.l4` |
