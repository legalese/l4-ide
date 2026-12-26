# Traces on the calendar: starting a `#TRACE` at a date

A `#TRACE` runs a contract against a list of events and tells you where it stands afterwards: what is still owed, by whom and by when, or who is in breach.
Its clock can count in one of two ways.

- **Start it at a number** (`AT 0`) and it counts in units nobody has named. `WITHIN 30` means thirty of them, and every instant it prints is a number. This is how traces have always worked, except that `l4 run` now says where the clock stands beside a residual ([below](#a-trace-that-starts-at-a-number-says-where-its-clock-stands)).
- **Start it at a date** (`AT (YMD 2026 6 1)`) and it counts calendar days. `WITHIN 30` means thirty days, every time you write in its events is a date, and every instant it prints is a date with its weekday.

The second is a **dated trace**.
Use it whenever the contract's deadlines are dates in the real world: a lease, a loan, a statutory period.

```l4
IMPORT prelude
IMPORT daydate

DECLARE Person IS ONE OF Buyer, Seller
DECLARE Action IS ONE OF pay HAS amount IS A NUMBER
                         deliver

GIVETH A DEONTIC Person Action
`pay after delivery` MEANS
  PARTY Seller MUST deliver WITHIN 30
  HENCE (PARTY Buyer MUST pay 100 WITHIN 14)
  LEST  BREACH

#TRACE `pay after delivery` AT (YMD 2026 6 1) WITH
  PARTY Seller DOES deliver AT (YMD 2026 6 10)
```

`l4 run` on this file says the buyer now owes payment by 24 June:

```
Result:
  PARTY Buyer MUST pay 100 BEFORE 2026-06-24, Wednesday HENCE FULFILLED
```

`YMD` comes from the `daydate` library (`IMPORT daydate`).
Any expression that gives a `DATE` will do as the start: a name, a name in brackets, a function call, or a `WHERE`.
A section `GIVEN` is a `DATE` too, but it has no value when the trace runs; see [When something goes wrong](#when-something-goes-wrong).

## What is a date, and what is still a number

| You write or read                                 | On a dated trace                                            |
| ------------------------------------------------- | ----------------------------------------------------------- |
| the start, `AT …`                                 | a `DATE`                                                    |
| each event's time, `PARTY … DOES … AT …`          | a `DATE`                                                    |
| `WAITUNTIL …`                                     | a `DATE`                                                    |
| `WITHIN n`, `AFTER n`                             | a number of days                                            |
| `BEFORE date`, `AFTER date`                       | a `DATE`, as before                                         |
| `THE ARMING`, `THE JOIN`, `THE DEADLINE`          | still numbers: the day number `DATE_SERIAL` counts in       |
| the residual's deadlines, a breach's times, notes | printed as dates with their weekdays: `2026-06-30, Tuesday` |

A deadline that is not a whole day, say `WITHIN 1.5`, prints its time of day too, in UTC: `2026-06-02, Tuesday, 12:00 UTC`.

`THE TIME OF THE ACTION`, which a `PROVIDED` can read, is a number too, the day number `DATE_SERIAL` counts in, so it is not compared with a small number such as 10: see [THE TIME OF THE ACTION](consequences.md#the-time-of-the-action).

A residual's closing edge prints with `BEFORE` and its opening edge with `AFTER`, the words that mean those instants in L4 source, and both dates count: an act on the `BEFORE` date is in time, and an act on the `AFTER` date is not too early, exactly as for a `BEFORE date` or an `AFTER date` you write yourself.

Events run in the order you write them, so write them in date order.
A trace that starts at a number puts its events in time order, whether a time is written as a number or as a name for one, and whether the event is written `PARTY p DOES a AT t` or `EVENT p a t`; events at one time keep the order you wrote them in, and a `WAITUNTIL` stays where you wrote it, as does an event given as any other expression, such as a rule that names one.
Before its events run, such a trace works out each time that is written as a name, a sum or any other expression, so that a name is put where the number it stands for would be.
A time that cannot be worked out that way stays where it is written, and the run works it out when it reaches that event: one that fails, one that takes more than 100 000 steps, and one that needs a request to another system, an environment variable, or to read or write a record in a ledger (the run has recorded nothing yet, so it would read something other than what it reads at the event).
That working out is not counted by `--max-steps`, while `--eval-timeout` and `--max-eval-memory-mb` apply to it and stop the run if they are passed, and they apply to a time whose event the run never reaches as well: a time that allocates more than `--max-eval-memory-mb` before it ends stops the run, though nothing would have read it.
`l4 lts` and the note under `l4 run`'s result read the time of an event too, to say where the clock stands, and they hold a time written as a name to the same bound: one that takes more than 100 000 steps is left out of that clock, so a name that never ends, written for an event the run never reaches, does not hold them up, and one that is only slow, and ends within the bound, costs them what it costs to work out, under `--eval-timeout` and `--max-eval-memory-mb`.
A trace's start written as a name is not held to that bound: `l4 lts`, `l4 explore` and the note read it under the counted budgets, as the start of a directive is, because the clock begins from it.
A start that never ends therefore stops at the step limit (10 000 000 steps, which `--max-steps` changes), as it would in a directive: `l4 explore` refuses the trace and names the limit, and `l4 lts` lists what it could not try and gives the limit as the reason.
The note replays each trace on its own: a limit passed in one trace's replay gives that trace no note, and does not take the notes of the traces after it.
Dated events are not put in order, so an event dated before the one written above it (or before the start) stops the run, naming both dates; `l4 lts` and `l4 explore --from-trace` refuse it in the same words.

## A trace that starts at a number says where its clock stands

A residual counts its deadlines from the clock: `WITHIN 9` is nine from the last event the contract looked at, in the order the trace runs its events.
A dated trace shows its deadlines as dates, so the reader needs no clock.
A number has no calendar to read it by, so after a trace that starts at a number `l4 run` adds a line to the result that says where the clock stands:

```text
FULFILLED RAND PARTY Q MUST y WITHIN 9 HENCE FULFILLED
NOTE: the clock stands at 1
```

`l4 lts` says the same in its own words (`after 1 event, the clock stands at 1`).
Both stand where the run does: for a contract that has not ended, at the clock its live obligations end at, which is the time of the last event in the order the run takes the events, and a `WAITUNTIL` counts as one.
`l4 lts` reads that clock from the run's own log, where it says "no more events; still waiting", and not from the text of the trace. So an event given as a rule that names one has its time too, a time that reads a ledger is the one the run read, and an alternative held apart from the other (an `ROR` whose first part can `REFUSE`) that was lost at an early event does not take the clock back to that event.
A `WAITUNTIL` stays where it is written, so one written after a later event moves the clock back: `PARTY tenant DOES ping AT 5` and then `WAITUNTIL 3` stand at 3 in `l4 run` and in `l4 lts`.
A time that cannot be worked out before the events run (above) stays where it is written too, and both read it where the run reaches it: if a name takes more than 100 000 steps to come to 5, the events written at that name and then at 3 leave the clock at 3, whichever of the two commands says it.
`l4 run` prints no clock once the contract has ended, with `FULFILLED` or a breach, and `l4 lts` then stands where the contract ended, or at the time of the last event in the run's order if that is later: an event written after the end is looked at by nothing, and does not say where the contract ended (the `seenAt` of a breach in `l4 lts --json` is where it ended).
`l4 explore --from-trace` replays the trace's events in the same order, and so does the note under `l4 run`'s result that names the events no obligation took.
It differs in two ways.
`l4 explore` works every time out to a number before it replays anything, under the counted budgets of a directive and without the run's ledger, so a time that takes more than 100 000 steps is still worked out, where the run would leave its event where it is written, and a time that reads a ledger comes to what it comes to outside the run, which can be another number than the run's.
An event whose time the run cannot work out before the events is put where that number says, and not left where it is written; a time that never ends costs `l4 explore` what it costs a directive.
And it refuses a history event written as an expression, `EVENT p a t` or a rule that names one, which the run places or leaves where it is written: write it out as `PARTY p DOES a AT t` to explore from it.
It can be a decimal: `NOTE: the clock stands at 1.5`.
A trace with no event stands at its start: `#TRACE … AT 3 WITH` with nothing under it prints `NOTE: the clock stands at 3`, when the start is a number written out.
A contract that an earlier `EVALTRACE` left at 2 still stands at 2 there, and the line says so: its deadlines count from 2 ([A run in more than one call](consequences.md#a-run-in-more-than-one-call)).
`l4 lts` gives the start as the clock, and each deadline at its own instant.
A start that is a name, a sum or any other expression is not worked out for the line, so no line is promised for it.

Add the number after an obligation's own `WITHIN` to the clock and you have the instant that obligation is due by, which is what `l4 lts` calls "due by"; for an `AFTER` window add its `AFTER` too.
That sum is not the instant of a `WITHIN` written `OF THE DEADLINE` or another anchor, which counts from the anchor, nor of a `WITHIN` inside a `HENCE` or a `LEST` that has not been entered yet, which counts from where it is entered.
No line is printed when no residual is left, after a contract that was fulfilled or one that was breached, or when the obligations of the residual do not stand at one clock, as a duty left by an earlier call beside a new one do not until an event comes; `l4 lts` says when each is due.
Like the dates, the line is in text output only, the editor's included: `l4 run --json`'s `value` and the state keys of `l4 explore` do not carry it.

## Mixing the two is refused

A trace is dated or it is not; the start decides.
A number written as an event's time in a dated trace is refused when the file is checked, with a message that says the trace starts at a date:

```
This #TRACE starts at a DATE, so each time written in its events, and each WAITUNTIL, is a DATE too.
The time here is expected to be of type

  DATE

but is here of type

  NUMBER
```

The other way round is refused as it always was: a date as an event's time in a trace that starts at a number.

## `l4 lts` on a dated trace

[`l4 lts`](lts-list.md) lists, for each `#TRACE`, what is owed now and what could happen next.
On a dated trace its text report prints every instant as a date: the clock, each due date, the opening of a window, each step's time, a breach's deadline.
A duration is still a number of days:

```
sale — after 1 event, the clock stands at 2026-06-10, Wednesday (the #TRACE on line 30)
    PARTY Seller DOES deliver AT YMD OF 2026, 6, 10
  Standing: in progress.

  Owed now:
    - Buyer MUST pay OF 100 — due by 2026-06-27, Saturday (AFTER 3 WITHIN 14)
```

A `BEFORE` date that needs no event is worked out and listed as a date.
One that depends on what a run supplies is listed as not known here, with the reason.

## When something goes wrong

Some of these stop the check or the run and say why.
Others give an answer that looks normal, so they are listed separately.

**Loud: the check or the run stops and says what is wrong.**

- A number as an event's time, or in a `WAITUNTIL`, on a dated trace: refused when the file is checked (above).
- A date as an event's time on a trace that starts at a number: refused, as it always was.
- An event written after a later one, or dated before the start: "This #TRACE's events must be written in date order: an event at 2026-06-02, Tuesday is written after 2026-06-03, Wednesday, the trace's start or an event before it." `l4 run` exits 1. This holds whether or not the contract still looks at that event: one written after the contract has ended is refused too, and the refusal replaces whatever the run would otherwise have given, a model's refusal or a result not yet known included. A trace that starts at a number is not checked for this, as before.
- A start that cannot be worked out, on a trace with events. A section `GIVEN` is the usual case: it has no value when a trace runs. The first event needs the start, so the run stops and names what was missing: "I could not continue evaluating, because I needed to know the value of `contract start` but it is an assumed term." `l4 run` exits 1.

**Quiet, with a note: the same start, on a trace with no events.**
Nothing needs the start, so the run does not stop.
A deadline that counts from that start is printed as the days it counts, `WITHIN 14`, because there is no date to count from, and a note under the result says so, and why.
A deadline that needs no start, a `BEFORE` date or an `AFTER` date, is still printed as a date, and then no note is needed.
`l4 run` exits 0.
`l4 lts` names each instant it counts from that start by how long after "the start" it falls, and says why it could not try each move; `l4 lts --json` gives the clock as `null`.

**Quiet, with a note: a date worked out from a default.**
A deadline the run has not reached yet is still printed as a date, and working that date out can read an input's `TYPICALLY` default that the run itself never read: `WITHIN grace`, where `grace` was left out and has a default of 14.
That default then has a note of its own under the result: "grace took its default 14 (declared at …), to work out a date shown above".
A default the run did read has the note every directive has for it (see [`TYPICALLY`](../types/TYPICALLY.md#beside-an-answer)), and not a second one.
A default read only by work that shows no date has no note: a deadline left in days because the start is unknown, or an event's time read only to check that the events are in date order, when they are.
If they are not, the refusal names that time as a date, and its default has the note.
Two exceptions, both rare: a default the start reads has the note whenever a date is shown, even one that does not count from the start, such as a `BEFORE` date; and a default that reaches a dated deadline only through a value first worked out for a deadline left in days has no note.
On a trace that starts at a number, the same deadline prints as it is written, `WITHIN grace`, and nothing reads the default.
`TYPICALLY` is deprecated, to be removed; see [Defaults without `TYPICALLY`](../types/defaults-without-typically.md).

**Silent: a dated trace that is not recognised as one.**
A trace is dated because the checker marks its start as a `DATE`.
If that mark were ever lost for some form of start (a defect in L4, not in your file), the trace would fall back to the number wording without a word: with no events, its residual would print `WITHIN 14` where it should print `BEFORE 2026-06-15, Monday`, with no note, and `l4 run` would exit 0.
With events, the run would stop with an internal error instead.
What would catch it is L4's own test suite: its goldens run a dated trace from each form of start, a name, a name in brackets, a function call and a `WHERE`, and a lost mark changes their output.
If a trace you started at a date prints no date and no note says why, report it.

## The limits

- **Only text output prints dates.** That is `l4 run`, `l4 lts` and the editor, in VS Code and in the browser. `l4 run --json` prints a residual as the evaluator holds it, its deadlines counted in days from its own clock (`WITHIN 14`), and a breach's times as day numbers (`740161`); its notes are the text `l4 run` prints, dates included. `l4 lts --json` prints every instant as a day number, as `DATE_SERIAL` counts it (1 June 2026 is 740132). `l4 explore` explores a dated trace on day numbers and prints numbers; the `#TRACE` it prints for you to paste back is the exception, and writes each time as `DATE_FROM_DMY day month year`, unless the path has a time of day in it, when the whole pasted trace is written on the day-number scale (`#TRACE … AT 740132 WITH`).
- **An event value built outside the trace keeps a number as its time.** The checks above cover the events written in the `#TRACE` itself. An `EVENT` built by a rule elsewhere still takes a number as its time, and on a dated trace that number is read as a day number, as `DATE_SERIAL` counts it: built with `DATE_SERIAL (YMD 2026 6 3)`, it is 3 June 2026; built with a small number such as `10`, it is a day in the year 0, and the event is refused as out of date order; the refusal then says to write its time with `DATE_SERIAL`.
- **Events must be written in date order, for now.** A dated trace stops at an event written after a later one (listed under "Loud", above). That is a provisional rule. An event can really be recorded after something that happened later than it, and L4 already tells when a fact held from when it was recorded (see [multi-temporal rules](../../tutorials/multi-temporal-modeling/multi-temporal-rule-modeling.md)); how a trace should read such an event alongside that has not been decided. Until it is, the trace stops rather than guess.
- **The date-order check stops at a time it cannot work out.** Once the run is over, the times are read again in the order written, and at the first one that cannot be worked out (one that names a section `GIVEN`, say) the reading stops without a refusal. An event written after that one, which the contract never looked at, is not checked. An event the contract does look at needs its time, so the run itself stops there and says why.
- **`EVALTRACE` stays as it was.** Written by hand, it takes a number as its start, and its instants print as numbers.
- **A residual's edge that cannot be worked out prints as written.** The printed copy works each edge out from the residual's own clock. An edge whose value the run could not find (an anchor that names a position the obligation does not have, say) prints as the evaluator left it, and so does the other edge of its window, so a window is never half dates and half numbers.

## See also

- [AFTER](AFTER.md), for the window's two edges and their absolute forms.
- [Calendar periods](periods.md), for a deadline written as weeks, months or years.
- [Consequences](consequences.md), for when each clock starts.
- [EVENT](EVENT.md), for what an event is.
- [`l4 lts`](lts-list.md), for what the listing shows.
