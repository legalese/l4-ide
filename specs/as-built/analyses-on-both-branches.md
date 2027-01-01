# `prove`, `verify`, `coverage`, `lts` and `state-graph` on both branches

Checked on 2026-12-30 with builds of `unstable` 3e958e4345 and of `main` 1.7.126, both with z3 4.16.0 and without cvc5.

**Since then, `unstable` has taken `main`'s `prove`, `verify`, `coverage` and `lts` (legalese/l4-ide#1548), and this page tells how the two stood before that.**
V1 and V3 were mended on `unstable` with that merge, and are open on `main` (#1642, #1638).
Four changes that a user of `unstable` sees, which Meng ruled on 2027-01-01, are in [the lowering spec](../proposals/VERIFICATION-BACKEND-LOWERING-SPEC.md).

Both branches have these commands, each with an engine of its own.
`unstable` is to take `main`'s `prove`, `verify`, `coverage` and `lts` in place of its own (legalese/l4-ide#1548), so nobody needs to build `unstable`'s again.
Nothing on `main` replaces `unstable`'s `state-graph`.

## What to know first

- Neither branch gave a false "proved", on the example files or on 5,078 random rules with claims that were false at a known point.
- `main`'s commands do not read what only `unstable`'s language has, such as `EVERY`, `AFTER`, `UNTIL`, `RECORD`, `COMMIT` and the [section `GIVEN`](section-given.md), and mostly say nothing about any rule of such a file: 139 of 359 example files for `prove`, 151 of 673 for `verify` and `coverage`, 236 of 446 for `lts`.
  Each command must learn this before it can take the place of `unstable`'s.
  The rest of this page is about files that both read.
- These answers lead a reader to a wrong step, and do not say so:
  - `verify` can advise deleting a condition that the rule needs: `main` by giving the wrong line (V1), both where a definition is used twice (V3).
  - `lts`, on both, lists a forbidden payment among the acts that move a contract along (L1).
  - `state-graph --dominators` on `unstable` says "every path" of an act that a path avoids (S1).
  - `coverage` on `unstable` calls a combination impossible that L4 reaches (C1).
- `coverage` on `main` does not end where a `WHEN` is only a name (C2).

## In short

| Command       | Only `unstable` answers                                                                        | Only `main` answers                                                                        | Right where they differ           | Does not end                                                                |
| ------------- | ---------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------ | --------------------------------- | --------------------------------------------------------------------------- |
| `prove`       | dates that are not known (P1); long chains of calls (P4)                                       | lists, text, rules that call themselves; every rule, without an `#ASSERT` (`--all`)        | `main` (P3)                       | `main`: a rule that calls itself for ever takes all memory (#1548)          |
| `verify`      | a clash through a called `CONSIDER` (V2)                                                       | numbers, dates, texts and choices compared, as in `a > 18 AND a < 16`; cases never reached | `main`, but for V1, V2 and V5     | `unstable`: V4                                                              |
| `coverage`    | some dates (C3)                                                                                | text, lists, `MAYBE`, `WHERE`, conditions inside an answer                                 | `main`                            | `main`: C2                                                                  |
| `lts`         | a deadline with a name (L3)                                                                    | how the contract can still end; every contract, without a `#TRACE` (`--all`)               | each agrees with its own `l4 run` | `main`: a contract whose open duties keep doubling takes all memory (#1548) |
| `state-graph` | the acts on every path; `RAND` apart from `ROR`; `IF`, `CONSIDER`, a next step in another rule | nothing                                                                                    | `unstable`, but for S1            |                                                                             |

With an error in one rule, `main` leaves out that rule and what reads it, names them, and does the rest (not in `state-graph`); `unstable` does nothing.
Both then exit with 1.

## `prove`

- P1. A claim about a date, month or year that is not known, made with the library's `Date` or `add months`: `unstable` proves it, `main` mostly says `unknown`, "timeout", also with 25 seconds (#1548).

  ```l4
  IMPORT daydate
  ASSUME `one date` IS A DATE
  ASSUME `another date` IS A DATE

  #ASSERT `one date` AT MOST `another date` IMPLIES `add months` `one date` 18 AT MOST `add months` `another date` 18
  ```

  Of `unstable`'s own proof files, with `ASSUME` in place of a section `GIVEN`, `main` leaves 12 claims unproved that `unstable` proves, all but one of this kind.

- P2. `partial` on `main` is not a proof.
  It holds as far as rules call themselves 20 times (`--depth`), or only where the rules answer and do not `REFUSE`, and may be false beyond.
  `unstable` says `unknown` in both cases.

  ```l4
  IMPORT prelude
  ASSUME xs IS A LIST OF NUMBER
  #ASSERT count xs AT MOST 40   -- partial; FALSE for 41 items
  ```

- P3. A record with a field that raises, which the claim does not read: `unstable` may say `ENCODING DEFECT`, a limit that it documents; `main` proves the claim, and is right.
- P4. A claim over 17 rules, each calling the one before twice: `unstable` proves it, `main` says that it is too large (its own test `doubling.l4` expects that).

## `verify`

- V1. Where a dead condition also stands elsewhere in the rule, `main` can give the line of the living one (#1642):

  ```l4
  GIVEN age IS A NUMBER
  GIVETH A BOOLEAN
  `may drive` age MEANS
        NOT age LESS THAN 18
    AND (    age AT LEAST 21
          OR age LESS THAN 18)
  ```

  `main`: "dead branch 4:11 age LESS THAN 18: can never hold here; the rule reads the same without it".
  Line 4 is the `NOT`, and without it a child of 10 may drive; the dead condition is on line 6.
  `unstable` is right: it names the place, `body.and[1].or[1]`, and no line.

- V2. A clash through a called rule that is a `CONSIDER` over a choice: `unstable` finds it, `main` says "no findings" (#1638).

  ```l4
  DECLARE Kind IS ONE OF sale, gift, loan

  GIVEN k IS A Kind
  GIVETH A BOOLEAN
  `is taxed` k MEANS
    CONSIDER k
    WHEN sale THEN TRUE
    WHEN gift THEN TRUE
    WHEN loan THEN FALSE

  GIVEN k IS A Kind
  GIVETH A BOOLEAN
  `is an exempt sale` k MEANS (NOT `is taxed` k) AND k EQUALS sale
  ```

  `main` does read the call: it finds ``(NOT `is taxed` k) AND `is taxed` k``.
  It does not see that `WHEN sale` in the called rule and `k EQUALS sale` in the caller are one condition.
  It does with `IF` in the called rule, with the `CONSIDER` in the rule itself or its `WHERE`, and for a number, a text or a `MAYBE`.
  In the example contracts, `citi-rewards.l4` and `dbs-yuu.l4` each lose a finding this way.

- V3. A condition in a local definition that is used twice: both call `c` redundant ("it excludes nothing"), and both are wrong (#1638).
  Without it, the rule is `TRUE` where it was `FALSE`.
  Both manuals name the limit; the message does not.

  ```l4
  GIVEN a IS A BOOLEAN
        b IS A BOOLEAN
        c IS A BOOLEAN
  GIVETH A BOOLEAN
  `both qualify` a b c MEANS `qualifies` a AND `qualifies` b
    WHERE
      GIVEN x IS A BOOLEAN
      `qualifies` x MEANS x AND c
  ```

- V4. Fifteen local definitions, each reading the one before three times: `unstable` had not ended after 60 seconds; `main` names the rule and skips it (#1638).
- V5. Rules that may refuse: `unstable` does what Meng ruled, `main` does not yet (#1548).
  - `y AND TBD` is a warning on `unstable`, and a finding on `main`.
  - "This condition adds nothing" begins "where the rule answers" on `unstable` only.
  - `unstable` marks such a rule `MAY REFUSE` and never calls it clean, and `--fail-on-may-refuse` makes it exit with 1.
    `main` says "no findings" and names the rule on the next line.

## `coverage`

- C1. A combination that L4 reaches, called impossible by `unstable`, exit 0 (#1126):

  ```l4
  GIVEN n IS A NUMBER
  GIVETH A STRING
  parity n MEANS
    BRANCH
      IF NOT ISINTEGER n THEN "not whole"
      IF (n MODULO 2) EQUALS 0 THEN "even"
      OTHERWISE "odd"
  ```

  `unstable` calls both combinations with a fraction impossible, so the first line looks dead.
  `main` is right: it shows that line reached at 0.5, with `–` for the condition that has no value there.

- C2. `main` had not ended after 60 seconds, its memory growing, where a `WHEN` is only a name (#1636):

  ```l4
  GIVEN c IS A NUMBER
  GIVETH A NUMBER
  fee c MEANS
    CONSIDER c
    WHEN 1 THEN 1
    WHEN other THEN 2
  ```

  With `OTHERWISE` in place of `WHEN other` it ends at once.
  `unstable` says "not covered".
  `main` has changed `coverage` since this release (#1531); that was not run here.

- C3. The library's `Date` at a month that is not known: `unstable` decides every combination, `main` leaves some undecided (`library-date.l4`, `rule-around-date.l4`).

## `lts`

- L1. On both, an amount from one duty's condition is tried on another (#1637):

  ```l4
  (PARTY Ann MUST pay a PROVIDED a AT LEAST 10 WITHIN 5)
  RAND
  (PARTY Ann SHANT pay b PROVIDED b LESS THAN 50 WITHIN 5)
  ```

  Among what "would move things along (neither ends nor breaches it)" both list that Ann pays "any `b` for which b LESS THAN 50 holds"; `main` adds that it "can end fulfilled" so.
  Every such payment is a breach; the one tried was 50, which the ban does not cover.

- L2. `main`'s look ahead made no other false claim, on 1,470 random contracts.
- L3. `WITHIN` a named number: `unstable` gives the day, `main` "not known here" (#1548).

## `state-graph`

- S1. `--dominators` lists the acts that every path to `FULFILLED` or `BREACH` must pass through, and is wrong where the drawing stops short (#1635):

  ```l4
  `price or fine` MEANS
    PARTY Ann MUST pay 100 WITHIN 10
    LEST fine
    WHERE
      fine MEANS PARTY Ann MUST pay 120 WITHIN 14
  ```

  "Every path to FULFILLED passes through: PARTY Ann pay 100"; paying 120 on day 12 also ends `FULFILLED`.
  Every wrong list had, in the plain drawing, a state other than `Fulfilled` and `Breach` with no arrow out of it, here "LEST of Ann must pay 100".
  That state is drawn where the next step:

  - is in a `WHERE` or a `LET`, or imported;
  - follows a `COMMIT`, `RECORD` or `ATTEST` (#1596);
  - is an `IF` or `BRANCH` whose arms all only end, there or in a rule named there;
  - is a rule that is only `FULFILLED` or `BREACH`, also beside a duty in an `IF` or a `RAND`.

- S2. `main` draws `A RAND B` and `A ROR B` alike, each act with an arrow of its own to `Fulfilled`; it writes `pay ...` for every amount, ends the drawing where another rule takes over, and leaves out a contract that begins with `IF` or `CONSIDER`, with exit 0 and no message.
  `unstable` draws them all.
  #1643.

## For a script

- With a finding, `verify` exits with 1 on `unstable` and 2 on `main`.
- `verify --format json` is `verify --json` on `main`; `-o` is not there.
- `prove --json` is a line for each `#ASSERT` on `unstable`; on `main` it is one object, without `smt_sha256` and `premises`.
- `main` refuses `--max-steps`, `--max-open`, `--max-memory-mb`, `--eval-timeout` and `prove --solver axeyum`.

## What to do about it

1. Before `unstable` takes a command, `main`'s needs the language, and the limits on steps and memory; `prove` also P1, `verify` V1, V2 and V5, `coverage` C2, `lts` L3.
2. V3 and L1 are on both, so that change neither brings nor mends them.
3. Worth bringing to `main`: the drawing with its boxes for `RAND`, `ROR`, `IF` and `CONSIDER`, and `--dominators` once S1 is mended.

Meng ruled V5 on 2026-12-26; that `unstable` takes `main`'s four is the plan in #1548; this list is Claude's, pending Meng's review.

## Tests to take

- `jl4/tests-cli/fixtures/`: `prove/dates-*.l4` (P1; most use a section `GIVEN`), `verify-refuse-tbd*.l4`, `verify-refuse-answers.l4`, `coverage-day-numbers/`, `budgets/runaway.l4`.
- `doc/reference/regulative/state-graph-example.l4`, for S1 and S2.
- The examples on this page; none is in the tree.

## The design record

- `prove` and `coverage`: [VERIFICATION-BACKEND-LOWERING-SPEC](../proposals/VERIFICATION-BACKEND-LOWERING-SPEC.md), rulings R-V1 to R-V10, about `unstable`'s engine only.
- `verify`: [WHERE-INLINING-SPEC](../todo/WHERE-INLINING-SPEC.md) §5 and §9; refusals and `TBD`: [IMPLICIT-PROPS-DESIGN](../todo/IMPLICIT-PROPS-DESIGN.md) §11.9.5.
- `lts` and `state-graph`: [LTS-VISUALISER](../todo/lexipedia-superset/LTS-VISUALISER.md) §1.1c, §4.3 and §7.6; its picture was ruled out.
