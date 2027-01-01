# An input for a whole section

Checked against `unstable` 3e958e4345 on 2026-12-29: its code, fixtures and built `l4`.
`main` (release 1.7.126) has none of it and refuses the example; whether it takes this is not decided.

A `GIVEN` under a section heading declares an input once, for every rule.
No call passes it on; the question supplies it with `WITH`.
It replaces `ASSUME` (now `lint/deprecated-assume`), which the file cannot supply.

```l4
§ `Voting`
    GIVEN age IS A NUMBER

`is adult` MEANS age AT LEAST 18

GIVETH A BOOLEAN
`may vote` MEANS `is adult`

#EVAL `may vote` WITH age IS 17    -- FALSE
#EVAL `may vote`                   -- stops
```

## Where `main` answers something else today

On `main` an indented `GIVEN` belongs to the first definition under the heading.
`main`'s tree has no such file.

| in the file                                                                                   | on `main`                                                                 | here                                                                         |
| --------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| `age MEANS 40` outside the section, whose first rule does not read `age`                      | the later rules use 40                                                    | they read the input                                                          |
| a definition straight after the `GIVEN`: the example without its `GIVETH` and its `WITH` line | `` `may vote` 17 `` is answered, and `` `may vote` `` prints `<function>` | the first is refused, the second stops                                       |
| `GIVEN T IS A TYPE` and `x IS A T`                                                            | `T` is any type                                                           | `T` is [only a name](types-with-only-a-name.md); `WITH x IS 3` is refused    |
| a duty `MUST pay n PROVIDED n AT LEAST 10`, and an input `n` in another section               | `n` is any amount                                                         | `n` is that input; `#TRACE` stops, with only `lint/action-pattern-reference` |

## What it needs first

- [The nearest definition wins](../done/SECTION-LEXICAL-SCOPING-SPEC.md), its B1, B5 and B6, for B2 and B3.
  On `main` nothing hides a name of the file, not even an own input: with `x MEANS 3`, `GIVEN x IS A STRING` and `f x MEANS x PLUS 1`, `f "a"` is 4.
- Exports that collect what called rules read, for B9 (`main`: `check/export-assume-reached`).

Not needed: fields read by bare names (they would hide it too).

## The rules

An own input stands in a rule's `GIVEN`; fixtures are under `jl4/examples/`.

- B1. A `GIVEN` straight after a heading and further right than its `§` is the section's.
  Any other, even a second indented one, is the next declaration's (`ok/section-given-indented.l4`); at column 1, on a first `DECLARE` or `ASSUME` that does not use it, it is refused (`check/misattached-section-given`).
- B2. Every rule in the file, above or below, can read the input by its bare name (`ok/section-given-sibling-visible.l4`).
  Of several of one type the nearest wins; if none is nearer, `x` is refused (`check/ambiguous-identifier`).
  One of another type stays a candidate, and the use decides: with `x` a `NUMBER` in section A and, below, a `STRING` in B, there `z MEANS x EQUALS 3` reads A's, silently, and `y MEANS x` is refused without a `GIVETH`.
  An imported `x` of that type counts as equally near: B's own is then refused, except as `` `B`.x `` (legalese/l4-ide#1584).
  The same name from the rule's `WHERE`, `WHEN` or `GIVEN … YIELD` hides the input, silently, and never reaches the rules called; from a `LET` it is refused (`check/let-over-section-input`, `not-ok/tc/let-over-section-input.l4`).
- B3. An own input may not repeat the name of an input of its own or an enclosing section (`check/restated-section-binder`).
  In another section it may, but never reaches the rules called: with `g MEANS x TIMES 10` in section A and `h x MEANS g PLUS x` in B, `h 1` and `h WITH x IS 1` stop for want of A's `x`.
  With `(g WITH x IS x) PLUS x`, `h 1` is 11.
- B4. A `WITH` gives its values to the rule and every rule it calls, directly or not, up to a call that gives another (`ok/section-given-discharge.l4`, `-across-sections.l4`).
  Own inputs must then be named too (`check/missing-named-arguments`), not positional (`parse/unexpected-WITH`).
- B5. In a rule, a section input left out of the `WITH` is passed on as the rule has it.
  Values are worked out from what the rule has, not from each other: given `total MEANS fee TIMES rate` and `doubled MEANS total WITH fee IS fee TIMES 2`, `doubled WITH fee IS 5, rate IS 3` is 30.
- B6. Refused in a `WITH`: a value not of the `GIVEN` line's type (`check/type-mismatch`); a section input that the rule and its calls do not read, or always supply (`check/unread-implicit-supply`); any other name (`check/unknown-identifier`, or `check/not-a-function` without own inputs).
- B7. If the answer needs one that nobody supplied, even a `MAYBE`, `#EVAL`, `#ASSERT` and `#TRACE` stop and name it (`eval/stuck`); `l4 check` says nothing.
  But a list or record holding it is an answer: `LIST x, 1`.
- B8. A rule passed as a value keeps the section inputs of the place that names it (`ok/section-given-reader-as-value.l4`).
  A computed field takes those of the place that reads it (`-computed-field.l4`): a record made under `rate IS 2` and read under `rate IS 10` uses 10.
- B9. An `@export` asks for its own inputs and each section input that it reads, also through its calls, even one always supplied: `f n MEANS (g WITH x IS n)` asks for `x`.
  A request cannot tell two of one name apart, so B3's way out fails: rename one.
  Refused: one with an own input's name (`check/export-assume-name-clash`); two of one type (`check/ambiguous-root-binders`).
  One of a function type draws a warning (`check/export-function-input`), and no deployment.
- B10. Across an `IMPORT` a section input can be read, not supplied: a called rule that needs it stops; a `WITH` for it, or an `@export` that reaches it unsupplied (`check/implicit-crosses-import`), is refused.
- B11. `WITH` goes by what the called rule reads.
  Two of one name and type are refused (`check/ambiguous-root-binders`; `check/ambiguous-implicit-supply` if the caller's is a third): supply one inside the rule (B3).
  Of two types, a value that fits only the one not read is refused (`check/misdelivered-implicit-supply`).

## Who decided

Meng ruled on 2026-09-04: `ASSUME` is deprecated; B1; B3; "all positional or all by-name"; two sections' inputs of one name are two, and what reads both is refused; `WITH` the only override.
On 2026-09-05: computed fields; B10's refusal.
On 2026-09-07: B6's type check; values are to cross an `IMPORT` (not built).

Our build departs from rulings: a question without a `WITH` may read two of one name; a rule may repeat another section's.
Chosen in building: B1's limit to `DECLARE` and `ASSUME`; B8's rule as a value.

## What it touches: questions to ask

Do files without section inputs run as fast?
Do `prove`, `coverage` and `explore` try values for one?
Do exports follow a `WITH` inside a rule?
Catala, docassemble, Blawx and OpenFisca refuse it; DMN reports a blocking loss.

## Known faults

| issue                | fault                                                                                                                                                       |
| -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| legalese/l4-ide#1577 | of an input given twice in a `WITH`, the second value is silently dropped                                                                                   |
| #1578                | with `x` in two sections, `g WITH x IS 1` in a third is ambiguous though `g` reads one; so `l4 batch` can fail on every row                                 |
| #1579                | an `@export` with two of one name and different types passes `l4 check` and answers no row; so does `f MEANS (g WITH x IS x) PLUS x`, with both of one type |
| #1580                | a `WITH` on a `WHERE` definition is refused; a name only in the head escapes B3                                                                             |
| #1585                | a `WHERE` or `LET` name that its neighbour reads is ambiguous                                                                                               |
| #1568                | `BUT WITH` cannot copy an input declared further down                                                                                                       |
| #1496                | rules returning a function, printed contracts, B10's message                                                                                                |

## Tests to take

Those above; under `not-ok/tc/`, `section-given-misattached.l4`, `-restated.l4`, `-supply-type.l4`, `-unread-supply.l4`, `-ambiguous-parent.l4`, `-ambiguous-supply.l4`, `-root-ambiguous.l4`, `-misdelivered-supply.l4`; under `ok/`, `section-given-fruit.l4`, `-nesting.l4`, `-bridge.l4`, `-import-call.l4`, `-import-1115.l4`, `-import-1118.l4`; under `not-ok/import/`, `export-refused.l4`, `binder-refused.l4`, `chain-refused.l4`; `jl4/tests-cli/CliTest/WithOverride.hs`.
On `main`, `-fruit` and `-bridge` pass: give each heading a second rule that reads the input.

## The design record

Rulings: `specs/todo/IMPLICIT-PROPS-DESIGN.md` §11.
Reasons: `specs/todo/PROPS-REDTEAM-2026-09-03.md` §2 and §5.
