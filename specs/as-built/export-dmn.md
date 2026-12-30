# Export to DMN: decision tables

Checked against `unstable` 3e958e4345 on 2026-12-29 and 30: its code, and about 2,000 files run by it and by the engines of our CI, KIE 8.44.0 and Camunda 8.7.6.
`main` (release 1.7.126) has no `l4 export`.
What all exports share: [exports](exports.md).
A rule says what is right, and "Ours" under it where our build does otherwise.
_Silent_: exit status 0, and no note or an `advisory` one.

DMN is decisions as tables, for people to read and engines to run.
A _decision_ is a value with a name; _input data_ comes from the caller; a _business knowledge model_ (a function) is called with values; FEEL is the language of the expressions.

```l4
DECLARE Kind IS ONE OF car, van, lorry
GIVEN k IS A Kind, days IS A NUMBER
GIVETH A NUMBER
fine MEANS
  CONSIDER k
  WHEN car THEN 10
  WHEN van THEN days TIMES 5
  OTHERWISE 50
```

`l4 export dmn fine.l4` gives inputs `k` and `days`, and a table `fine` with rows `"car"`, 10 and `"van"`, `days * 5`, and default output 50.

## The rules

### What becomes what

- D1. The file is one model, and each rule, with `@export` or without, a decision.
  Left out, with a note: a rule used only by `#EVAL` and its like (`--include-tests` keeps it), a contract rule that nothing calls (ours keeps one that is only a call), and a rule under a rule date of its own (`EVAL UNDER RULES EFFECTIVE AT`).
  Ours makes the last kind an input of its readers, with no note there (#1621).
- D2. A body that is `IF`, `BRANCH` or `CONSIDER`, also with a `WHERE`, is a table; any other, such as `a AND b`, is an expression.
  Each answer, also of an inner `IF`, is a row, which holds every condition on the way to it; that those before it failed is said by its place.
- D3. The hit policy is `UNIQUE` if the conditions exclude each other by their form (values of one `IS ONE OF`; `< 10` and `>= 10`); `OTHERWISE` is then the default output.
  Else it is `FIRST`, and `OTHERWISE` a last row of `-`.
- D4. A column is what is compared with a fixed value (`p.age`, `>= 18`); any other condition (`x GREATER THAN y`) is a column that must be `true`, or `false` under `NOT`.
  Two conditions of one row on one column both stay: joined (`[100..200)`), or the second in a column of its own.
  So the row of an arm that nobody can reach never holds, or is left out: in `IF NOT minor THEN (IF minor AND student THEN "exempt" ELSE "pays") ELSE "child"`, the first row has `minor` twice, `false` and `true`.
  Ours loses the second where a condition must first be false and then true: an adult student is "exempt" (silent, #1628).
- D19. KIE works out every column before it looks at a row, so a condition that can stop carries what L4 asks before it.
  In `IF n EQUALS 0 THEN "none" ELSE IF total DIVIDED BY n AT LEAST 5 THEN …` the second column is `if n = 0 then null else total / n`; so for every earlier arm, and for a guard beside it (`n GREATER THAN 0 AND …`).
  FEEL's `if` works out only the arm that it takes, and a table only the output of its row.
  Ours writes `total / n`: for 0 KIE fails, and with `MODULO` Camunda too (silent, #1628).
- D5. A record is a type with components; an `IS ONE OF` is text with a list of values; a `LIST OF` is `Any`.
  The caller supplies no computed field: a decision `p_hydrated` adds it to `p`.
- D6. Inputs of one name and one type in several rules are one input; with two types they are `x` and `x_2`, with a blocking note.
  Where two sections declare it, each in its own `GIVEN`, they are two.
  Ours gives a rule that can stop (D10) its own: the caller must supply `total` and `total_2` (lossy notes).
- D7. [Names](../../doc/exports/dmn-bpmn.md#what-they-consume) keep ASCII letters, digits and `_`, and `label` has the L4 name.
  Of two that become one, one gets `_2`, with a lossy note.

### Calls

- D8. The value given to a call is in the model.
  A rule that every caller gives its own inputs of the same names is a decision.
  Any other is a function, called `adult(age: buyer)`, and so is each rule to which such a function hands its inputs.
  Ours makes a function only of a rule called with two different values, and else drops the value (silent, #1619).
  `adult buyer`, where `adult` has `GIVEN age`, asks about an input `age`.
  `qualifies ann AND qualifies bob`, where `qualifies p` calls `` `net income` p ``, takes both incomes from an input `p`.
  `all (GIVEN q YIELD adult q) people` asks about one input for each member, unless `q` has the name that `adult` gives.

### Where FEEL differs

- D9. What has no form in FEEL stands there as L4 text, with a blocking note, and, with [exceptions](../../doc/exports/dmn-bpmn.md#what-doesnt-survive), neither engine then loads the file.
  Among others: recursion, a `WHERE` with inputs, `LET` in an arm, `IS ONE OF` with `HAS`, `filter`, `map`, sets, functions on text, `DATE_YEAR`, `EXPONENT`, a `MAYBE` in a `MAYBE`, a call with `WITH`, a rule of an imported file (its constants are copied).
  Ours also, though FEEL could say it: a `CONSIDER` in a larger expression, or on a `MAYBE` with `OTHERWISE`; a computed field of a list's members or of an inner record; a call, with values, of a rule that can stop or refuse (#1286).
- D10. FEEL has only `null` for "no answer", and a condition takes it as false.
  `REFUSE "…"` is `null`, its sentence the `description` of the row; a division by zero is `null` or a failure.
  A case that a `CONSIDER` leaves out is a row of its own with `null`, or an outer `ELSE` or `OTHERWISE` answers.
  A note, `D-REFUSE` or `D-PARTIAL`, stands on each rule that can meet it, blocking unless every caller reads it in an arm of a condition.
  Ours has no such row: a `CONSIDER` with only `car` and `van` in `IF late THEN … ELSE 0` gives a late `lorry` 0 (silent, #1621).
  Nor a note for a division or `MODULO` in an arm: `IF n LESS THAN 0 THEN 0 ELSE total DIVIDED BY n` is `null` for 0, and its reader takes the `ELSE` (#1628).
- D11. `NOTHING` is `null` and `JUST 5` is 5, with a lossy note; a `CONSIDER` on it is `if x != null then … else …`.
  The prelude's comparison with `NOTHING` is `FALSE`, and FEEL's `null`, so `m AT LEAST JUST 5` is `m != null and m >= 5`; `m AT LEAST n` asks it of both.
  Ours writes `m >= 5`, so under `NOT` it takes the wrong arm for `NOTHING` (note on the input only, #1628).
- D12. A fact left out makes L4 say what it needs.
  KIE skips the decision, even where the fact is not needed, or is a `MAYBE`, which must be sent as `null`; Camunda takes `null`, so `OTHERWISE` answers.
- D13. FEEL keeps 34 digits, L4 exact fractions, so a limit met exactly can fail: `total DIVIDED BY 3 TIMES 3 AT LEAST 100` is false at 100.
  Camunda hands back a whole number from 2^63 up as another one (#1628).
  Ours reports none of this, nor D12.
- D14. `YMD 2024 2 29` is `date("2024-02-29")`, and days are counted by a duration; right on both engines:

  | L4                                             | FEEL                                       |
  | ---------------------------------------------- | ------------------------------------------ |
  | `served PLUS 14`                               | `served + 14 * duration("P1D")`            |
  | `paid MINUS served`                            | `(paid - served) / duration("P1D")`        |
  | ``Day paid MINUS Day (`add months` served 1)`` | `(paid - (served + duration("P1M"))).days` |

  Ours writes `served + 14`, which is `null`, so every day is late, and `paid - served`, a duration or a failure (#1620); the last loses its inner brackets and is `null` (#1628); all silent.

- D15. `RULES EFFECTIVE DATE` is an input, and a chain from the newest date to the oldest is one `UNIQUE` table of ranges of dates.
  `TODAY` should be an input too, as the record plans.
  Ours writes the word `TODAY`: KIE refuses the file, and on Camunda a comparison with it is false (blocking note, #1628).
- D16. What is put into an expression keeps its brackets: the last line of D14, and `(x = 1) = (y = 1)`.
  Ours writes `x = 1 = (y = 1)`, which Camunda refuses (silent, #1621).

### Flavours, and Markdown

- D17. Each `§` with a rule that reads another is also a decision service; only `--flavor kie` may call one, which Camunda refuses.
- D18. `dmn-md` writes only tables.
  Whatever it omits, tables with `null` or a date also, is a comment, `<!-- OMITTED: … -->`, and a blocking note; `UNIQUE` with a default becomes `FIRST`.
  Ours writes the text `"-"` as the cell `-`, which means "anything" (silent, #1621).

## Who decided, and what it needs

Meng ruled on 31 July 2026 that the model must run: "the execution is the exhibit".
On 2 August: D1 for a rule date of its own; that a called contract rule whose arms are each one duty is a table of their names; that a rule that calls itself is not drawn as requiring itself.
On 5 September: `null` for `REFUSE`.
The rest, the dropped value of D8 too, is "ruled", and the record names nobody; that D13 has no note is "decided by Claude, pending Meng's review".
Only rule dates (D1, D15) and the inputs of a section need what `main` lacks.

## What it touches

- Does each shape above answer as `l4 run` does, on both engines, and where caller and rule use different names?
- Does [`bpmn`](export-bpmn-yscript-openfisca.md) name the decisions as this export does?

## Known faults

Also left out, silently: a rule with the name of a computed field, and every `@ref` (#1493) and `@desc`.

## Tests to take

`jl4/examples/dmn/`, with `*.cases.json` for the engines, and `etc/kie-dmn-check`, `etc/camunda-dmn-check`; for the faults, the issues.
On `main`, `itemdef-order`, `rounding`, `sumtype`, `unlift` and `deontic-verdict` pass `l4 check`, as do most `export-*` in `jl4/tests-cli/fixtures/`.
Do not copy `expected/unlift.dmn`, which has lost the 100 of `` `net payout` 100 ``.

## The design record

[DMN-EXPORT-PROGRAM-MODEL-SPEC](../todo/DMN-EXPORT-PROGRAM-MODEL-SPEC.md): D2 to D5 in §3, §4; D7 in §5; D8 in §2.1, §6, §17; D10 and D19 in §2.4; D17 in §13; D15 in §15.
