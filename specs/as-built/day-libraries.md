# Business days, stretches of days, numbered paragraphs

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures, and runs of an `l4` built from it.
`calendar`, `stretches` and `hierarchy` are three libraries, each one file of plain L4 in `jl4-core/libraries/`; the compiler has only their names, in its list of embedded libraries (`jl4-core/src/L4/API/EmbeddedLibraries.hs`).
`main` (release 1.7.126) has none of them, and takes each file as it is: put beside a file that imports it, each checks, and the assertions in them hold.
Unless a line says otherwise, both builds gave the answers below.

## Business days and holidays

"Within five days; if the fifth is a weekend or a holiday, the next business day."
`WITHIN` counts days and knows no holidays; the library works out the day.

```l4
IMPORT daydate
IMPORT calendar

`office days` MEANS `weekdays except` (LIST (YMD 2026 12 25), (YMD 2026 12 28))

#EVAL `next business day on or after` `office days` (YMD 2026 12 25)    -- 29 December
```

### The rules of `calendar`

- A1. A calendar is a function from a `DATE` to a `BOOLEAN`, `TRUE` for a business day.
  `weekdays only` is Monday to Friday, and `weekdays except` takes a list of dates off it; a list of numbers is refused (`check/type-mismatch`).
  Open in two places: ``GIVEN d YIELD `here` d AND `there` d``.
  A weekend of Friday and Saturday is written by hand: ``NOT (`Weekday of` d EQUALS Friday OR `Weekday of` d EQUALS Saturday)``.
- A2. With that calendar, `c`, whose two dates are a Friday and a Monday:

  | Written                                          | Answer                                             |
  | ------------------------------------------------ | -------------------------------------------------- |
  | `next business day on or after` c, 25 December   | 29 December                                        |
  | the same, 24 December                            | 24 December                                        |
  | `previous business day on or before` c, 25 Dec   | 24 December                                        |
  | `modified following business day` c, 30 Jan 2027 | 29 January, since the next one is in another month |
  | `add business days` c 1, 24 December             | 29 December                                        |
  | `add business days` c 3, 24 December             | 31 December                                        |
  | `add business days` c 0, 25 December             | 25 December, open or not                           |
  | `business days between` c, 24 and 31 December    | 3: the first day is not counted, the last is       |

- A3. A run stops, with the reason, at a count that is negative or not whole, a span that ends before it starts, 366 days without a business day, and a date before the year 1.
  So "three business days before the hearing" has no function.
- A4. A list that has run out answers in silence: above, 25 December 2028 is a business day.
  A calendar can say how far it knows; a search that comes to 2027 then stops with that sentence, also as a deadline:

  ```l4
  GIVEN date IS A DATE
  GIVETH A BOOLEAN
  `office days of 2026` date MEANS
    IF DATE_YEAR date EQUALS 2026
    THEN `office days` date
    ELSE REFUSE "the holiday table covers 2026 only"
  ```

- A5. As a deadline, after `notify d`: ``MUST pay WITHIN 0 OF (`next business day on or after` `office days` (d PLUS 5))``.
  An act on that day is in time; on the next, late (`ok/calendar-rollover.l4`).
  `main` has no `WITHIN … OF`, and its traces take day numbers, `DATE_SERIAL (YMD …)`, and no dates.
  `WITHIN ((…) MINUS d)` counts from the day on which the notice is given, so it agrees only if that is day `d`.
  After a notice that carries 20 December and is given on the 22nd, the last day is the 31st and not the 29th, in silence, on both builds.
- A6. Each function has a second form over day numbers (30 October 2026 is 740283), because `THE JOIN` is a number.
  It refuses one below 365, as in a trace that begins `AT 0`, and takes a spreadsheet's number, 693958 less, for another day, in silence.

### Who decided, and what it needs

Meng ruled the names (2026-10-24) and, on 2026-12-02, that a calendar is over dates, that A6 stays for a time, and that no country's holidays go in.
Chosen in building: `TRUE` for open, the 366 days, which end is counted, what 0 does.
A5 needs [windows](windows-and-dated-traces.md).
That the act itself must fall on a business day is another question: ``PROVIDED `is a business day` c (THE TIME OF THE ACTION)`` ([its page](what-became-of-a-duty.md)).

### Tests to take, and the record

The 176 assertions in `calendar.l4`.
`ok/calendar-rollover.l4` needs only `WITHIN 0 OF`; `ok/calendar-rollover-join.l4`, `THE JOIN` too.

The record is `specs/todo/ACT-TIME-GUARD-SPEC.md`, §3, §6 and §7; for the user, `doc/reference/libraries/calendar.md`.

## Stretches of days

"Does the notice run into the holidays?"
A stretch has a first and a last day, both in it.

```l4
IMPORT stretches

#EVAL `the relation of` (`the days from` 1 `through` 10) `to` (`the days from` 11 `through` 20)    -- Meets
```

### The rules of `stretches`

- S1. `` `the days from` 10 `through` 20 `` and `` `the days from` 10 `up to but not including` 21 `` are one stretch; ``3 `days after` 10`` is days 11 to 13.
  Days are numbers or dates, never mixed (`check/ambiguous-identifier`).
- S2. Exactly one of Allen's thirteen relations holds; `the relation of` names it, and each has a function:

  | a to b     | Written                  | b to a          | Written                    |
  | ---------- | ------------------------ | --------------- | -------------------------- |
  | `Before`   | `leaves a gap before`    | `After`         | `follows with a gap after` |
  | `Meets`    | `runs straight into`     | `Met by`        | `follows straight on from` |
  | `Overlaps` | `overlaps the start of`  | `Overlapped by` | `overlaps the end of`      |
  | `Starts`   | `is the opening part of` | `Started by`    | `has as its opening part`  |
  | `During`   | `falls strictly inside`  | `Contains`      | `strictly contains`        |
  | `Finishes` | `is the closing part of` | `Finished by`   | `has as its closing part`  |
  | `Equals`   | `is the same stretch as` | `Equals`        |                            |

- S3. Days 1 to 10 and 10 to 20 share a day, so they overlap.
  Two single days can only be `Before`, `Meets`, `Equals`, `Met by` or `After`.
- S4. Also: `falls within`, `covers`, `shares time with`, `is over before the start of`, `begins after the end of`, and `the number of days in`.
- S5. A run stops, with the reason, at a last day before the first, a day that is not whole, or no days; `Stretch OF 20, 10`, only when a function reads it.
- S6. No end can be left open; two that run to 31 December 9999 instead are said to end together.

### Who decided, tests, and the record

Meng asked for it, and ruled that a period leaves out the day it is counted from (2026-09-21); the rest was chosen in building.
Take `ok/stretches-relations.l4`; its 315 assertions hold on `main`.
No design record; the choices are in `doc/reference/libraries/stretches.md`.

## Numbered paragraphs

For recitals and the like, carried along with their numbers.

```l4
IMPORT hierarchy

clauses MEANS
  item "Clauses" (item "Payment") (labeled "2b" "Late payment") (item "Delivery")

#EVAL `render outline` `default scheme` clauses
-- LIST "Clauses", "1\tPayment", "2b\tLate payment", "2\tDelivery"
```

### The rules of `hierarchy`

- H1. An outline is a tree: each entry has a text, a numbering, and the entries below it.
  Numbers are not stored; `render outline` gives them.
- H2. `item` takes a text and up to four entries, or a list of them; five are refused (`check/ambiguous-identifier`).
- H3. The answer is a list of strings: the text at the top, with no number, then for each entry its path, a tab and its text.
  `default scheme` numbers `1`, `1.A`, `1.A.i`, `1.A.i.a`; `body scheme`, `a`, `a.i`, `a.i.A`; below a scheme's last level, 1, 2, 3.
- H4. `labeled "2b"` stands outside the count (1, 2b, 2), `numbered "2b"` uses up a number (1, 2b, 3), and `restartAt 7` counts on from 7.
  These three take no entries of their own (`check/wrong-argument-count`); write the record, `RoseTree OF (Item OF …), …`.
- H5. `count nodes`, `depth`, `flatten` and `map tree` work on a tree of anything.

Nothing else in the language reads an outline; it has no tie to the `§` headings.

### Known faults

- Letters stop at Z: the 27th and 28th entries both get an empty number, in silence (legalese/l4-ide#1615).
- `restartAt 0` among letters gives two entries the number `a`, in silence.
  A comment on #1615.

### Who decided, tests, and the record

The record names nobody who ruled; it came with pull request #109 (July 2026).
Take the 14 assertions in `hierarchy.l4`; `ok/bullet-list-dot.l4` needs [bullets](writing-forms.md#lists-as-bullets).
There is no design record but the comments in the file.
