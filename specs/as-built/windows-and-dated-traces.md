# Windows, and traces that start on a date

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures, and runs of an `l4` built from that commit.
"`main`" is release 1.7.126, run on the same files.
The rules are numbered B1 to B18 through both parts; the bench cards called B1 to B9 in the design record are something else.

## Part 1. What is built: windows

`main` has only `WITHIN n`; what B1, B2, B10 and, for a count below 0, B8 say of it holds there already, without the notes.
It takes `AFTER` and `BEFORE` for names, an error (mostly `check/not-a-function`) unless the act has two inputs, and `WITHIN 5 OF` is a parse error (`parse/unexpected-OF`).

A clause may give a first day as well as a last one: "after three days, and within 30 days of that".
It may count from another day than usual: "within 30 days of this agreement".

```l4
PARTY Shop MUST deliver WITHIN 30
HENCE PARTY Buyer MUST order AFTER 3 WITHIN 30
```

Delivered on day 10, the order counts from day 13 to 43.

### The rules

- B1. A duty begins, and its bare counts start, on this day, never on the day of the event that showed a miss.
  Each side of a `RAND` or `ROR`, and the branch of an `IF`, begins with the whole.

  | Where the duty stands                                                    | It begins on             | An act that day             |
  | ------------------------------------------------------------------------ | ------------------------ | --------------------------- |
  | at the top                                                               | the day the trace starts | counts                      |
  | after the `HENCE` of a `MUST`, `DO` or `MAY`, or the `LEST` of a `SHANT` | the day of the act       | counts, if written after it |
  | after the `LEST` of a `MUST`, `DO` or `MAY`, or the `HENCE` of a `SHANT` | the last day             | is passed over              |
  | after a duty that began too late (B8)                                    | the day that duty began  | as for that duty            |

  On that last day the duty before is still open; any later act counts, so `WITHIN 0` can never be met there (legalese/l4-ide#1588).

- B2. The day counted from is not counted, and both ends are inside the window.
  From day 4, `WITHIN 5` allows day 4 (but see B1) and day 9, not day 10; `AFTER 3` allows day 7, not day 6.
- B3. `AFTER` takes a number or a date, `WITHIN` a number, `BEFORE` a date; a date is itself the first or last day.
  `AFTER` comes first, then one of the other two; each may stand alone.
  Refused: a date after `WITHIN` or a number after `BEFORE` (`check/type-mismatch`), text after `AFTER` (`check/opening-not-an-instant`), and another order or a second edge of a kind (`parse/syntax-error`).
- B4. A bare `WITHIN` beside an `AFTER` counts from the day the window opens, also where that is before the duty began.
- B5. `OF` names another day to count from: a number, a date, or a day in the life of another duty: `THE ARMING`, when it began; `THE DEADLINE`, its last day; `THE JOIN`, when its `HENCE`, or a `SHANT`'s `LEST`, began.
  Ann's duty began on day 0, `WITHIN 10`; this is Bob's last day:

  | Bob's duty                 | `HENCE`, act on 4 | `HENCE` of a kept `SHANT` | `LEST`, no act | `LEST` of a `SHANT`, act on 4 |
  | -------------------------- | ----------------- | ------------------------- | -------------- | ----------------------------- |
  | `WITHIN 5`                 | 9                 | 15                        | 15             | 9                             |
  | `WITHIN 5 OF THE JOIN`     | 9                 | 15                        | refused        | 9                             |
  | `WITHIN 5 OF THE DEADLINE` | 15                | 15                        | 15             | 15                            |
  | `WITHIN 5 OF THE ARMING`   | 5                 | 5 (B8)                    | 5 (B8)         | 5                             |

  Which duty a phrase speaks of depends on where it is written (`window-phrase-in-a-where.l4`):

  | The phrase stands in                                                                                  | It speaks of                                                                                                                               |
  | ----------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
  | a duty's own lines (party, act, `PROVIDED`, `AFTER`, `WITHIN`)                                        | the duty before this one in the run, even if a `HENCE` or `LEST` only names this one, or it is defined in a `WHERE` or given to a function |
  | the same, with no duty before it                                                                      | this duty: `THE ARMING` is its own first day                                                                                               |
  | a number defined in a `WHERE` or given to a function, or the condition of an `IF` that chooses a duty | the nearest duty whose `HENCE` or `LEST` it is written in, wherever the name is used                                                       |

  A `WHERE` on the `WITHIN`'s line, or further in than `PARTY`, is one of the duty's own lines.

  Refused (`check/anchor-unavailable`): `THE JOIN` and `THE DEADLINE` in a duty not itself written inside a `HENCE` or `LEST` (a `WHERE` in the same brackets is inside); `THE JOIN` as in the table; `THE DEADLINE` of a duty with no last day.
  Also `OF` after a date (`check/absolute-edge-anchored`; after `BEFORE`, `parse/unexpected-OF`), and text or a `MAYBE` after `OF` (`check/anchor-not-an-instant`).
  If a duty given to a function ends up where there is no such day, the run stops (`eval/user-error`).

- B6. The three are also numbers: `WITHIN 0 OF THE JOIN PLUS 5`, brackets or not.
  They are refused where they name nothing (`check/lifecycle-unavailable`, `check/arming-unavailable`), so in every function's body: pass the day as an input.
- B7. An act before the first day counts for nothing: it neither meets a duty nor breaks a prohibition.
  The last day stays, the party may act again, and the run adds a note.
- B8. A duty that begins after its own last day fails on the day it begins, whatever is done that day; the next event shows it, with a note.
  A `MAY` then lapses, and a `SHANT` is kept; its `THE DEADLINE` stays that last day.
- B9. A window that closes before it opens is refused (`check/empty-window`) where both counts are numbers written out, the `AFTER` the larger, and:

  - both name the same phrase;
  - or the `AFTER` is bare and the `WITHIN` is `OF THE ARMING`;
  - or the `AFTER` is bare, the `WITHIN` is `OF THE JOIN` (after the `LEST` of a `MUST`, `DO` or `MAY`, `OF THE DEADLINE`), and the duty is written in that `HENCE` or `LEST`, even in brackets, an `IF`, `RAND` or `ROR`, or above a `WHERE`, but not in a definition or a function's input.

  Any other runs, with a note: an act is too early until the last day, late after it.

- B10. Without `WITHIN` or `BEFORE`, a `MUST` or `MAY` stays open and its `LEST` never runs; a `SHANT` binds forever and its `HENCE` never runs.

### Who decided, and what it needs

Meng ruled B1, B7 and all the words on 2026-09-07, B4 on 2026-09-16, and B2, B6, B8, B1's kept `SHANT` and B5's second table on 2026-09-21.
B9's cases and B3's order were chosen in building; B1's last column is `main`'s.
A negative count written out after `AFTER` or `WITHIN` is refused (`check/negative-window-offset`, legalese/l4-ide#1573); one that is worked out is not seen by the check and runs as written.
Ruled and not built: the run's note, beside the result, for a negative count that is worked out (legalese/l4-ide#1573).

It needs notes beside a result, which `main` lacks, but not `EVERY` or Part 2.

### When `main` has these

- `EVERY`: each member's days, and the `ONCE` line's, count from the day the `EVERY` begins.
- `UNTIL`, `EXPIRES`: what follows begins on the day of the act that ended the term, or its last day.
- Records: the day after `OF` is worked out once, at the first event the duty looks at (ruled 2026-09-21).

### What it touches

- Names: on `main`, `AFTER`, `BEFORE` and `THE DEADLINE` can be names; here the last draws a warning (`lint/lifecycle-noun-hides-name`).
- Parser: `WITHIN twice OF 3` calls `twice` on `main`; here `OF` is always B5's.
- Printer: an early act on day 12 leaves `AFTER 1 WITHIN 30`. Is that the same window?
- `lts`, `explore`, exports: is the first day shown?
- Service: can it carry B7's note? Ours cannot; Meng ruled that it should.

### Known faults

- After `AFTER` and `OF`, not `BEFORE`, a date is refused if its type is not stated: a name defined further down (legalese/l4-ide#1568), or an input.
- In a term that expires on day 10, a lone `AFTER 12` is a breach that day (legalese/l4-ide#1537).

### Tests to take

These land with this page, in `jl4/examples/ok/`: `clock-start-days.l4` (B1; `main` agrees), `window-after-a-miss.l4`, `window-arming-in-a-named-rule.l4` and `window-phrase-in-a-where.l4` (B5), and `window-over-before-it-begins.l4` (B8).
In `doc/reference/regulative/`, `after-example.l4` and `within-example.l4`; under `jl4/examples/`, `lsp/semantic-tokens/after.l4`; in `not-ok/tc/`, `within-a-date.l4`, `before-a-duration.l4`, `after-*.l4`, `anchor-*.l4` and `lifecycle-*.l4`, except `*-on-join-line.l4` and `lifecycle-arming-in-every-roll.l4`.
None needs anything else that `main` lacks, or shows B7 or B10 for a `SHANT`, or B9's note.

These also use `EVERY`: in `ok/every/`, `run-after.l4`, `run-anchors.l4`, `run-lest.l4` and `run-lifecycle-values.l4`; and `ok/breach-clocks.l4`, which also needs our way of deciding who broke a `RAND` or `ROR`.

## Part 2. What is built: the calendar

`main` refuses a date as a trace's start or an event's time (`check/type-mismatch`), and has no `periods` library.
Its `add months` and `add years` already give B16's days.

Statutes and contracts set deadlines by dates and months.
A trace that starts on a date counts calendar days and prints dates, and a deadline there can be a period.

```l4
IMPORT periods

GIVETH A DEONTIC Person Act
sale MEANS PARTY Seller MUST deliver WITHIN 1 month

#TRACE sale AT (YMD 2026 1 31) WITH
-- PARTY Seller MUST deliver BEFORE 2026-02-28, Saturday HENCE FULFILLED
```

### The rules

- B11. A trace is dated when its start is a `DATE`, by whatever expression.
  The time in each `PARTY p DOES a AT t` and `WAITUNTIL t` in it is then a `DATE`, and a number is refused; on a trace that starts at a number, a date is (`check/type-mismatch`).
  An event written `EVENT p a t`, in the trace or elsewhere, keeps a number, the day number of B12; a date there is refused (`check/type-mismatch`).
  Only so can it have a time of day: `EVENT Bob ship 740146.5` is noon on 15 June 2026, late if due that day.
- B12. It counts in the day numbers of `DATE_SERIAL` (1 June 2026 is 740132), and a bare number is that many days.
  Its answers are those of the same trace started at the day number, except for B14 and periods; but text output, and every note, prints `2026-02-28, Saturday`.
  The result in JSON, `l4 explore` and B5's phrases keep the numbers.
- B13. A date has no time zone: a `TIMEZONE` line changes nothing, and a `DATETIME` is refused as a start, as an event's time and after `BEFORE` (`check/type-mismatch`).
  `WITHIN 1.5` from 1 June ends at `2026-06-02, Tuesday, 12:00 UTC`.
- B14. Events are written in date order.
  One dated before the start, or before the one above it, stops the run (`eval/user-error`), even if the contract had already ended.
  Two on one day count in the order written.
  In a trace that starts at a number, `main` keeps the written order and `unstable` sorts by time: another change, not needed here.
- B15. A period can follow `WITHIN` and `AFTER`, and counts from the day a number there would.
  The words are `day`, `week`, `month`, `year`, their plurals, and `` `calendar days` ``; none counts business days.
  It is refused after `BEFORE` (`check/type-mismatch`), after `OF` (`check/anchor-not-an-instant`), and in a sum such as `1 month PLUS 3` (`check/ambiguous-identifier`).
- B16. A month or a year ends on the same day of the month, or on the month's last day if it has no such day.
  Counted from part-way through a day, a period counts from that day.

  | Counted from     | Period                         | Last day                                 |
  | ---------------- | ------------------------------ | ---------------------------------------- |
  | 31 January 2026  | `1 month`                      | 28 February                              |
  | 28 February 2026 | `1 month`                      | 28 March                                 |
  | 31 January 2028  | `1 month`                      | 29 February                              |
  | 29 February 2028 | `1 year`                       | 28 February 2029                         |
  | 29 February 2028 | `4 years`                      | 29 February 2032                         |
  | 31 January 2026  | `AFTER 1 month WITHIN 1 month` | 28 March, the window opening 28 February |

- B17. On a trace that starts at a number, even at `DATE_SERIAL (…)`, the run stops when it reaches a period (`eval/user-error`).
  It stops at a date in a window only if the duty began before day 365, the number of 1 January in the year 1; from then on the date is taken as its day number.
- B18. `PERIOD_COUNTED_BY f` is a period of your own, with no import: `f` takes the day counted from and gives the last day, both a `DATE`.
  The type is `PERIOD`; a rule can take one as an input.

### Who decided, and what it needs

Meng ruled B11, B12, B13's time of day (card U4), B15 (U1) and B16 (U5) on 2026-12-02, and the words on 2026-12-04.
B14 he accepted "for now pending a more considered approach to multitemporality and trace semantics" (2026-12-03).
B18 and B17's refusal of dates were chosen in building; U4 keeps the latter.
A count of months or years written out that is not whole is refused (`check/period-count-not-whole`, legalese/l4-ide#1573).
One that is worked out is refused by `months` and `years` when an act is tested against its deadline; a trace that stops before any act shows the deadline as written, with no refusal.
`1.5 days` still counts, unruled.
Nor can a contract state its own start (T1), which would replace B17's test.

Periods need dated traces, which do not need Part 1.

### What it touches

- `lts`: is a period's last day given before any event? Ours says "not known here".
- Service: it starts at a number. What does it say to a period?
- Exports: a timer holds days and weeks. What stands for a month?

### Known faults

- Part 1's first fault is also that of a period and of a trace's start (legalese/l4-ide#1568).
- `l4 explore` cannot run a period, and says falsely that the trace "does not start at a date" (legalese/l4-ide#1574).
- With `IMPORT periods`, a value named `day`, `month` and so on after another name is read as the period word: `` `double` day `` is refused. Your own function `day` of a number cannot be called (smucclaw/l4-ide#1137, now in legalese/l4-ide#1499).

### Tests to take

Take the library `jl4-core/libraries/periods.l4`, all the words of B15.

These land with this page, in `jl4/examples/ok/`: `dated-trace-order.l4` (B14), `dated-trace-event-value.l4` (B11) and `period-needs-a-date.l4` (B17).
They need only the two parts, as do, under `jl4/examples/`, `ok/period-singular.l4`, `ok/period-deadline-own.l4`, `ok/broken-prohibition-dated.l4` (`main` words a broken prohibition otherwise) and `not-ok/tc/dated-trace-number-stamp.l4`.

These also use a `GIVEN` under a section heading or an `EVERY`: `ok/dated-trace.l4`, `ok/period-deadline.l4`, `ok/period-deadline-dated.l4`.

## The design record

It is `specs/todo/EVERY-EACH-QUANTIFIER-SPEC.md`: §5.1.1 for `OF`, §5.1.2 and §5.1.2.2 for the window, §5.1.2.1 for the calendar, §5.2 for the day after a `LEST`, §2.6 for the rulings of 2026-09-21.
Where it differs, this page is right.
No longer true there: the heading of §5.1.2.1, which says that U1 to U4 are not built (of them only U3, tables of holidays, is not); the refusal of `THE JOIN` after every `LEST` (§5.1.1.1, refusal 2); and that the three phrases as numbers are not built (§5.1.2.2 and §5.1.3).
For the user's side: `AFTER.md`, `consequences.md`, `dated-traces.md` and `periods.md` in `doc/reference/regulative/`.
