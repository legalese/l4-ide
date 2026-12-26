# stretches

Stretches of time, and the thirteen ways two of them can stand to each other.
Import it with `IMPORT stretches`.
It brings in `daydate`, so `YMD` is there too when you build dates.

"The works must not run into the exam period."
"The lease overlaps the licence by one day."
"The notice period ends the day before the new term begins."
Each compares two stretches of time, and each turns on a question the words leave open: does the last day count?
This library counts it, says so in the code, and gives a plain name to every relation a lawyer is likely to mean.

```l4
IMPORT stretches

`the exams` MEANS `the days from` 10 `through` 20

#EVAL (`the days from` 5 `through` 10) `shares time with` `the exams`
```

gives `TRUE`: the works end on day 10, which is the first day of the exams.
Write the works as `` `the days from` 5 `through` 9 `` and it gives `FALSE`.

**Example:** [stretches-example.l4](stretches-example.l4)

A draft.
The names, the choices under [What was assumed](#what-was-assumed) and the refusals were decided by Claude on 26 December 2026, pending Meng's review.
The counting rule is not new: it is the one L4 already uses for a deadline (the ruling B6, 21 September 2026).

## Does the last day count?

Yes, and so does the first.
A stretch is a run of whole days with a **first day** and a **last day**, and both of them are days of the stretch.
`` `the days from` 10 `through` 20 `` is eleven days.
The two fields are called `first day` and `last day`, so the code says it.

There are three ways to build a stretch, and each says which days count.

| You write                                             | Which days count                 | The stretch        |
| ----------------------------------------------------- | -------------------------------- | ------------------ |
| `` `the days from` 10 `through` 20 ``                 | both ends                        | days 10 to 20      |
| `` `the days from` 10 `up to but not including` 21 `` | the first, not the end           | days 10 to 20      |
| ``3 `days after` 10``                                 | not day 10, the day counted from | days 11, 12 and 13 |

The third is how [periods](../regulative/periods.md) and [calendar](calendar.md) count a deadline: the day you count from is not counted, and the last day is.
A stretch written in two ways that mean the same days is one stretch: the second row is the first.

A stretch of dates works the same way: `` `the days from` (YMD 2026 12 25) `through` (YMD 2027 1 5) `` is twelve days, across the new year.

### Why the answer matters

Allen's calculus describes a stretch as a pair of points, and a pair of points does not say whether the last day counts.
Whether two stretches that "meet" share a day depends on it.
Here, day 1 to day 10 `runs straight into` day 11 to day 20: no day lies between them and no day belongs to both.
Day 1 to day 10 and day 10 to day 20 do not meet.
They share day 10, and `shares time with` says so.
If you meant the second pair to meet, write the second stretch as day 11 to day 20.

## The relations people say every day

These are the ones to reach for first.
Each is a function of two stretches, written between them.

| Write                                 | It holds when                                                     |
| ------------------------------------- | ----------------------------------------------------------------- |
| ``a `falls within` b``                | every day of `a` is a day of `b`. They may begin or end together. |
| ``a `covers` b``                      | every day of `b` is a day of `a`. The other way round.            |
| ``a `shares time with` b``            | at least one day belongs to both.                                 |
| ``a `is over before the start of` b`` | `a` ends before `b` begins. There may be a gap or none.           |
| ``a `begins after the end of` b``     | `a` begins after `b` is over. There may be a gap or none.         |

## Allen's thirteen

James Allen showed in 1983 ("Maintaining knowledge about temporal intervals", Communications of the ACM) that two stretches of time stand in exactly one of thirteen relations.
Every one is a function here, with a name written to be read in a contract.
For two stretches `a` and `b`, exactly one of them holds, and `` `the relation of` a `to` b `` says which.
It gives one of `Before`, `Meets`, `Overlaps`, `Starts`, `During`, `Finishes`, `Equals`, `After`, `Met by`, `Overlapped by`, `Started by`, `Contains` and `Finished by`, which is what a `CONSIDER` can match on.

| Allen's name  | In L4: `a` … `b`           | `a` is days | `b` is days | On days 1 to 9                |
| ------------- | -------------------------- | ----------- | ----------- | ----------------------------- |
| Before        | `leaves a gap before`      | 1 to 2      | 5 to 7      | `a ##.......` / `b ....###..` |
| Meets         | `runs straight into`       | 1 to 3      | 4 to 7      | `a ###......` / `b ...####..` |
| Overlaps      | `overlaps the start of`    | 1 to 4      | 3 to 7      | `a ####.....` / `b ..#####..` |
| Starts        | `is the opening part of`   | 1 to 3      | 1 to 7      | `a ###......` / `b #######..` |
| During        | `falls strictly inside`    | 3 to 5      | 1 to 7      | `a ..###....` / `b #######..` |
| Finishes      | `is the closing part of`   | 5 to 7      | 1 to 7      | `a ....###..` / `b #######..` |
| Equals        | `is the same stretch as`   | 2 to 6      | 2 to 6      | `a .#####...` / `b .#####...` |
| After         | `follows with a gap after` | 5 to 7      | 1 to 2      | `a ....###..` / `b ##.......` |
| Met by        | `follows straight on from` | 4 to 7      | 1 to 3      | `a ...####..` / `b ###......` |
| Overlapped by | `overlaps the end of`      | 3 to 7      | 1 to 4      | `a ..#####..` / `b ####.....` |
| Started by    | `has as its opening part`  | 1 to 7      | 1 to 3      | `a #######..` / `b ###......` |
| Contains      | `strictly contains`        | 1 to 7      | 3 to 5      | `a #######..` / `b ..###....` |
| Finished by   | `has as its closing part`  | 1 to 7      | 5 to 7      | `a #######..` / `b ....###..` |

The six rows after `Equals` are the first six read the other way: ``a `leaves a gap before` b`` holds when ``b `follows with a gap after` a`` does.
Exactly one of the thirteen holds, and every one of the five everyday relations is a union of them: `falls within` is `Starts`, `During`, `Finishes` and `Equals`; `shares time with` is all but `Before`, `Meets`, `Met by` and `After`.
The tests check this on every pair of stretches within days 1 to 6, and check the answer for each pair within days 1 to 5 against Allen's definitions written out apart from the library.

## Numbers and dates

A stretch of numbers counts the days of the trace's clock: whole numbers, such as `THE JOIN` and the times in a `#TRACE` that starts at a number.
A stretch of dates counts calendar days.
They are different types, `Stretch` and `` `Dated stretch` ``, so a stretch of numbers is never compared with a stretch of dates by mistake.
The phrases that build a stretch, and the relations between two stretches, work on both.
`the days of` and `the dates of` convert from one to the other.
`` `the days of` `` gives the day numbers of a stretch of dates, as `DATE_SERIAL` counts them, and `` `the dates of` `` goes the other way.
`` `the number of days in` `` gives the length of either.

## What it refuses

A refusal says why, and stops the rule that asked.

| You wrote                                             | The reason it gives                                                                           |
| ----------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| `` `the days from` 10 `through` 5 ``                  | a stretch cannot end before it starts: its last day comes before its first day                |
| `` `the days from` 10 `up to but not including` 10 `` | a stretch up to but not including a day must start before that day: this one has no day in it |
| ``0 `days after` 10``                                 | a stretch of days after a day needs at least one day                                          |
| `` `the days from` 1.5 `through` 4 ``                 | a stretch counts whole days: a first or last day that is not a whole number is not a day      |

A stretch written with its fields, `Stretch OF 20, 10`, is checked when a relation reads it, not when it is written, and is refused with the same reason.

## An example: noisy works and the exams

The example file has the contractor promise no noisy works in the exams, in two shapes.
In the first, the report of the works carries its own stretch of time.
In the second, a start and a stop are two events, and the stretch runs from the start (`THE JOIN`) through the time of the stop (`THE TIME OF THE ACTION`).
The block below is the first shape with the second trace of that shape, works on days 5 to 10, which is breached.

```l4
IMPORT stretches

DECLARE Actor IS ONE OF Contractor
DECLARE Act IS ONE OF
    `do noisy works` HAS `when` IS A Stretch

`the exams` MEANS `the days from` 10 `through` 20

GIVETH A DEONTIC Actor Act
`no works in the exams` MEANS
  PARTY Contractor
  SHANT `do noisy works` w PROVIDED w `shares time with` `the exams`
  WITHIN 100

#TRACE `no works in the exams` AT 0 WITH
  PARTY Contractor DOES `do noisy works` (`the days from` 5 `through` 10) AT 10
```

With works on days 5 to 9 and 21 to 24, nothing is breached.
With works on days 5 to 10, the rule is breached: day 10 is the first day of the exams.
With works on days 5 to 25, it is breached too.

## What it cannot do: tell that something is still going on

A stretch needs both ends.
An act that began and was never reported as stopped has no end, so there is no stretch to compare.
The last trace in the example file starts the works on day 5 and reports no stop.
It answers `FULFILLED`: no stop was reported, so nothing in the contract breaks the promise, though the works may be running still, through the exams.
The library cannot tell that an act is still going on, and neither can the rule, unless something reports its end.
The fourth and fifth traces of the example file show what it can do when the end is reported.
How a contract is to say that something goes on from one day to another is set out in `specs/todo/LASTING-DUTIES-SPEC.md`.
Its status, on 26 December 2026, is that the way is ruled, the details are assumed, and nothing is built.

## What was assumed

Decided by Claude on 26 December 2026, pending Meng's review:

- The name `stretches`, the names of the thirteen relations and of the five everyday ones, and the three phrases that build a stretch.
- That a stretch built `` `the days from` … `through` `` counts its first day.
  Only the third phrase, `` `days after` ``, leaves out the day it counts from, as B6 requires of a period.
- That a stretch counts whole days, and a first or last day that is not a whole number is refused.
- That a stretch with no day in it is refused, as a backwards stretch is.
  Allen's thirteen are exclusive and exhaustive only for stretches that have length.
- That a day number below 365 is not refused, as it is in [calendar](calendar.md): a stretch of numbers is on the trace's clock, and a small number is a real day there.
