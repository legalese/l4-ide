# Facts not yet known, in `AND`, `OR` and comparisons

Checked against `unstable` 3e958e4345 on 2026-12-29: its code, fixtures, and runs of its `l4`.
"`main`" is release 1.7.126.

A caseworker knows that a claim came late, and not whether the claimant is resident.
Where the rule needs both, the answer is already no.
`main` stops at the first fact nobody supplied; `unstable` answers where it makes no difference, and else names what to ask.

```l4
ASSUME `is resident` IS A BOOLEAN    -- supplied by nobody

GIVEN `in time` IS A BOOLEAN
GIVETH A BOOLEAN
`has a claim` MEANS `is resident` AND `in time`

#EVAL `has a claim` FALSE    -- unstable: FALSE; main: waits
#EVAL `has a claim` TRUE     -- both: waits for `is resident`
```

"Waits" is the message "I needed to know the value of …" (`eval/stuck`), with exit status 1.

## The rules

- B1. `x` and `y` are unknown `BOOLEAN`s, `n` and `m` unknown `NUMBER`s; "what fails" is `1 DIVIDED BY 0` or a `REFUSE`.

  | Written                                                                                                     | `main`          | `unstable`      |
  | ----------------------------------------------------------------------------------------------------------- | --------------- | --------------- |
  | `x AND FALSE`, `x UNLESS TRUE`; `x OR TRUE`                                                                 | waits: x        | `FALSE`; `TRUE` |
  | `FALSE AND x`, `FALSE UNLESS x`; `TRUE OR x`, `FALSE IMPLIES x`                                             | `FALSE`; `TRUE` | the same        |
  | `x AND TRUE`, `x OR FALSE`, `x UNLESS FALSE`, `TRUE UNLESS x`, `x IMPLIES TRUE`, `x IMPLIES FALSE`, `NOT x` | waits: x        | waits: x        |
  | `TRUE AND x`, `FALSE OR x`, `TRUE IMPLIES x`; `x` alone                                                     | prints `x`      | waits: x        |
  | `x`, a connective, `y`                                                                                      | waits: x        | waits: x, y     |
  | `x`, a connective, what fails                                                                               | waits: x        | waits: x        |
  | what fails, a connective, `x`                                                                               | fails           | fails           |
  | `n` and 3 or 0, either first, with a comparison, `PLUS`, `MINUS`, `TIMES`, `DIVIDED BY`, `MODULO`           | waits: n        | waits: n        |
  | `n` and `m` with these                                                                                      | waits: n        | waits: n, m     |
  | `n` and what fails, either first, with these                                                                | fails           | fails           |
  | `n EQUALS n`                                                                                                | waits: n        | `TRUE`          |
  | `n AT LEAST n`, `n TIMES 0`, `n MINUS n`                                                                    | waits: n        | waits: n        |

  Connectives are `AND`, `OR`, `IMPLIES`, `UNLESS`; `EQUALS` is a comparison; "prints" is with exit status 0.

- B2. An operator that meets an unknown keeps an unfinished expression, which `AND FALSE` or `OR TRUE` after it decides, or gives up: then the directive waits, whatever follows.

  | Keeps                                         | If                                                                                                                           |
  | --------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
  | a connective, `NOT`                           | no side that it reads gives up or fails                                                                                      |
  | `PLUS`, `MINUS`, `TIMES`                      | between `NUMBER`s                                                                                                            |
  | `AT LEAST`, `GREATER THAN` and their reverses | between `NUMBER`s or `STRING`s                                                                                               |
  | `EQUALS`                                      | each side is unknown, unfinished, a single value (a `NUMBER`, a `DATE`), or a constructor or record of literals and unknowns |
  | `d's age`                                     | the type of `d` has one set of fields                                                                                        |
  | an unknown function                           | each input is a literal or an unknown                                                                                        |

  Everything else gives up: `IF`, a `CONSIDER` whose pattern looks at the unknown, `DIVIDED BY`, `FLOOR` and all other built-ins, `LESS THAN` and `PLUS` with a `DATE`, `l EQUALS (LIST 1)`.
  Rules and library functions do as the operators in them: `elem n (LIST 1, 2)` keeps, `max n 3` gives up.

- B3. The right side is read only if the left does not decide: `FALSE AND` what fails is `FALSE`.
  In `main`'s tree none of 3,740 directives starts to wait; 23 stop, 22 of them tests of `l4 prove`.
- B4. `EQUALS` is `TRUE` if both sides have come to the same unfinished expression: `(n PLUS 1) EQUALS (n PLUS 1)`, and `(x EQUALS TRUE) EQUALS x`, since `x EQUALS TRUE` comes to `x`; but not `(1 PLUS n)`.
  Lists and records are compared part by part: `(LIST n, 1) EQUALS (LIST n, 2)` is `FALSE`.
  `f EQUALS f`, an unknown function, is an error about its type; on `main` it waits.
- B5. A [limit set by a flag](limits-and-scripts.md) and reached after an unknown is an error, not a wait.
- B6. An unknown that nothing looks at is printed by name, with exit status 0, on both: `LIST n, 6`.
  `LIST n, (n PLUS 1)` waits.
- B7. The message names the facts waited for, once, in the order met; a field as `d's age`, where `main` names `d`.
  What gives up names only what it looked at, and what is left of a connective around it: `m PLUS (n DIVIDED BY 2)` names n, `x AND (n DIVIDED BY 2 EQUALS 1)` both.
  With `--json` an `#EVAL` has `"kind": "undetermined"` (`main`: `"error"`) and `"needs": ["x","y"]`; an `#ASSERT` or a batch row has `needs` inside `"undetermined"`.
  A batch row has the `status` `undetermined`, the next row is run, and the exit status is 1.
  So has a row whose answer holds an unknown anywhere, whole or inside a record or a list (`"flag": "<assumed:late>"` was a success, exit 0, until 2026-12-30: legalese/l4-ide#1605), and so has an export of `l4 list-exports`; `l4 run` prints such an answer as the value it is (B6).
- B8. Once an unknown has met an operator, 250,000 machine steps are left; then the directive waits for the unknowns met, even if they no longer matter, without saying why.
- B9. `#ASSERT REFUSED e`, where `e` waits for an unknown, is undetermined, exit status 1, and names what it needs, as `#ASSERT e` is: `#ASSERT REFUSED x`, `#ASSERT REFUSED (x AND TRUE)`.
  It said that the expression "produced a value" until 2026-12-30 (legalese/l4-ide#1609); it produced none.
  Where the known side decides, `e` is a value and the assertion fails: `#ASSERT REFUSED (x AND FALSE)` (on `main` it waits).

## How a fact comes to be unknown

In `l4 run`: an `ASSUME` or, on `unstable`, an input under a section heading, that nobody supplies.
In `l4 batch`, hardly ever: a row that leaves out an input or a field, or gives `null`, is an error before anything is evaluated, on both.
An `ASSUME` at the top of the file, as above, is one more input of the row; on `main` it makes every row an error (`check/wrong-argument-count`).
That leaves an `ASSUME` in a `WHERE`.

## Who decided, and what it needs

Meng ruled on 2026-10-01 the order, the tables, B4, that waiting fails a run, and that there is no switch; and on 2026-10-02 that a `REFUSE` after an unknown waits for now.
That an error there waits too, what gives up in B2 (a builder may keep more), and B8's number were chosen in building.
It needs nothing that `main` lacks.

Ruled, and parked by Meng until a user asks, so waiting today: `x OR NOT x` and `x IMPLIES TRUE` are `TRUE`; `IF x THEN 1 ELSE 1` is 1; a failure behind an unknown, and the unfinished condition, are reported.

## What it touches

- Do `n AS STRING`, `JSONENCODE n`, `WITHIN n` and `PROVIDED x` wait? `main` blames the type or reports an internal error.
- `l4 prove` now decides `w EQUALS w` by evaluation: also for a type without values?
- When `main` has `RECORD`: does one to the right of an unknown write nothing?

## Known faults

- `#TRACE c AT n`, or an event `AT n`, is an internal error, on both (#1613).
- `l EQUALS k`, with `k MEANS LIST 1`, keeps only if `k` was read before.
- The editor marks a waiting `#ASSERT` red, even if `l4 prove` proves it (legalese/l4-ide#1295).

## Tests to take

In `jl4/examples/ok/`:

- `unknown-inputs-lifted.l4`: checks on `main` with its section inputs written as `ASSUME`s.
- `unknown-inputs-two-valued.l4`: also uses `EVER BETWEEN` and others that `main` lacks.
- `connectives-indirect.l4`: must keep the answers of `main`.

And `jl4-core/test/UnknownInputsSpec.hs`.

## The design record

[UNKNOWN-EVALUATION-SPEC](../todo/UNKNOWN-EVALUATION-SPEC.md): §4 is the whole design, §8 its steps (1 to 3 built, 4 to 7 parked), §9 the rulings.
[UNKNOWNS-BACKEND-CONTRACT](../todo/UNKNOWNS-BACKEND-CONTRACT.md) covers the service and the exports.
