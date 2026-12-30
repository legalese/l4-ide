# A type with nothing in it but its name

Checked against `unstable` 3e958e4345 on 2026-12-29: its code, fixtures and built `l4`.
`main` (release 1.7.126) needs a `HAS` or an `IS` there, and stops at whatever comes next (often `parse/unexpected-GIVEN`).
It has the same type under another spelling, `ASSUME Vessel IS A TYPE`.

`DECLARE Vessel`, with nothing more, makes a type of which only the name is known.
It is for kinds of thing that rules must keep apart and need not describe.

```l4
DECLARE Vessel
DECLARE Port

GIVEN v IS A Vessel
GIVETH A BOOLEAN
`may sail` v MEANS TRUE

GIVEN p IS A Port
GIVETH A BOOLEAN
wrong p MEANS `may sail` p    -- refused: check/type-mismatch
```

## The rules

Most are shown by `jl4/examples/ok/opaque-declare.l4`.

- B1. The type is equal to itself only.
  It may have an `AKA`, be declared below its use, and be imported, like any type.
- B2. It may have parameters: `DECLARE Bag x`, used as `Bag OF NUMBER`.
  The wrong number of them is refused where the type is used (`check/wrong-type-argument-count`).
- B3. So a misspelt `IS` is not noticed where it stands: `DECLARE Conduct IZ STRING` has two parameters, `IZ` and `STRING`.
  A use of `Conduct` is refused; if there is none, nothing is said (`not-ok/tc/opaque-head-absorbs-typo.l4`).
- B4. No value of it can be written; `Vessel` is not one (`check/unknown-identifier`).
  Only an input can stand for one.
  A rule that passes it on, or reads the other fields of a record that holds it, answers; one that needs the value stops (`eval/stuck`).
- B5. `DECLARE Vessel HAS`, with no fields, is something else, on `main` too: that type has one value, `Vessel`.
  If the next declaration begins with a name, as `f MEANS Vessel` does, it is read as a field (`parse/unexpected-MEANS`).
- B6. `ASSUME Vessel IS A TYPE` declares the same type, with a warning that offers `DECLARE Vessel` (`lint/deprecated-assume`).
  So does `GIVEN Vessel IS A TYPE` under [a heading](section-given.md), without a warning.

## Who decided, and what it needs

Meng ruled on 2026-09-05: "Bodiless DECLARE T should parse similar to Haskell `data T` as opaque type."
B2 was chosen in building.
It needs nothing that `main` lacks.

## What it touches: questions to ask

- Parser: does a `DECLARE` whose body is wrong still give the error it gave?
- Exports: what is written for the type, and for an input of it? DMN types such an input `Any`.
- Editor: is `DECLARE` offered for a type name that nothing declares?

## Known faults

- No JSON value is of such a type, so an `@export` that needs one answers no request, and our `l4 check` says nothing.
  `main` warns of it, for the `ASSUME` spelling (`check/export-unsupported-type`); keep that (legalese/l4-ide#1579).
- `l4 export catala` writes a type that Catala refuses (#1493).

## Tests to take

`not-ok/tc/opaque-head-absorbs-typo.l4` needs nothing else.
`ok/opaque-declare.l4` and `doc/reference/types/opaque-example.l4` each have one section with an [input for the whole section](section-given.md).

## The design record

`specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.1.1.
