# Export to DMN: decision tables

Checked against `unstable` 3e958e4345 on 2026-12-29 and 30: its code, and about 2,000 files run by it and by the engines of our CI, KIE 8.44.0 and Camunda 8.7.6.
D1, D4, D6, D8, D10, D11, D14 to D16, D18 and D19 were mended after that, and the forms they give were run again on both engines on 2027-01-01 (#1619, #1620, #1621, #1628).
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
  A rule that depends on one of the last kind asks the caller for its value, as an input, and has a blocking note.
- D2. A body that is `IF`, `BRANCH` or `CONSIDER`, also with a `WHERE`, is a table; any other, such as `a AND b`, is an expression.
  Each answer, also of an inner `IF`, is a row, which holds every condition on the way to it; that those before it failed is said by its place.
- D3. The hit policy is `UNIQUE` if the conditions exclude each other by their form (values of one `IS ONE OF`; `< 10` and `>= 10`); `OTHERWISE` is then the default output.
  Else it is `FIRST`, and `OTHERWISE` a last row of `-`.
- D4. A column is what is compared with a fixed value (`p.age`, `>= 18`); any other condition (`x GREATER THAN y`) is a column that must be `true`, or `false` under `NOT`.
  Two conditions of one row on one column both stay: joined (`[100..200)`), or the second in a column of its own.
  So the row of an arm that nobody can reach never holds, and is left out where its conditions contradict each other: in `IF NOT minor THEN (IF minor AND student THEN "exempt" ELSE "pays") ELSE "child"`, "exempt" has no row, because it asks `minor` to be `false` and `true`.
- D19. KIE works out every column before it looks at a row, so a condition that can stop carries what L4 asks before it.
  In `IF n EQUALS 0 THEN "none" ELSE IF total DIVIDED BY n AT LEAST 5 THEN …` the second column is `if n = 0 then null else total / n`; so for every earlier arm, and for a guard beside it (`n GREATER THAN 0 AND …`).
  FEEL's `if` works out only the arm that it takes, both engines stop at the first false side of an `and`, and a table works out only the output of its row.
  A later row that asks the same shares the column.
  Without the guard KIE fails for 0, and with `MODULO` Camunda too.
- D5. A record is a type with components; an `IS ONE OF` is text with a list of values; a `LIST OF` is `Any`.
  The caller supplies no computed field: a decision `p_hydrated` adds it to `p`.
- D6. Inputs of one name and one type in several rules are one input; with two types they are `x` and `x_2`, with a blocking note.
  Where two sections declare it, each in its own `GIVEN`, they are two.
  A rule that can refuse has an input of its own, except one that it hands on, unchanged, to a rule beside it: in L4 the two are always one value, so they are one input, and `D-PARAM-AS-INPUT` says so (77 numbered inputs of 15 example files went that way, counted 2027-01-02).
- D7. [Names](../../doc/exports/dmn-bpmn.md#what-they-consume) keep ASCII letters, digits and `_`, and `label` has the L4 name.
  Of two that become one, one gets `_2`, with a lossy note.

### Calls

- D8. The value given to a call is in the model.
  A rule is a decision, under its own name and with its own inputs, and a caller that gives it its own inputs of the same names reads that decision.
  Where a caller gives it anything else, a function stands beside the decision, `adult (as a function)`, and that caller uses it: `adult_as_a_function(age: buyer)`.
  The logic is written once, in the function, and the decision is the one call `adult_as_a_function(age: age)`; an input that the rule does not read is given as `null`.
  Each rule to which a function hands its inputs has such a function too, because inside a function the inputs are parameters.
  So `all (GIVEN q YIELD adult q) people` is `every q_elem in people satisfies adult_as_a_function(p: q_elem)`.
  If the source has a name that reads like the function's when only letters and digits count, the function is `adult (as a function 2)`, and so on.
  The FEEL name of a function begins with a capital where the L4 name begins with a lower-case `or` or `and`, `Original_price_as_a_function(n: n)`, because Camunda 8.7.6 reads the `or` of a called name as the operator and refuses the file; if the module has that name, a number is added.
  A rule to which its callers give two or more different argument lists, the caller's own input counting as one, is the function `adult` and no decision, as before: no one set of inputs is its own, and nobody can ask for it by name.
  A rule marked `@export` is a decision even then, because its author offers it as a question, and the function stands beside it.
  The rest of the model is what it is without the mark: the ids and names of such a rule are given out last, its callers use the function, no service takes it in, and it shares an input of the same name only if the type is the same.
  A decision keeps its own logic in three cases: in the Markdown form, which has no functions; for a rule about an obligation, whose table the process export reads (D18); and where the function's text has no FEEL form.
  The old form (2027-01-01, in no release) made the rule a function and took the decision away.
  It was dropped because questions went with it: the one caller of `` `the position on the will` `` in `sg-wills.l4` says that the will was not revived, so nobody could ask about a revived one; 457 rules in 172 of the example models had lost their decision, and Reg CF four of its seven decision services.
  A called rule that can refuse, or lacks a case, stays a decision, and the call is L4 text with a blocking note (D9).

### Where FEEL differs

- D9. What has no form in FEEL stands there as L4 text, with a blocking note, and, with [exceptions](../../doc/exports/dmn-bpmn.md#what-doesnt-survive), neither engine then loads the file.
  Each rule that uses one holding such text, directly or through others, has a blocking note too, `D-USES-NONFEEL`: where the text is a table's default, KIE loads the file, gives `null` there and goes on, and the rule that reads it can say "no" for "yes".
  Among others: recursion, a `WHERE` with inputs, `LET` in an arm, `IS ONE OF` with `HAS`, `filter`, `map`, sets, functions on text, `DATE_YEAR`, `EXPONENT`, a `MAYBE` in a `MAYBE`, a call with `WITH`, a rule of an imported file (its constants are copied).
  Ours also, though FEEL could say it: a `CONSIDER` in a larger expression, or on a `MAYBE` with `OTHERWISE`; a computed field of a list's members or of an inner record; a call, with values, of a rule that can stop or refuse (#1286).
- D10. FEEL has only `null` for "no answer", and a condition takes it as false.
  `REFUSE "…"` is `null`, its sentence the `description` of the row; a division by zero is `null` or a failure.
  A case that a `CONSIDER` leaves out is a row of its own with `null`, or an outer `ELSE` or `OTHERWISE` answers.
  A note, `D-REFUSE` or `D-PARTIAL`, stands on each rule that can meet it, blocking unless every caller reads it in an arm of a condition.
  So a `CONSIDER` with only `car` and `van` in `IF late THEN … ELSE 0` has a row `true`, `-`, `null` before the last, and a late `lorry` gets no 0.
  A division in an arm is noted unless a condition on the way to it says that the divisor is not zero: `IF n LESS THAN 0 THEN 0 ELSE total DIVIDED BY n` is `null` for 0, and its reader takes the `ELSE`.
  `MODULO`, which L4 refuses for a number that is not whole, is noted unless both numbers are whole by their form.
  That note is always blocking, because an engine works on with the fraction and no `null` comes that a condition could catch.
  The note does not keep a rule from being a function.
- D11. `NOTHING` is `null` and `JUST 5` is 5, with a lossy note; a `CONSIDER` on it is `if x != null then … else …`.
  The prelude's comparison with `NOTHING` is `FALSE`, and FEEL's `null`, so `m AT LEAST JUST 5` is `m != null and m >= 5`; `m AT LEAST n` asks it of both.
- D12. A fact left out makes L4 say what it needs.
  KIE skips the decision, even where the fact is not needed, or is a `MAYBE`, which must be sent as `null`; Camunda takes `null`, so `OTHERWISE` answers.
- D13. FEEL keeps 34 digits, L4 exact fractions, so a limit met exactly can fail: `total DIVIDED BY 3 TIMES 3 AT LEAST 100` is false at 100.
  Camunda hands back a whole number from 2^63 up as another one.
  Ours reports none of this, nor D12, except a whole number of that size written in a rule that gives a number (`D-BIGWHOLE`, blocking, for Camunda).
- D14. `YMD 2024 2 29` is `date("2024-02-29")`, and days are counted by a duration; right on both engines:

  | L4                                             | FEEL                                       |
  | ---------------------------------------------- | ------------------------------------------ |
  | `served PLUS 14`                               | `served + 14 * duration("P1D")`            |
  | `paid MINUS served`                            | `(paid - served) / duration("P1D")`        |
  | ``Day paid MINUS Day (`add months` served 1)`` | `(paid - (served + duration("P1M"))).days` |

  L4 takes the whole day of a sum, so a number of days that is not written out is `floor(n)` after `PLUS` and `ceiling(n)` after `MINUS`.
  The sum of two dates, and a number less a date, have no form (blocking).
  Not reported: Camunda 8.7.6 compares two `DATETIME`s that are one instant in two zones by their local times, so `=`, `>=` and `<=` can be wrong there; KIE is right (measured 2027-01-02).
  `a - b >= duration("PT0S")` is right on both, but it is null for a date and time that is sent as a text, which `a >= b` compares rightly in one zone, and JSON has no other form for one.

- D15. `RULES EFFECTIVE DATE` is an input, and a chain from the newest date to the oldest is one `UNIQUE` table of ranges of dates.
  `TODAY` is an input too, with an advisory note, `D-TODAY`; in a file with no `TIMEZONE IS`, where L4 stops at it, each rule that reads it has a blocking one.
- D16. What is put into an expression keeps its brackets: the last line of D14, and `(x = 1) = (y = 1)`.
  Camunda refuses a file with `x = 1 = (y = 1)`.

### Flavours, and Markdown

- D17. Each `§` with a rule that reads another is also a decision service; only `--flavor kie` may call one, which Camunda refuses.
- D18. `dmn-md` writes only tables.
  Whatever it omits, tables with `null` or a date also, is a comment, `<!-- OMITTED: … -->`, and a blocking note; `UNIQUE` with a default becomes `FIRST`.
  A table with the text `"-"`, whose cell would mean "anything", or a text with a comma, a bar or a blank at an end, is omitted so too.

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
`silent-faults.l4` there has one rule for each of the faults that were mended.

## The design record

[DMN-EXPORT-PROGRAM-MODEL-SPEC](../todo/DMN-EXPORT-PROGRAM-MODEL-SPEC.md): D2 to D5 in §3, §4; D7 in §5; D8 in §2.1, §6, §17; D10 and D19 in §2.4; D17 in §13; D15 in §15.
