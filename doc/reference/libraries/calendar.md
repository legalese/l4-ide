# calendar

Deadlines counted in business days, and deadlines that move when they land on a weekend or a public holiday.
Import it with `IMPORT calendar`, together with `IMPORT daydate` if you build dates with `Day`, `YMD` or `Date`.

"Payment is due on the fifth day or, if that is not a business day, the next one."
"A notice is deemed received on the second business day after posting."
Both are calendar questions, and this library answers them.
For example, Saturday 31 October 2026 moved forward to a business day:

```l4
#EVAL `next business day on or after` `weekdays only` (Date 31 10 2026)
```

gives `DATE OF 2, 11, 2026`, the Monday.
Give it a list of public holidays with `weekdays except` and it skips those too; count in business days with `add business days` and `business days between`.

**Example:** [calendar-example.l4](calendar-example.l4)

## What a business-day convention is

Contracts and statutes often count in business days, or say what happens when a day falls on a weekend or a public holiday.
"Payment is due within five days; if the fifth day is not a business day, on the next business day."
"A notice sent by post is deemed received on the second business day after posting."
"Service may not be effected on a Sunday."

L4's `WITHIN` counts plain days.
It knows nothing about weekends or holidays, by design: which days count is a question about a calendar, and calendars differ by country, by city and by market.
So you work out the day with this library and anchor the deadline on it, as the page on [deadlines](../regulative/consequences.md#counting-days) says.

Banks and lawyers have names for the usual ways of moving a day, called **business-day conventions**.
"Following" moves a day that is not a business day forward to the next one, and leaves a business day alone.
"Preceding" moves it back.
"Modified Following" moves it forward unless that would cross into the next month, and then moves it back instead.

## Calendars and dates

A **calendar** says which days are business days.
It is a function from a date to `TRUE` (a business day) or `FALSE` (not one).
Calendars are over dates, so a list of holidays is a list of dates, and a number put where a date is wanted is an error when the file is checked, not a holiday that is silently never matched.
That a calendar is a function over `DATE` was ruled on 2 December 2026.

| Calendar                   | Business days                                                |
| -------------------------- | ------------------------------------------------------------ |
| `weekdays only`            | Monday to Friday                                             |
| `weekdays except` holidays | Monday to Friday, except the listed dates (a `LIST OF DATE`) |
| your own                   | whatever it says                                             |

An empty list is a calendar of Monday to Friday and nothing else: `` `weekdays except` EMPTY ``.
`weekdays only` and `weekdays except` take Saturday and Sunday as the weekend.
A calendar for a country whose weekend is Friday and Saturday has to be written by hand: [calendar-example.l4](calendar-example.l4) has one.

To write your own, give it one input, the date, say that it is a date, and say when it is a business day:

```l4
GIVEN date IS A DATE
GIVETH A BOOLEAN
`our calendar` date MEANS
    `is a business day` (`weekdays except` (LIST YMD 2026 12 25, YMD 2026 12 26)) date
```

Give your calendar a name and a declared `GIVEN date IS A DATE`, as above.
A calendar written inline as `GIVEN d YIELD …` works when it is passed straight to a function of this library, but one that is named on its own and calls an overloaded function such as `is weekday` is rejected as ambiguous: `is weekday` has a form for numbers and a form for dates, and nothing says which you mean.

No public holidays come with the library.
Holidays are data with their own source, and they change; a jurisdiction's holidays belong in a module of their own.
[`feiertage.l4`](https://github.com/legalese/l4-ide/blob/unstable/jl4/examples/ok/closing-the-loop/feiertage.l4) in the examples shows one for Germany, which computes the movable feasts and says when it is asked about a year it does not cover.

## Functions

Each function takes a calendar and a date, and gives a date, except where the table says otherwise.

| Function                                           | Gives   | What it does                                                                                                                  |
| -------------------------------------------------- | ------- | ----------------------------------------------------------------------------------------------------------------------------- |
| `is a business day` calendar date                  | BOOLEAN | `TRUE` when the date is a business day on the calendar                                                                        |
| `next business day on or after` calendar date      | date    | The date itself if it is a business day, otherwise the next one. This is the "Following" convention.                          |
| `previous business day on or before` calendar date | date    | The date itself if it is a business day, otherwise the last one before it. This is the "Preceding" convention.                |
| `modified following business day` calendar date    | date    | "Modified Following": as `next business day on or after`, unless that leaves the month, and then the last business day before |
| `add business days` calendar n date                | date    | The n-th business day after the date. The date itself is not counted. With n = 0 the date comes back unchanged.               |
| `business days between` calendar first last        | NUMBER  | How many business days come after the first date and on or before the last                                                    |

**"Following" is not "the following business day".**
In ordinary English, "the following business day" is the day after: a notice sent on a Monday is received on "the following business day", Tuesday.
The "Following" convention leaves a Monday where it is.
That is why the convention is named `next business day on or after`, and why there is no function called "following".
For the English sense, count one business day: `add business days` `weekdays only` 1 d gives the first business day strictly after d, whether or not d is itself a business day.
Choose by asking whether the day itself can be the answer.

**The names were chosen on 24 October 2026** (ruling CAL, recorded in `specs/todo/ACT-TIME-GUARD-SPEC.md`, section 7): plain English that says whether the day itself counts.
The finance vocabulary of the ISDA definitions (`following business day`, `modified following business day`, `preceding business day`, `modified preceding business day`) matches how banks draft, and is not used here; there are no aliases for it.
The ACTUS data dictionary (version 1.4, term `businessDayConvention`, read on 25 October 2026) names nine conventions: `NOS`, `SCF`, `SCMF`, `CSF`, `CSMF`, `SCP`, `SCMP`, `CSP` and `CSMP`.
It keeps "shift the date, then calculate" apart from "calculate, then shift the date".
(The dictionary prints `SCMP` a second time for the last one, Calculate-Shift Modified-Preceding; this page writes `CSMP` for it, following its name.)
L4's [actus](actus.md) library does not match these.
It declares codes of its own (`SCR`, `SCRF`, `SCRP`, `SCRMF`, `SCRMP`) and computes none of them; this library does not wire them up either.

`business days between` counts the way `WITHIN` does: the day you count from is not counted, and the last day is.
So `business days between` cal d (`add business days` cal n d) is n.
Excel's `NETWORKDAYS` (in [excel-date](excel-date.md)) counts both ends, and so gives one more when the first day is a business day.

## Day numbers: for now, for `THE JOIN`

A trace is the scripted run of events you test a contract with, and its clock counts days as numbers.
`THE JOIN`, the `AT` time of the earlier act, is such a number, and so is the day an event carries if you declare it `IS A NUMBER`.
So every function in the table has a second form of the same name that takes a **day number**, a whole number that counts days, and gives a day number back, so that a day number can go in and a day number come out without writing `Date (…)` around it.
(A `WITHIN … OF` anchor also takes a date: [Dates as anchors](../regulative/consequences.md#dates-as-anchors) says that the machine lowers it to its serial on a trace stamped in date serials, and that on a trace that starts `AT 0` it refuses a date anchor with an error.)
`Day 30 10 2026` gives the day number of Friday 30 October 2026, which is 740283; each later day is one higher; `DATE_SERIAL (YMD 2026 10 30)` gives the same number.
Day number 365 is 1 January 0001.
`business days between` takes two day numbers and gives a count either way.

The calendar you pass is the same calendar over dates in both forms.
The day-number form reads the number as a date, does the work on dates, and gives the answer back as a number.
So on the same day the two forms agree: `` `next business day on or after` `weekdays only` (Day 31 10 2026) `` is the number of the date that `` `next business day on or after` `weekdays only` (Date 31 10 2026) `` gives.
A day number with a fraction is rounded down to its day, so an event at noon is read as its day; a time of day placed in hours is not a date, and is not caught.

The two forms share a name, so the checker chooses between them by the type of the argument, and it will not guess.
A date written without brackets (`Date 31 10 2026` where `(Date 31 10 2026)` is meant) leaves the choice open, and so can a function of your own whose input is declared with no type (`GIVEN x`) when its body calls one of these overloaded functions on that input; the check then stops with an `ambiguous identifier` error.
Bracket the date, and give every input a type (`GIVEN x IS A DATE`).

**The day-number form is a stopgap.**
It is there so that a deadline counted from `THE JOIN` can use the library today.
A later ruling about how a trace counts time (called T1) may change what `THE JOIN` is, and the day-number forms stay only until then.
Prefer the date form wherever you have a date.

The day-number form refuses a day number below 365, which is 1 January 0001: a number that small is a count of days from some starting point, such as a trace that begins `AT 0`, not a date.
The date forms refuse the same thing: a date whose day number is below 365, which is every date before 1 January 0001, is refused with the same message, because such a date is nearly always a count of days wrapped in `Date`, such as `Date 5` on a trace that begins `AT 0`.

**A day number is not a spreadsheet's numbering, and nothing refuses a number from the wrong one.**
Excel numbers 30 October 2026 as 46325, and L4 as 740283: for every date from 1 March 1900, [excel-date](excel-date.md)'s numbers are 693,958 smaller than L4's.
A day-number form does not refuse a spreadsheet number, because 46325 is above 365 and looks like a day; it reads it as a day in the year 126, and every weekday comes out a day late (the Friday reads as a Saturday).
Add 693958 to a spreadsheet number first, or use dates (`Date 30 10 2026`) and the date forms, which a spreadsheet number cannot be handed to by mistake.
Whether the library should refuse every day number below 693,960 (the number of 1 January 1900), which would catch a spreadsheet number and would also refuse every genuine date before 1900, is undecided, and no such refusal is built.

## Three kinds of business-day clause

| The clause says                                  | What serves it                                                          |
| ------------------------------------------------ | ----------------------------------------------------------------------- |
| (1) the deadline moves to a business day         | `next business day on or after` in the `OF` anchor of `WITHIN`          |
| (2) the act must happen on a business day        | `is a business day` in a `PROVIDED` (or `NOT` of it, for a prohibition) |
| (3) a day is deemed, or counted in business days | `add business days`, `business days between`                            |

The examples below carry a day as a number, because a trace's clock is a number, so they call the day-number forms described above.

**(1) The deadline moves.** "Within five days; if the fifth day is not a business day, the next business day."
Roll the day and anchor on it:

```l4
PARTY Seller MUST notify d WITHIN 10
HENCE PARTY Buyer MUST pay WITHIN 0 OF (`next business day on or after` `weekdays only` (d PLUS 5))
```

Here the notice carries its own day, `d`.

**(2) The act must happen on a business day.** "Service shall be effected on a business day."
That is a condition on the act, so it is a [`PROVIDED`](../regulative/consequences.md#provided):

```l4
PARTY Landlord MUST serve d PROVIDED `is a business day` `weekdays only` d
WITHIN 10
```

A Saturday service does not count, and the next event is tried.
The act carries its day here too, and the condition is judged on the day it carries.
A `PROVIDED` can also read the time at which the act happened, the one after `AT` in a `#TRACE`: see [Counting from the act itself](#counting-from-the-act-itself-without-carrying-a-day).

**A condition on the act does not move the deadline.**
If the ten days end on a Saturday, the `PROVIDED` condition refuses the Saturday service and the deadline still passes that Saturday: a service on Monday is late.
If the clause means "on a business day, and the period runs to a business day", write both, so the last day of the window is a day on which the act can be done:

```l4
GIVEN start IS A NUMBER
GIVETH A DEONTIC Party Action
`serve within ten days` start MEANS
    PARTY Landlord MUST serve d PROVIDED `is a business day` `weekdays only` d
    WITHIN 0 OF (`next business day on or after` `weekdays only` (start PLUS 10))
```

A prohibition works the same way: ``SHANT deliver d PROVIDED NOT (`is a business day` `weekdays only` d)`` forbids delivery only on a day that is not a business day.

**(3) A day is deemed, or counted in business days.** "Deemed received on the business day after sending; reply within three business days of receipt":

```l4
PARTY Tenant MUST `send notice` d WITHIN 30
HENCE PARTY Landlord MUST reply
      WITHIN 0 OF (`add business days` `weekdays only` 3 (`add business days` `weekdays only` 1 d))
```

### Counting from the act itself, without carrying a day

Where the anchor words are [values](../regulative/consequences.md#the-anchor-words-as-values), the notice need not carry its day: `THE JOIN` is the time it was given.
`THE JOIN` is a day number, so this is the day-number form again.
The anchor words became values when pull request 743 merged on 25 October 2026, so an `l4` built after that accepts the block below.
A complete rule with it is in [calendar-example.l4](calendar-example.l4), which `doc/test-docs.sh` type-checks and runs.

```l4
PARTY Seller MUST notice WITHIN 10
HENCE PARTY Buyer MUST pay WITHIN 0 OF (`next business day on or after` `weekdays only` (THE JOIN PLUS 5))
```

Here `notice` is an action that carries no day of its own.

An `l4` built before that merge does not accept it: the spec for this library records a parse error at the bracket that opens `(THE JOIN PLUS 5)`, measured on a build of 28 September 2026.
With such a build, carry the day in the notice, as in the first example.

**`THE JOIN` inside the next obligation's `PROVIDED` is the previous act.**
``HENCE PARTY Buyer MUST pay PROVIDED `is a business day` `weekdays only` THE JOIN`` reads as "the payment must be made on a business day", and what it tests is the day of the notice.
A notice on Friday and a payment on Saturday passes it.
The payment's own day is [`THE TIME OF THE ACTION`](../regulative/consequences.md#the-time-of-the-action), which can be read only inside a `PROVIDED`: ``PROVIDED `is a business day` `weekdays only` (THE TIME OF THE ACTION)``.
It is a day number too, so the `#TRACE` has to give dates or their day numbers.
With that condition the payment on Saturday does not count, and one on the Monday after it does.

## Limits

These are the places where the library, or the way it is used, can give a wrong answer without saying so.

- **An act refused by a business-day `PROVIDED` condition can leave no trace in `l4 run`.** It is passed over like any act whose `PROVIDED` is false. If the `#TRACE` ends `FULFILLED` all the same, `l4 run` says so in a note, `HISTORY EVENTS PASSED OVER`. If it ends in a breach, or the duty is still open, there is no note, and a party who acted on a holiday and believes it counted sees no message. [`l4 lts --steps`](../regulative/lts-list.md) lists it in every case: _the act matched but its condition did not hold; passed over_.
- **The day an act carries is not checked against the time the act is placed at (the number after `AT`).** `PARTY Landlord DOES serve <Monday> AT <Saturday>` is judged on the Monday it carries, and counts.
- **A holiday list that runs out answers silently.** A calendar says `TRUE` or `FALSE` for every day, so a list for 2026 calls every weekday of 2027 a business day. A holiday module should say which years it covers, as `feiertage.l4` does.
- **A day number is just a number.** The day-number forms refuse a number below 365, which is what a `#TRACE` that starts `AT 0` produces: a count of days, not a date. They cannot tell a date from a count of days since the contract began, if that count happens to be large, and they cannot tell L4's day numbers from a spreadsheet's (see [above](#day-numbers-for-now-for-the-join)): a spreadsheet's 46325, the Friday 30 October 2026, passes the test and is read as a Saturday.
- **A date before 1 January 0001 is refused too.** The date forms refuse a date whose day number is below 365, as the day-number forms refuse a number below 365, because a date that early is nearly always a count of days wrapped in `Date`; a genuine date in year 0 or before cannot be used with this library.
- **The weekend is Saturday and Sunday** in `weekdays only` and `weekdays except`. A Friday and Saturday weekend needs a calendar of your own.
- **Times of day are not covered.** A fractional day number is rounded down to its day, so "by 5 p.m. on the business day" cannot be written with this library.
- **A calendar that has no business days is refused** after 366 days in a row with none, rather than searched for ever.
- **Very large counts run out of room.** `add business days` with a count above about 50,000 (some 190 years of business days) and `business days between` over a span longer than about 200,000 days (some 550 years) stop with `Stack overflow: Recursion depth of 1000000 exceeded`, rather than giving a wrong answer. Measured on 2 December 2026, on the library as it now is, with an `l4` built that day (`l4 --version` prints `dev`): 50,000 and 200,000 work; 70,000 and 500,000 do not. The exact point depends on the build.
- **Exports.** A rolled deadline is an anchored `WITHIN`. The BPMN export draws it as a conditional event with a warning, not a timer, and the MLIR/WASM export refuses it: see [what the exports do with an anchor](../regulative/consequences.md#what-the-exports-do-with-an-anchor).
