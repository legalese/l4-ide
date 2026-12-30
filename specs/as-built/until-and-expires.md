# Ending a running part of a contract: `UNTIL` and `EXPIRES`

Checked against `unstable` 3e958e4345 on 2026-12-29: code, fixtures and runs.
`main` (release 1.7.126) has neither: both words are names there; ours reserves them.
In B7 our build is not what Meng ruled: build the ruling.

An ending line ends the part under it, and keeps what had gone wrong.
On `main`, `` `the sale` ROR (PARTY Buyer MAY cancel) `` is `FULFILLED` though the delivery was missed first.

```l4
sale MEANS
  UNTIL PARTY Buyer DOES cancel
    PARTY Seller MUST deliver WITHIN 10
      LEST PARTY Seller MUST pay WITHIN 14
  HENCE PARTY Seller MUST `return the deposit` WITHIN 5
```

Cancelled on day 12: the deposit is due by 17, the seller's payment still by 24.

## The rules

- B1. The part stands under the line, further right, and not on it (legalese/l4-ide#1517).
  A `HENCE` in the line's own column says what follows the ending; in the part's column it is the duty's.
- B2. `UNTIL PARTY p DOES act`, or `ANY PARTY`; `OR` joins several.
  A name that the act binds can be used in what follows, but not with `OR`.
  `PROVIDED`, `AFTER` and `WITHIN` say when the act counts, from the day the part began; none ends the part.
- B3. `EXPIRES ON 10` ends the part when day 10 is over, which the next later event shows; `EXPIRES AFTER 10` counts from the day the part began, or from a notice.
- B4. What the end on day 10 does ("let go" is with a note):

  | In the part                       | An act on day 10       | `EXPIRES ON 10`                |
  | --------------------------------- | ---------------------- | ------------------------------ |
  | not begun by then                 | never begins           | never begins                   |
  | due later                         | let go                 | let go                         |
  | due that day, or with no last day | let go                 | missed: breach, or `LEST` kept |
  | missed, or a ban broken           | breach, or `LEST` kept | the same                       |
  | a `MAY`, an unbroken ban          | ends                   | ends                           |

  It holds too for a duty begun by a done `LEST`, the other's performance (a price) or a `MAY`.
  Kept means with its last day, or none.
  What begins only because day 10 is over (after a `MAY`, a ban or an inner ending with that last day) is let go, but a `BREACH` or `WITHIN 0` there counts.
  Each side of a `RAND` goes by itself; `ROR`: see B7.

- B5. A `LEST` is kept until the party that failed has done what it asks; what comes after does not begin.
  What the other party's act there, a claim, leads to is owed.
  Only a failure inside the part counts: in `LEST (UNTIL PARTY Buyer DOES cancel …)`, cancelling lets the remedy go.
  A kept `LEST` keeps its own ending lines, and what follows them is owed, unless the line asks the act of the party that failed.
- B6. What follows the ending begins on the day of the act, or on the last day, beside what is kept or breached; breaches in both are named.
  If all in the part was done before the act, nothing follows, with a note.
  What follows a last day comes even then, if the day was fixed at the start, or named while something was open; until then an act can still end the part.
- B7. An ended part with no breach and nothing left is `FULFILLED`, and wins an `ROR`, which is a breach only if both sides are missed.
  Ruled on 2026-12-29, not built: the ending of an `ROR` is that ending of each side.
  So once one side is let go, and not missed, the `ROR` is `FULFILLED`, and a `LEST` open in the other goes too, with a note that says why.
  `unstable` keeps that `LEST` (last section of `ending-each-state.l4`), but gives the ruled answer if the line is written over each side.
  The ruling holds for every ending; for a `LEST` begun on the last day, or a claim; beside a `MAY` or a ban; with a `RAND` in the `ROR` or round it.
  The ending's `HENCE` still comes once.
- B8. On one day the order of the trace counts.
  Only a rule beside the part sees the act, not what follows; so an act that ends a ban is no breach of it.
- B9. Several lines stand in one column, each with its `HENCE`.
  The first ending counts; on one day, the act written first; of two lines alike, the upper.
- B10. What follows an ending inside a part is one more duty of that part (B4).
  One act that ends both starts only what follows the outer.
- B11. An act by the wrong party, or before the part began, ends nothing.
  If the last day was over before the part began, nothing is owed or follows, with a note.
  `EXPIRES AFTER -5`, a negative count written out, is a check error (`check/negative-window-offset`, legalese/l4-ide#1573); the ruling names only the two edges of a window, so this is decided by Claude 2026-12-29, pending Meng's review.
  A negative count that is worked out is not seen by the check and runs as written.
- B12. A notice names the last day:

  ```l4
  EXPIRES ON end
    WHEN PARTY Buyer DOES `give notice` end PROVIDED end >= 40
    UNLESS PARTY Buyer DOES withdraw end WITHIN 5
      sale
  ```

  The part sees the notice and goes on.
  Of several, the earliest day counts.
  A withdrawal, in time and by the last day, takes back the notices for that day.
  A notice that fails its condition, names a past day, or comes when all is done, ends nothing, with a note (a second one then: open, #1482).

- B13. `PARTY Tenant SHANT sublet UNTIL PARTY Landlord DOES consent` means the same as the heading.
- B14. Refused:
  `parse/ending-misplaced`: a line after its part, or in a duty, but for B13.
  `parse/ending-hence-unclear`: `RAND`, `ROR` or `WITHIN` in the line's column; `HENCE` or `LEST` between that column and the part's; a second `HENCE`, or one under several lines; in B13, a time or `HENCE` after the act, or an unbracketed `RAND` or `ROR` before the ban.
  `check/last-day-not-a-day`: text after `ON`, a date after `AFTER`.
- B15. `l4 check` warns, `lint/`: `ending-act-is-forbidden`, `ending-drops-a-duty`, `ending-drops-an-instalment`, `ending-drops-what-follows`, `ending-keeps-the-next-round`, `ending-names-no-act`, `duty-after-the-last-day`, `exit-by-ror`; and informs: `time-on-an-ending-line`, `ban-ends-with-the-term`.
  Ours does not look into imported rules.

## Who decided, and what it needs

Meng ruled on 2026-12-26 and 29: the words, but not `WHEN` and `UNLESS`; B4's table, but not for a `LEST` that is done, begins on day 10, or has no last day under `EXPIRES`; when what follows begins; B7's `ROR`; B8's ban; B10's first sentence; B12's withdrawal; B13; the warnings, but not `…instalment`, `…next-round` and `…no-act`.
Claude chose the rest, pending his review.
Also ruled, not built: a note for each ban or permission that ended, and where the act broke it (#1604).

It needs notes, [`AFTER`](windows-and-dated-traces.md), a run that can stop a compound part on a day and tell what came from a `LEST`, and for B6 a `RAND` that goes on after a breach: `main`'s stops.

When `main` has dated traces, `ON` takes a date and `AFTER` a period; a trace from a number stops at them (`eval/user-error`).
When it can ask [what became of a duty](what-became-of-a-duty.md), so can an ending line; where the same act could change the answer, it stops (ruled).

## What it touches

Would `explore` and `export bpmn` drop the ending in silence? Ours refuse.

## Known faults

- Wrongly lost: a `LEST` owed in a `RAND` inside an `ROR` (#1515); in silence, what follows a kept `LEST` that is an `EXPIRES` part, all done before the outer ending (#1607).
- `ending-act-is-forbidden` calls a banned notice no breach (#1608); none of B15 comes for an imported rule (#1612).
- `AFTER 12` alone under `EXPIRES ON 10` is a breach on day 10 (#1537).
- Notes and answers to questions, with `ROR` or `EVERY`: #1481, #1490, #1500, #1501, #1508, #1509.

## Tests to take

In `jl4/examples/ok/`, new with this page: `ending-each-state.l4`, `ending-order-of-events.l4`, `ending-warnings.l4`; and, on notices, `until-notice-later-day.l4`.
The first says which four answers are only today's.
They need nothing else that `main` lacks, unlike `until-and-expires.l4`.
Refusals: `jl4-core/test/EndingsSpec.hs`.
Not `jl4/tests-cli/fixtures/endings-by-place/`: a quarter of its cells only record our build.

## The design record

[UNTIL-SPEC](../todo/UNTIL-SPEC.md): §1 the rulings (B7: §1.8, condition 5), §1.7 eleven open questions.
For users: `doc/reference/regulative/UNTIL.md`.
