# daydate

Dates for deadlines and time-based rules: building dates, adding days, months and years, weekdays, ISO weeks and leap years. Import it with `IMPORT daydate`. Weeks start on Monday, following ISO 8601.

Most functions take either a `DATE` or a day number (the date's serial number, as given by `Day`), so `` `Weekday of` (Date 1 1 2024) `` and `` `Weekday of` 739250 `` give the same answer.

**Example:** [daydate-example.l4](daydate-example.l4)

## Constants

| Constant                                      | Value                                              |
| --------------------------------------------- | -------------------------------------------------- |
| `Monday` to `Saturday` (also `Mon` to `Sat`)  | 1 to 6                                             |
| `Sunday` (also `Sun`)                         | 0                                                  |
| `January` to `December` (also `Jan` to `Dec`) | 1 to 12                                            |
| `Days in a week`                              | 7                                                  |
| `Months in a year`                            | 12                                                 |
| `Days in a year`                              | 365.2425, the average over the 400-year leap cycle |
| `Days in a month`                             | 30.436875, the average month                       |

The month names also build dates: `January 15 2024` is 15 January 2024.

## Building a date

| Function                               | Gives      | What it does                                                                 |
| -------------------------------------- | ---------- | ---------------------------------------------------------------------------- |
| `Date` day month year                  | DATE       | The date from its parts: `Date 25 12 2024`                                   |
| `YMD` year month day                   | DATE       | The date from its parts, year first: `YMD 2024 12 25`                        |
| `Date` days                            | DATE       | The date with this day number                                                |
| `Date` text                            | MAYBE DATE | Reads a date such as `"2025-06-15"`, or a date with a time (explained below) |
| `Date` datetime                        | DATE       | The date on the clock of the DATETIME's own time zone                        |
| `Week` week year                       | DATE       | The Monday of that ISO week                                                  |
| `Month` month year                     | DATE       | The first day of that month                                                  |
| `Year` year                            | DATE       | 1 January of that year                                                       |
| `Month` date, `Week` date, `Year` date | DATE       | The first day of the month, ISO week or year that contains `date`            |
| `January` day year, ...                | DATE       | The date in that month: `March 1 2025`                                       |

When the day is past the end of the month, or the month is past 12, `Date day month year` rolls forward: `Date 29 2 2025` is 1 March 2025, and `Date 7 28 2026` is 7 April 2028.
A day below 1 rolls back into the month before: `Date 0 3 2025` is 28 February 2025.
A month below 1 rolls back into the year before, as a month past 12 rolls on into the year after.
Month 0 is December of the year before, month -1 is November of the year before, and month -11 is January of the year before.
So `Date 10 0 2026` is 10 December 2025, and `Date 10 (2 MINUS 3) 2026`, three months before February, is 10 November 2025.
A month with a fraction is rounded down first, so a month of 0.5 is month 0, which is December of the year before.
A build released before the change that made a month below 1 roll back (issue 1625) reads a month below 1 as January of the same year: there `Date 10 0 2026` is 10 January 2026.
To tell which kind of build you have, run `#EVAL Date 10 0 2026`: it gives 10 December 2025 on a build with this change and 10 January 2026 on one without.
A rule that must give the same date on old and new builds uses `` `add months` `` and not `Date` with a month that can fall below 1.
`` `add months` `` keeps the day inside the month it lands in, where `Date` rolls it into the next month: from 31 May 2026, three months back is 28 February 2026 by `` `add months` `` and 3 March 2026 by `Date`.
`YMD` refuses a month that does not exist, so it suits a date written out, not one counted from another.
`Days to date` is another name for `Date`.

`Date` text reads what [`DATEVALUE`](../builtins/README.md) reads, and otherwise what [`TODATETIME`](datetime.md#the-text-a-datetime-is-read-from) reads; any other text gives `NOTHING`.
Of a date with a time it gives the day on the document's clock, or on that of the zone that the text names: in a document with `TIMEZONE IS "Asia/Singapore"`, `Date "2026-01-31T20:00:00Z"` is 1 February 2026, because 20:00 UTC is 04:00 the next day in Singapore.
Two kinds of text give a day that the writer may not have meant, with no message.
`Date "01/02/2026"` is 2 January, the month first, although `TODATE` and a date read from JSON give 1 February; and a year of two digits is a year of the first century, so `Date "31/01/26"` is 26 January of the year 31.
A date with the year first, in four digits, such as `"2026-02-01"`, is read as the same day everywhere.

`YMD year month day` takes the year first, the month second and the day third, as ISO 8601 writes a date.
`YMD` gives the date when that day exists in that month and year: `YMD 2024 2 29` is 29 February 2024, the same date as `Date 29 2 2024`.
A year that is a whole number is not otherwise checked: `YMD 0 1 1` is 1 January of year 0.
When the month or the day does not exist, or the year is not a whole number, it refuses to answer, with a reason that says which part is wrong ([REFUSE](../control-flow/REFUSE.md)).
`#EVAL YMD 2026 28 7`, where the day and the month have changed places, prints:

```text
The model refuses to answer:
  YMD: the month is not a whole number from 1 to 12
```

and `#EVAL YMD 2023 2 29`, a day that 2023 does not have, prints:

```text
The model refuses to answer:
  YMD: that month has no such day in that year
```

and `#EVAL YMD 2026.5 7 1`, a year that is not a whole number, prints:

```text
The model refuses to answer:
  YMD: the year is not a whole number
```

(`Date 1 7 2026.5` stops with an error, "DATE_FROM_DMY expects integer year, but got: 2026.5", where `YMD` refuses.)
`YMD` checks the month first, then the year, then the day, and gives the reason of the first that is wrong.
A wrong month gives the month's reason, even when the year or the day is wrong too, and a wrong year gives the year's reason, even when the day is wrong too.
`Year month day` is another name for `YMD`.

What to know before using `YMD`:

- A rule that calls `YMD` has no query plan, even when the date exists, as in `YMD 2026 7 28`.
  So a questionnaire built on the rule cannot ask for only the inputs it still needs; the same rule written with `Date` has a query plan ([REFUSE: the query plan](../control-flow/REFUSE.md#the-query-plan-declines-a-rule-that-may-refuse)).
- The WASM backend (`jl4-mlir`) does not evaluate an `@export` that calls `YMD`, with the reason "REFUSE is not supported by the WASM backend"; evaluate it with jl4-service ([REFUSE: limits](../control-flow/REFUSE.md#limits-as-they-stand-today)).
- `YMD` and `Year month day` are names in every file that imports `daydate`, or a library that imports it, such as `datetime`.
  A file that also defines its own `YMD` or `Year month day` that takes three numbers and gives a date fails to check at each place it uses that name, with "There are multiple definitions for the identifier".

[`l4 prove`](../../concepts/reviewing/proving-assertions.md#dates) reads `Date day month year`, `YMD`, a date plus or minus some days and the days between two dates for every date.
It reads `Date` for every month, which `l4 run` does not: `l4 run` evaluates `Date` by a rule that calls itself once for each month, and stops at a recursion depth of about a million (`Date 1 1000000 2020` gives `Stack overflow: Recursion depth of 1000000 exceeded`), which `l4 prove` does not count as a counterexample.
`Date` goes through a rule that calls itself, `` `Months since year start to days` ``, which `l4 prove` does not follow, so it reads `Date` in closed form only when `Date` and every definition it reaches are five definitions of this library (the number versions: `Date` of a day, a month and a year; `` `Months since year start to days` `` and `` `Days in month` ``, each of a month and a year; `` `is leap year` `` of a year; and `` `Months in a year` ``), and not by the name of the module.
Two things are compared: the printed text of each definition, with a natural-language annotation in square brackets (one with no `[`, backtick, double quote or backslash in it) and the white space between words left out, a name between backticks and a string compared exactly; and what every name in it stands for, which must be a name the definition defines itself, one of the five, or one of a short fixed list of built-in names that the five use, written as it is declared.
The second matters because two names can print alike, and a section `GIVEN` or an `ASSUME` is in no printed text: a name that stands for one of those, for a field of a record, or for any other built-in name is not accepted, whatever the text reads.
If all five pass both, `Date` is read in closed form.
If one does not, `Date` is not read as the library's but as it is written, like any rule: where it still reaches `` `Months since year start to days` `` that is refused, by name, as a rule that calls itself, and where it does not (a `Date` that is `DATE_FROM_DMY day month year`, or one of your own with no `daydate`) it is read as written.

## Reading a date

| Function                                     | Gives   | What it does                                                                     |
| -------------------------------------------- | ------- | -------------------------------------------------------------------------------- |
| `Day` date                                   | NUMBER  | The date's day number; `Date to days` is another name                            |
| `Weekday of` date                            | NUMBER  | 1 for Monday to 6 for Saturday, 0 for Sunday                                     |
| `Week of the year` date                      | NUMBER  | The ISO week number                                                              |
| `Month of the year` date                     | NUMBER  | 1 to 12                                                                          |
| `Name of month` date                         | STRING  | `"February"`                                                                     |
| `Name of weekday` date                       | STRING  | `"Monday"`                                                                       |
| `is weekend` date                            | BOOLEAN | Saturday or Sunday                                                               |
| `is weekday` date                            | BOOLEAN | Monday to Friday                                                                 |
| `is leap year` year (or date)                | BOOLEAN | 366 days in the year                                                             |
| `Days in month` month year (or date)         | NUMBER  | 28 to 31                                                                         |
| `Days in year` year (or date)                | NUMBER  | 365 or 366                                                                       |
| `Weeks in year` year (or date)               | NUMBER  | 52 or 53 ISO weeks                                                               |
| `Weekday of 1st day of month` month year     | NUMBER  | The weekday of the 1st of the month                                              |
| `Weekday of 1st day of year` year            | NUMBER  | The weekday of 1 January                                                         |
| `Months since year start to days` month year | NUMBER  | The days from 1 January to the first of that month; negative for a month below 1 |
| `Years to days` year                         | NUMBER  | The day number of 1 January of that year                                         |

To read the day, month or year of a date as a number, use the built-ins `DATE_DAY`, `DATE_MONTH` and `DATE_YEAR`, or [date-compat](#date-compat).

## Moving a date

| Function                  | Gives | What it does                                                                                 |
| ------------------------- | ----- | -------------------------------------------------------------------------------------------- |
| date `PLUS` n, date `+` n | DATE  | `n` days later                                                                               |
| date `MINUS` n            | DATE  | `n` days earlier                                                                             |
| `add months` date months  | DATE  | The same day, whole months later (or earlier for a negative number)                          |
| `add years` date years    | DATE  | The same day, whole years later (or earlier)                                                 |
| `the day after` date      | DATE  | The next day                                                                                 |
| `the day before` date     | DATE  | The previous day                                                                             |
| `the week after` date     | DATE  | The Monday of the following week                                                             |
| `the week before` date    | DATE  | The Monday of the previous week                                                              |
| `the month after` date    | DATE  | The 1st of the following month                                                               |
| `the month before` date   | DATE  | The 1st of the previous month                                                                |
| `the year after` date     | DATE  | 1 January of the following year                                                              |
| `the year before` date    | DATE  | 1 January of the previous year                                                               |
| `on day` n date           | DATE  | The `n`th day counting `date` as day 1: `` `on day` 15 (Month 2 2024) `` is 15 February 2024 |

`add months` and `add years` round a fractional number down. When the day does not exist in the month they land in, they use that month's last day, as Excel's `EDATE` does: 31 January plus one month is 29 February in 2024 and 28 February in 2023, and 29 February 2024 plus one year is 28 February 2025. Use `add years` for an anniversary, since `Date 29 2 2025` rolls forward to 1 March.

## Comparing dates

- `=`, `<`, `<=`, `>`, `>=` and their word forms (`EQUALS`, `LESS THAN`, `AT MOST`, `GREATER THAN`, `AT LEAST`) compare two dates.
- date1 `MINUS` date2 is the number of days between them.
- d1 `` `is before` `` d2 and d1 `` `is after` `` d2 read as sentences. Put each date in parentheses: ``(Date 10 1 2024) `is before` (Date 11 1 2024)``.
- `` `the earlier of` `` d1 d2 and `` `the later of` `` d1 d2 pick one of two dates.

## date-compat

`date-compat` is a separate library for files written before `DATE` became a built-in type. Import it with ``IMPORT `date-compat` `` (the backticks are needed because of the hyphen). `IMPORT daydate` (and so `IMPORT datetime`) also gives you its functions.

| Function                        | Gives  | What it does                                                  |
| ------------------------------- | ------ | ------------------------------------------------------------- |
| `DATE` day month year           | DATE   | The older spelling of `Date day month year`: `DATE 15 3 1990` |
| `DATE` days                     | DATE   | The date with this day number                                 |
| `Day of` date (or `day of`)     | NUMBER | The day of the month, like `DATE_DAY`                         |
| `Month of` date (or `month of`) | NUMBER | The month, like `DATE_MONTH`                                  |
| `Year of` date (or `year of`)   | NUMBER | The year, like `DATE_YEAR`                                    |

New files should use `Date` or `YMD` from `daydate`, and `DATE_DAY`, `DATE_MONTH` and `DATE_YEAR`.
