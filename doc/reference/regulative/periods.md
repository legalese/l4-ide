# Deadlines in weeks, months and years: calendar periods

Contracts and statutes often set a deadline as a period of the calendar: "within two months of delivery", "not earlier than one week after notice".
A month is not a fixed number of days.
One month from 15 March ends on 15 April, and one month from 31 January ends on the last day of February.
L4 lets you write such a period after `WITHIN` and `AFTER`, and works its last day out on the calendar.

```l4
IMPORT prelude
IMPORT daydate
IMPORT periods

DECLARE Person IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF deliver

GIVETH A DEONTIC Person Action
`deliver within a month` MEANS
  PARTY Seller MUST deliver WITHIN 1 month

#TRACE `deliver within a month` AT (YMD 2026 1 31) WITH
  PARTY Seller DOES deliver AT (YMD 2026 3 1)
```

`l4 run` says the delivery on 1 March 2026 was late, and names the last day it could have been made:

```
  DEONTIC BREACHED:
    ...
    at
      2026-03-01, Sunday
    ...
    before their deadline, which was at
      2026-02-28, Saturday
```

## A period needs a trace that starts at a date

A period counts calendar days, so it needs a clock that reads calendar days: a `#TRACE` that starts at a `DATE`.
[Traces on the calendar](dated-traces.md) says what such a trace is.

On a trace that starts at a number, the rule is refused when it reaches the period, and the refusal says why:

```
WITHIN takes a calendar period here, which counts calendar days, but this trace does not start at a date: this obligation's clock read 0 when it was entered. Start the trace at a DATE (#TRACE … AT (YMD …)), with its events stamped with dates, or write the edge as a number of the trace's units.
```

The check cannot be made earlier, when the rule is checked, because a rule is checked apart from the traces that run it.

## How a period is counted

**The day you count from is not counted, and the last day is**, which is the rule most statutes use (see [Counting days](consequences.md#counting-days)).
Two days from Monday 1 June end on Wednesday 3 June: a delivery on Wednesday is in time, and one on Thursday is late.

- **Months and years** count to the same day of the month, or to the month's last day when it has no such day: one month from 31 January 2026 ends on 28 February 2026, and one year from 29 February 2028 ends on 28 February 2029.
  This is what `add months` and `add years` in the date library do.
- **Months and years count whole months and years.**
  A month's length depends on the month, so a part of one has no day to end on.
  A count of months or years written out that is not a whole number is a check error (`check/period-count-not-whole`): `WITHIN 1.5 months` is refused, where it used to count one month without a word.
  A count that is worked out, and is not whole when the period is counted, is refused then, and the run says why: `The model refuses to answer: a period of months counts whole months, and this count is not whole`.
  The period is counted when an act is tested against its deadline, so a trace that stops before any act has been tested prints the obligation with the deadline as written and no refusal; the refusal comes with the next act.
  Write a whole count, or count days: a count of days or weeks may be a fraction.
  A count after `EXPIRES AFTER` is held to the same whole count.
  A negative count written out after `AFTER`, `WITHIN` or `EXPIRES AFTER`, `AFTER -3 days` for one, is a check error as well (`check/negative-window-offset`).
- **Where a period counts from** is wherever a number in the same place would count from: the moment the obligation starts; for a bare `WITHIN` beside an `AFTER`, the moment the window opens; for `WITHIN … OF THE JOIN`, the join.
  So `AFTER 1 weeks WITHIN 2 weeks`, on a trace that starts on Monday 1 June, opens on Monday 8 June and closes on Monday 22 June.
- **An instant part-way through a day** is counted from its day: `AFTER 0.5 WITHIN 2 days` from 1 June opens at noon on 1 June and closes on 3 June.
- **The deadline is the period's last day**, exactly as `BEFORE` that day would be, so an act stamped with that day's date is in time (see the last limit below for a time of day).

A bare number keeps its meaning beside a period: `WITHIN 30` is still 30 days on a dated trace.

## The words

`IMPORT periods` gives a word for each of four units, each taking a number: `days`, `weeks`, `months` and `years`.
Each has a singular, `day`, `week`, `month` and `year`, which means exactly what its plural means, here and in the exports.
Either goes with any count, so `WITHIN 1 month`, `WITHIN 1 months` and `WITHIN 3 month` are all accepted; nothing checks that the word agrees with the count.
`calendar days` and `calendar day` mean exactly what `days` means; they are two words, so write them in backticks: ``WITHIN 3 `calendar days` ``.
None of the words counts business days.

## A period of your own

Some laws count a period another way.
Some interpretation Acts count a period of months straight to the corresponding day of the month that many months on, so that it ends on the day before that day, or on the last day of the month if that month has no such day.
A period is built with `PERIOD_COUNTED_BY`, which takes a function from the day the period is counted from to its last day, so you can write that rule as a period of your own:

```l4
IMPORT daydate

GIVEN n IS A NUMBER
      s IS A DATE
GIVETH A DATE
`the day before the corresponding day` n s MEANS
    IF   DATE_DAY s AT MOST `Days in month` targetMonth targetYear
    THEN Date (DATE_DAY s) targetMonth targetYear MINUS 1
    ELSE Date (`Days in month` targetMonth targetYear) targetMonth targetYear
    WHERE
        monthCount MEANS ((DATE_YEAR s) TIMES 12) PLUS ((DATE_MONTH s) MINUS 1) PLUS n
        targetYear MEANS FLOOR (monthCount DIVIDED BY 12)
        targetMonth MEANS (monthCount MODULO 12) PLUS 1

GIVEN n IS A NUMBER
GIVETH A PERIOD
n `months counted straight` MEANS
    PERIOD_COUNTED_BY (GIVEN d YIELD `the day before the corresponding day` n d)
```

Then ``WITHIN 1 `months counted straight` `` is a deadline like any other.

## What a run shows

In text output, every date a dated trace prints comes with its weekday; [Traces on the calendar](dated-traces.md#the-limits) says what the JSON outputs and `l4 explore` print instead.
A deadline the run has not yet reached is printed as the period's last day:

```
PARTY Seller MUST deliver AFTER 2026-06-08, Monday BEFORE 2026-06-22, Monday HENCE FULFILLED
```

When a number a period depends on is not known (a section `GIVEN` with no value, say), the run stops and names it, as it does for any other unknown.

## The limits

- **Only a trace that starts at a date.** `jl4-service` starts every run at a number, so there a rule that reaches a period is refused when it runs, as on any trace that starts at a number.
  A contract that the service [keeps as an instance](ledger.md) is refused sooner, when the instance is made, if a period stands in one of its limits of time, or in one of a rule that it uses.
- **The exports turn only a period of days or weeks into a timer.**
  The BPMN export draws `WITHIN 2 days` as the timer `P2D` and `WITHIN 3 weeks` as `P21D`, with an advisory note: a timer runs from the moment its activity starts, not to the end of a calendar day.
  A period of months or years, one whose count is not a whole number written out, or a period of no days, gets no timer: the boundary event carries the deadline's text as a condition, with a blocking note.
  So does an anchored period, `WITHIN (2 days) OF THE JOIN`, as any anchored deadline does, and a period after `AFTER` gets the blocking `P-WINDOW-OPENING` note any `AFTER` gets.
  Only a period written out at the deadline is read: one given by name or as an input (`WITHIN p`) gets no timer and the note any unreadable deadline gets.
  The MLIR/WASM export fails closed on a period, as it does on any deadline that is not a number written out.
  The DMN export leaves regulative rules out whatever their deadline.
  See [DMN and BPMN](../../exports/dmn-bpmn.md#what-doesnt-survive).
- **`l4 lts` does not work out a period the run has not reached.** Before any event, `l4 lts` lists a deadline written as a period as not known, with the reason (`the WITHIN is not a number but PERIOD_COUNTED_BY OF <function>`), although `l4 run` prints its last day. Once an event has made the run work it out, `l4 lts` shows the date too.
- **An empty window is found only by the run.** The check for a window that closes before it opens, made when the rule is checked, reads only edges that are numbers written out. With a period on either edge it is not made then; the run adds a note when it gets there.
- **The words take their names.** `IMPORT periods` defines `days`, `weeks`, `months` and `years`, and their singulars, as functions of a count written before them, so in a file that imports it a function of your own with one of those names that takes a number cannot be called: `day 4` fails the check, because the checker cannot choose between the two. A function of anything else can: `excel-date`'s `day`, `month` and `year` of a date work beside `IMPORT periods`, except on a name that is defined further down the file with no `GIVETH`. A value of your own with one of those names can be read as the word too, with what is written before it as its count: with `day MEANS 15`, `` `double` day `` fails the check with a type error, and `` `double` (day) `` works. A record's field read with `'s` (`s's month`), and a function's input called `month` in arithmetic (`month PLUS 1`), still work; other uses of such a name are not measured. For a date's parts, the built-ins `DATE_DAY`, `DATE_MONTH` and `DATE_YEAR` need no import and are never read as a period. The checker's fault is [smucclaw/l4-ide#1137](https://github.com/smucclaw/l4-ide/issues/1137).
- **Not on an `EVERY`'s join line.** The `WITHIN` on a `ONCE` or `UPON` line takes a number only; a period there is refused when the rule is checked. A period on the act itself, `EVERY p IN people MUST deliver WITHIN 2 days`, is counted for each member.
- **A time of day on the last day is late.** The deadline is the start of the period's last day, and every stamp written in a dated trace is a whole day, so an act stamped with that day's date is in time. An event built outside the trace can carry a time of day ([Traces on the calendar](dated-traces.md#the-limits)), and one stamped part-way through the last day is late, as it is for `BEFORE` that day.

## See also

- [Traces on the calendar](dated-traces.md), for traces that start at a date.
- [Consequences](consequences.md#counting-days), for the counting rule and the clocks it counts from.
- [AFTER](AFTER.md), for the window's two edges.
