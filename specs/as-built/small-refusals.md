# Small refusals and warnings

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures (under `jl4/examples/`), and runs of an `l4` built from it.
"`main`" is release 1.7.126, run on the same files; it has none of these messages.
None needs anything that `main` lacks.

### Two answers and no message

(For `NOT`: [`not-reach.md`](not-reach.md).)

- D1. A tab inside a string, a block comment, a `[…]` or a `<<…>>`, with code after it on the line (#1601).
  `main` counts it up to the next multiple of eight columns, `unstable` as one:

  ```text
  v MEANS "<TAB>" EQUALS "<TAB>" OR TRUE
                             AND FALSE

  #EVAL v    -- main: FALSE; unstable: TRUE
  ```

  So too a `PLUS` below an `ELSE`.
  Repair: `\t` in the string, the same text on both, or a space elsewhere; then realign the lines below.
  If you take R5, refuse this too.

- D2. A `JSONDECODE` whose type is settled by its use (#1602).

  ```l4
  GIVETH A LIST OF EITHER STRING (MAYBE NUMBER)
  fees MEANS LIST JSONDECODE "4"
  -- main: LIST RIGHT OF 4; unstable: LIST RIGHT OF (JUST OF 4)

  -- the repair
  GIVEN t IS A STRING
  GIVETH AN EITHER STRING (MAYBE NUMBER)
  `read a fee` t MEANS JSONDECODE t
  ```

  `main` uses the type only for the result of a definition with a `GIVETH`, or for an input or a field whose type has no type parameter, also through brackets, `IF`, `CONSIDER` branches, clauses and the `IN` of a `LET`.
  Elsewhere it is wrong, whatever the `GIVETH`: in a `BRANCH` or `LIST`, after `JUST`, beside `FOLLOWED BY` or `EQUALS`, as what a `CONSIDER` examines or a `LET` names, in a definition with no `GIVETH`, with `map` or `YIELD`, at a type `a`.

  There only NUMBER, STRING, BOOLEAN, lists of these and `LEFT` come right: an object (record, alternative with fields, `EITHER`) becomes `NOTHING`; a `MAYBE` loses its `JUST`; an alternative without fields, a `DATE`, `TIME` or `DATETIME` becomes text; JSON of the wrong type passes unchecked.

  The repair, called by name, also from `map`, agrees on both (but see D4): the decode must be its whole body, and on `main` its `EITHER` written out, not named by a `DECLARE`: on `unstable` a name is read through to the `EITHER`, as the one written out is, and `main` refuses it with `Expected an EITHER written {"LEFT": [value]} or {"RIGHT": [value]}` (#1611, measured on `main` 1.7.126), so code that must run on both writes the `EITHER` out.

- D3. `JSONENCODE` of a `LEFT` or `RIGHT`, at any depth: `{"RIGHT":1}` on `main`, which `JSONDECODE` refuses on both; `{"RIGHT":[1]}` on `unstable`, which Meng ruled for `main` too ([`JSONENCODE`](../../doc/reference/builtins/http-json.md#jsonencode), E1b).
  The array on both: `CONCAT "{\"RIGHT\":", JSONENCODE (LIST v), "}"` in a `CONSIDER`; so too `LEFT`.
  For an `EVENT`, keep `main`'s form: `unstable` stops (#1606).
- D4. A `DATETIME` text with no zone, under `TIMEZONE IS "Asia/Singapore"`: `JSONDECODE` reads `"2026-01-31T10:30:00"` as 10:30 UTC on `main`, in Singapore on `unstable` ([dates from text](dates-from-text.md), T1 and T2; the ruling, [export boundary](export-boundary.md), Z1b).
  `TODATETIME` gives `NOTHING` on `main`.
  With `Z` or `+08:00`, both agree.
  A `DATE` text with a time, or a `TIME` with a zone, `main` reads and `unstable` refuses.

### Refused, where `main` gives an answer

|     | Text                                                                                                                              | `main`                                                   | Code on `unstable`                                                                | Write instead                                                    |
| --- | --------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------- | --------------------------------------------------------------------------------- | ---------------------------------------------------------------- |
| R1  | `JSONDECODE`, or `map JSONDECODE`, at a type `a` from `GIVEN a IS A TYPE`                                                         | as in D2                                                 | `check/jsondecode-at-type-parameter`, `check/jsondecode-passed-at-type-parameter` | the repair of D2; pass the value on                              |
| R2  | no type to be found: `#EVAL JSONDECODE "42"`, an unused definition, a rule that only asks if a text is JSON                       | as in D2; right for 42 and the question                  | `check/jsondecode-no-type`                                                        | the repair of D2, for the question too (Meng: no built-in)       |
| R3  | `IMPORT rates` inside a `§` section                                                                                               | skips it, so a name may come from another file           | `import/under-heading`                                                            | the `IMPORT` above the first `§`                                 |
| R4  | `MEANS` on an alternative's field: `Rect HAS width IS A NUMBER MEANS 2`                                                           | ignored: `Rect OF 5` keeps the 5                         | `check/means-on-alternative-field`                                                | one field, whose type is a record that computes it               |
| R5  | a tab outside a string, comment or annotation                                                                                     | counts as in D1                                          | `parse/tab-character`                                                             | spaces up to the next multiple of eight; a wide character is two |
| R6  | `IS A TYPE` in a rule's own `GIVEN`, with no `GIVETH`, or an input with no type: `GIVEN a IS A TYPE, x IS AN a`, `same x MEANS x` | accepts, until `(same 3) PLUS 1`: `check/internal-error` | `check/rule-types-left-out`                                                       | the missing type                                                 |

After indented section text, an `IMPORT` at the left margin is read.
R6 does not cover a type from a section `GIVEN` or an `ASSUME` (#1439).

### Only warned of

|     | Text                                                              | Why                          | Code                                                                                        | Write instead                                               |
| --- | ----------------------------------------------------------------- | ---------------------------- | ------------------------------------------------------------------------------------------- | ----------------------------------------------------------- |
| W1  | `200 TIMES 1 PLUS` with `7` on the next line                      | 1600; on one line, 207       | `lint/arithmetic-layout-changed`                                                            | brackets, or each operator first on its line, in one column |
| W2  | `LEST` after a `MUST`, `DO` or `MAY` with no `WITHIN` or `BEFORE` | never reached                | `lint/lest-without-deadline`                                                                | a `WITHIN`, or no `LEST`                                    |
| W3  | the clause `p Gren MEANS 2`, where no clause has `Green`          | a new name: takes everything | `lint/suspicious-clause-pattern`, Information (in a `CONSIDER`: [B7](consider-coverage.md)) | `Green`                                                     |
| W4  | a no-break space                                                  | a space to L4                | none                                                                                        | a space                                                     |

W1 comes only where the value can differ; it misses an operator below an `ELSE` or an `OF`'s last input, and an author's own.

### Refused on `main` already

- M1. `helper x MEANS x`, used inside a rule with `IS A TYPE` and as `helper 3`: `check/internal-error`.
  `unstable` names `helper` (`check/untyped-rule-bound-to-type-variable`): it needs its own `IS A TYPE` and all its types.
- M2. A curly quote, a long dash or `…`: `unstable` names the plain one.
- M3. An unknown `@name`, or `@lang` with no language: `unstable` warns (no code) and ignores the rest of the line, so `v MEANS 1 @typo PLUS 2` is 1.
  Its service refuses the file.

### Who decided

Meng: R2 (2026-12-29), R6 and M1 (2026-12-26), D3 and D4 (2026-12-04), W2 and its scope (2026-11-25).
R4: 2026-10-12, no name.
Claude, pending his review: R1, R3, R5, W1.
The rest: nobody named.

### What it touches

- Can a stored deployment that holds one of these still start (`jl4-service/test/CheckStoreSpec.hs`)?
- Of `main`'s 1,023 `.l4` files, R3 refuses seven, R2 four (`llm.l4` too), R5 two, R6 four: one is its prelude (`pairToDict`), and so all that import it.

### Tests to take

Self-contained: `not-ok/tc/` `tab-*`, `smart-*`, `general-rule-*`, `jsondecode-*`, `means-on-alternative-field`, `ordinary-rule-fixed-by-general-rule`; `not-ok/import/under-heading-*`; `not-ok/nlg/arithmetic-layout-changed`; `ok/jsondecode-inferred-target` (D2; add `BRANCH` and `LIST`), `ok/json-encode-either` (D3), `ok/unknown-annotation-*`.
`ok/lest-without-deadline` also uses `AFTER` and `EVERY`.

## The design record

- `JSONDECODE`, R6, M1: `specs/done/BIDIRECTIONAL-TYPE-CHECKING-SPEC.md` §4.1, §12.
- W1: `specs/todo/SET-OPERATORS-SPEC.md` §18.5.
- R4: `specs/todo/TYPICALLY-ONE-BEHAVIOUR-SPEC.md` §4.2.
- The rest: `doc/reference/errors/README.md`.
