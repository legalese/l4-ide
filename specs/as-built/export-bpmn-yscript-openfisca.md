# Exports to BPMN, yscript and OpenFisca

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures, and runs of its `l4`.
`main` (release 1.7.126) has no `l4 export`.
What all exports share is in [exports](exports.md).
A rule says what is right, and "Ours" under it says where our build does otherwise.
That, and every known fault, is silent: the exit status is 0, and no note says it.
Numbers such as #1493 are issues of legalese/l4-ide.

## Part 1: BPMN, a drawing of one contract rule

```l4
DECLARE Person IS ONE OF Ann, Bob
DECLARE Act IS ONE OF deliver, cancel

GIVETH A DEONTIC Person Act
sale MEANS
  PARTY Ann MUST deliver WITHIN 10
  LEST PARTY Bob MAY cancel WITHIN 5
```

`l4 export bpmn sale.l4` draws a lane for each party and one, "(unassigned)", for start and ends; a task "MUST deliver" with a timer of ten days; then "MAY cancel".

### The rules

- P1. A contract rule is one that gives a `DEONTIC`, however it is written.
  `--rule NAME` may be left out where one draws all the others and none hands over to it.
  Ours does not see a `BRANCH`, a bare name or call of a rule, or an `IF` that leads only to named rules, `FULFILLED` or `BREACH`: it may draw another instead (#1493).
- P2. A party is a lane; a duty, permission or ban is a task.
  When time runs out, an event on its edge stops the task.

  |              | after the act           | when time runs out      |
  | ------------ | ----------------------- | ----------------------- |
  | `MUST`, `DO` | `HENCE`, or "Fulfilled" | `LEST`, or "Breach"     |
  | `MAY`        | `HENCE`, or "Fulfilled" | `LEST`, or "Fulfilled"  |
  | `SHANT`      | `LEST`, or "Breach"     | `HENCE`, or "Fulfilled" |

  `RAND` is a parallel gateway; `ROR`, `IF`, `BRANCH` and `CONSIDER` are exclusive.

- P3. `WITHIN 10` is a timer of ten days, with a note; `--deadline-unit refuse` draws none.
  Any other deadline (`0`, a fraction, a name, `BEFORE` a date) is a condition in L4 text, with a blocking note.
  Without `WITHIN`, the event says that nothing reaches it.
  Ours makes `WITHIN 0` a timer that fires at once; in L4 an act that day is in time (#1493).
- P4. A condition that is one decision, given only the drawn rule's inputs of the same names (``IF `is large` price``), becomes a task before the gateway, which names that decision in the file of `l4 export dmn`.
  Any other, `NOT` too, stays L4 text, except where a rule that hands over to itself is asked whole (`regcf.l4`).
  Ours looks at no value: `` `is large` 7 `` and `` `is large` (o's price) `` ask about `price` (#1616).
- P5. Each task has a blocking note (F1).
- P6. A rule with `UNTIL` or `EXPIRES` is refused.
- P7. `PROVIDED` is a condition in L4 text on the way after the act (notes F3, blocking, and F4, lossy).
  Ours puts a ban's on the other way, so any act is a breach (#1493).
- P8. A `HENCE` or `LEST` into a rule goes on with it and the values given to it.
  Ours loses the values: ``(`owes delivery` Ann 5) RAND (`owes delivery` Bob 9)`` is a lane "who" with one task twice (#1493).
  It ends at a rule that is not seen (P1), imported, of a `WHERE`, or an input (#1493), at `COMMIT`, `RECORD`, `ATTEST` (#1596) and `REFUSE` (#1179).

`EVERY`, `AFTER`, `WITHIN 2 days` (not on `main`): [users' page](../../doc/exports/dmn-bpmn.md).

### Known faults

- `BREACH BY Bob BECAUSE "…"` is "Breach" (#1493).
- Of two rules of one name, `--rule` takes the first (#1493).
- With `WHERE seller MEANS Ann`, "seller" is a lane beside Ann's (#1493).

### Who decided, needs, tests

Meng ruled on 2026-08-01 that the file opens in Camunda Modeler, never gets stuck, need not run, and hands decisions to DMN; nobody is named for the rest.
`main`'s state graph will not do: `RAND` and `ROR` look alike, and a `HENCE` into a named rule or `IF` ends it.
Self-contained, `jl4/examples/bpmn/`: `offering` (with bans), `handover`, `consultation`, `option`; none has `PROVIDED`.
Record: [PROCESS-TRACK](../todo/lexipedia-superset/PROCESS-TRACK.md) §3, §5, §8.

## Part 2: yscript, a consultation

In yscript, AustLII's DataLex asks a user for facts and explains its answer.

```l4
ASSUME `rent is late` IS A BOOLEAN
ASSUME `notice was given` IS A BOOLEAN

@ref Housing Act 1988 s 8
@export
`the landlord may evict` MEANS `rent is late` AND `notice was given`
```

```text
RULE Housing Act 1988 s 8 PROVIDES
the landlord may evict ONLY IF
    rent is late AND
    notice was given
```

### The rules

- Y1. Each `@export` rule, and each that it reads, is one `RULE`; the names are the text, and the last `@ref`, if there is one, the label.
  Two rules with one `@ref` get one label.
- Y2. A fact is an `ASSUME` or an input of a section, a `BOOLEAN`; no `RULE` provides it, so DataLex asks for it.
- Y3. Only `AND`, `OR` and names.
  All else is refused, in one run: `NOT`, `TRUE`, a rule with inputs, one that reads itself, an imported name.
- Y4. `AND` inside `OR`, or the reverse, is written in brackets.
  That DataLex reads them so, or takes a label twice, is not confirmed.
- Y5. A name stands for one thing, and a thing has one name; what cannot be written so is refused.
  Ours writes (#1493):
  - two rules `is in order` of two sections as two `RULE`s for one proposition, and two such facts as one question (`main` refuses to read such a name);
  - a rule with a second name (`AKA`), or read as `` `Part 1`.`is in arrears` ``, under the name read first; read by the other, it is a question;
  - `AND`, `OR`, `ONLY IF`, `PROVIDES` or a line end in a name or `@ref`: `` sold OR `(lost AND found)` `` is three facts.

### Who decided, needs, tests

Meng asked for it on 2026-09-21.
Refusing `NOT`, whose spelling nobody could look up, and writing all or nothing are "ruled"; the record names nobody.
Only the inputs of a section need what `main` lacks.
Self-contained: `jl4/examples/yscript/`, and `yscript-*.l4` in `jl4/tests-cli/fixtures/`.
Record: [YSCRIPT-EXPORT-SPEC](../todo/YSCRIPT-EXPORT-SPEC.md), R1 to R5.

## Part 3: OpenFisca, a Python module

```l4
DECLARE Person HAS
  income IS A NUMBER
  `is resident` IS A BOOLEAN

@export Income tax
GIVEN p IS A Person, period IS A STRING
GIVETH A NUMBER
`income tax` p period MEANS
  IF p's `is resident` THEN 0.2 * p's income ELSE 0
```

becomes, with input variables `income` and `is_resident`:

```python
class income_tax(Variable):
    value_type = float
    entity = Person
    definition_period = MONTH
    label = 'Income tax'
    def formula(person, period):
        return np.where(person('is_resident', period), (0.2 * person('income', period)), 0)
```

### The rules

- O1. The first input that is a record is the entity; every field and other input is a variable, an input `rate` of two rules one.
  An input named `period` makes it monthly; without one it is `ETERNITY`, which OpenFisca can calculate only at a month.
- O2. A record with a `LIST OF` another record is a group, for `sum`, `count`, `any` and `all`.
- O3. Law that changes by date has three fixed forms, with examples: `incometax` (`@desc parameter …`), `scale` (`@desc scale …`, brackets), `dated` (`period reaches`).
- O4. Refused, one fault of each rule at a time: `REFUSE`, dates, `MAYBE`, a list of numbers, a named value outside `CONSIDER` (`p's status EQUALS Married`), a `CONSIDER` without `OTHERWISE`, recursion, `WHERE`, `LET`, `ROUND`, a computed field, an input of a section, a call of a rule without `@export`, two names that become one in Python.
  Ours takes two records, or enums, of one name for the last of them: if the second `Person` has a `BOOLEAN` `income`, the tax on 3,000 is 0.2 (#1493; `main` refuses the file).
- O5. A fact not supplied is 0, `FALSE`, empty text or the enum's first value, where L4 says what it needs.
- O6. OpenFisca calculates otherwise, which the export should say and ours does not:
  - Numbers are 32-bit floats (#1493).
    A limit met exactly can fail: `income TIMES 0.12 AT LEAST 0.6` at 5 is `False`.
    So can one above 16,777,216 (a date written 20260401): `income GREATER THAN 20000000` at 20,000,001 is `False`.
  - Dividing by zero, where L4 stops, gives `inf` or `nan`, so a plain yes or no: with both 0, `a / b AT LEAST 1` is `False`, its `NOT` `True`.
  - `7.5 MODULO 2`, an error in L4, is 1.5.

### Who decided, needs, tests

No specification; the record names nobody.
It needs nothing that `main` lacks.
Self-contained: `jl4/examples/openfisca/`, with `expected/`, `roundtrip_check.py` and, in `not-ok/`, 63 refused files; all but `band-swapped`, `desc-scale-injection`, `scale-tax-redefined` and `scale-unordered` pass `l4 check` on `main`.
None is for `REFUSE`, a named value, a missing `OTHERWISE` or an input of a section.
Record: [L4-OPENFISCA.md](../../jl4/examples/openfisca/L4-OPENFISCA.md) and [the users' page](../../doc/exports/openfisca.md).
