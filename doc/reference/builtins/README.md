# Built-in functions

Built-in functions are part of the language, so they work in every file without an `IMPORT`. Functions that come from a library, such as `map`, `sum` or `Date`, are listed under [Standard libraries](../libraries/README.md).

Operators (`+`, `AND`, `EQUALS`, `UNLESS`, `FOLLOWED BY` and the rest) are described under [Operators](../operators/README.md). The conversions `TOSTRING`, `TONUMBER`, `TODATE`, `TOTIME`, `TODATETIME` and `AS STRING` are described under [Coercions](../types/coercions.md).

Every built-in is written as one word. Two used to have a space, and so had to be written in backquotes: `ISINTEGER` was `` `IS INTEGER` `` and `WAITUNTIL` was `` `WAIT UNTIL` ``.
The old spellings still work and mean the same thing, but each place one is written draws a warning that it has been renamed. Some versions of L4 no longer accept them, so write the new names.

## Numbers

| Function            | Inputs         | Gives   | What it does                                                                                                                                                   |
| ------------------- | -------------- | ------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ISINTEGER`         | NUMBER         | BOOLEAN | TRUE if the number has no fractional part                                                                                                                      |
| `FLOOR`             | NUMBER         | NUMBER  | Rounds down to a whole number                                                                                                                                  |
| `CEILING`           | NUMBER         | NUMBER  | Rounds up to a whole number                                                                                                                                    |
| `ROUND`             | NUMBER         | NUMBER  | Rounds to the nearest whole number; a half goes to the even number, so 2.5 gives 2 and 3.5 gives 4                                                             |
| `TRUNC`             | NUMBER, NUMBER | NUMBER  | `TRUNC x n` cuts `x` toward zero to `n` decimal places: `TRUNC 12.987 2` is 12.98. A negative `n` cuts to tens, hundreds and so on: `TRUNC 123.45 (-1)` is 120 |
| `EXPONENT`          | NUMBER, NUMBER | NUMBER  | `EXPONENT base power`: `EXPONENT 2 10` is 1024. An error for 0 to a negative power, a negative base with a fractional power, or overflow                       |
| `SQRT`              | NUMBER         | NUMBER  | Square root; an error for a negative number                                                                                                                    |
| `LN`                | NUMBER         | NUMBER  | Natural logarithm; an error for 0 or less                                                                                                                      |
| `LOG10`             | NUMBER         | NUMBER  | Base-10 logarithm; an error for 0 or less                                                                                                                      |
| `SIN`, `COS`, `TAN` | NUMBER         | NUMBER  | Trigonometry, in radians                                                                                                                                       |
| `ASIN`, `ACOS`      | NUMBER         | NUMBER  | Inverse sine and cosine; an error outside -1 to 1                                                                                                              |
| `ATAN`              | NUMBER         | NUMBER  | Inverse tangent                                                                                                                                                |

The [math](../libraries/math.md) library has lowercase versions (`ln`, `sqrt`, `asin`, ...) that give `NOTHING` instead of an error.

These functions work in floating point, exact to about 15 digits, and stop with an error when the answer comes out infinite.
A number beyond about 10^308, or very close to 0, is treated as infinite or as 0, which can give a wrong answer.

## Text

Positions in a STRING count from 0.

| Function       | Inputs                 | Gives          | What it does                                                      |
| -------------- | ---------------------- | -------------- | ----------------------------------------------------------------- |
| `CONCAT`       | STRING, STRING, ...    | STRING         | Joins any number of strings: `CONCAT "Hello, ", name, "!"`        |
| `STRINGLENGTH` | STRING                 | NUMBER         | The number of characters                                          |
| `TOUPPER`      | STRING                 | STRING         | Upper case                                                        |
| `TOLOWER`      | STRING                 | STRING         | Lower case                                                        |
| `TRIM`         | STRING                 | STRING         | Without spaces at the start and end                               |
| `CONTAINS`     | STRING, STRING         | BOOLEAN        | `CONTAINS text part`: TRUE if `part` occurs in `text`             |
| `STARTSWITH`   | STRING, STRING         | BOOLEAN        | `STARTSWITH text start`                                           |
| `ENDSWITH`     | STRING, STRING         | BOOLEAN        | `ENDSWITH text end`                                               |
| `INDEXOF`      | STRING, STRING         | NUMBER         | `INDEXOF text part`: the position of the first `part`, or -1      |
| `SPLIT`        | STRING, STRING         | LIST OF STRING | `SPLIT text separator`: `SPLIT "a,b" ","` is `LIST "a", "b"`      |
| `CHARAT`       | STRING, NUMBER         | STRING         | `CHARAT text position`: one character                             |
| `SUBSTRING`    | STRING, NUMBER, NUMBER | STRING         | `SUBSTRING text start length`: `SUBSTRING "hello" 1 3` is `"ell"` |
| `REPLACE`      | STRING, STRING, STRING | STRING         | `REPLACE text old new`: every `old` replaced by `new`             |

`STARTSWITH` and `ENDSWITH` are written as one word. `SPLIT` and `REPLACE` need a text to look for: an empty one is an error.

## Dates

| Function           | Inputs                 | Gives              | What it does                                                   |
| ------------------ | ---------------------- | ------------------ | -------------------------------------------------------------- |
| `DATE_FROM_DMY`    | NUMBER, NUMBER, NUMBER | DATE               | The date from day, month and year                              |
| `DATE_FROM_SERIAL` | NUMBER                 | DATE               | The date with this serial number                               |
| `DATE_SERIAL`      | DATE                   | NUMBER             | The date's serial number (a count of days)                     |
| `DATE_DAY`         | DATE                   | NUMBER             | The day of the month                                           |
| `DATE_MONTH`       | DATE                   | NUMBER             | The month                                                      |
| `DATE_YEAR`        | DATE                   | NUMBER             | The year                                                       |
| `DATEVALUE`        | STRING                 | EITHER STRING DATE | Reads date text such as `"2024-02-01"`; `LEFT` holds the error |
| `TODAY`            | none                   | DATE               | Today's date in the document's time zone; needs `TIMEZONE IS`  |

The [daydate](../libraries/daydate.md) library builds on these with `Date`, weekdays, months and more.

## Times of day

| Function           | Inputs                 | Gives                | What it does                                                                     |
| ------------------ | ---------------------- | -------------------- | -------------------------------------------------------------------------------- |
| `TIME_FROM_HMS`    | NUMBER, NUMBER, NUMBER | TIME                 | The time from hour, minute and second                                            |
| `TIME_FROM_SERIAL` | NUMBER                 | TIME                 | The time from a fraction of a day (0.5 is noon)                                  |
| `TIME_SERIAL`      | TIME                   | NUMBER               | The time as a fraction of a day                                                  |
| `TIME_HOUR`        | TIME                   | NUMBER               | 0 to 23                                                                          |
| `TIME_MINUTE`      | TIME                   | NUMBER               | 0 to 59                                                                          |
| `TIME_SECOND`      | TIME                   | NUMBER               | 0 to 59                                                                          |
| `TIMEVALUE`        | STRING                 | EITHER STRING NUMBER | Reads time text such as `"12:00"` as a fraction of a day; `LEFT` holds the error |
| `CURRENTTIME`      | none                   | TIME                 | The current time in the document's time zone; needs `TIMEZONE IS`                |

`TIME_FROM_SERIAL` takes any number, so a TIME can be of a day or more, or below zero.
`TIME_HOUR`, `TIME_MINUTE` and `TIME_SECOND` give what a clock shows then, with the whole days taken off: `TIME_FROM_SERIAL 2`, which is two days, has the hour 0, the minute 0 and the second 0, and one second below zero has 23, 59 and 59 (decided by Claude 2027-01-02, pending Meng's review).
Two TIMEs are `EQUALS` when their serial numbers are, so two days is not `EQUALS` to midnight, though a clock shows the same.
Its text is not what a clock shows: that of a day or more has the whole days as seconds after 23:59, so `TOSTRING (TIME_FROM_SERIAL 2)` is `"23:59:86460"`, and that of one second below zero is `"-01:59:59"`.

## Date and time together

| Function             | Inputs             | Gives          | What it does                                                                        |
| -------------------- | ------------------ | -------------- | ----------------------------------------------------------------------------------- |
| `DATETIME_FROM_DTZ`  | DATE, TIME, STRING | DATETIME       | A DATETIME from a date, a time and an IANA time zone name                           |
| `DATETIME_IN_TZ`     | DATETIME, STRING   | DATETIME       | The same instant, on the clock of an IANA time zone name                            |
| `DATETIME_FROM_TEXT` | STRING             | DATETIME       | `TODATETIME`'s reading, stopping with the reason where `TODATETIME` gives `NOTHING` |
| `DATETIME_FROM_TEXT` | STRING, STRING     | MAYBE DATETIME | As `TODATETIME`, with this time zone in place of the document's                     |
| `DATETIME_DATE`      | DATETIME           | DATE           | The local date                                                                      |
| `DATETIME_TIME`      | DATETIME           | TIME           | The local time of day                                                               |
| `DATETIME_TZ`        | DATETIME           | STRING         | The IANA time zone name                                                             |
| `DATETIME_SERIAL`    | DATETIME           | NUMBER         | A serial number counted in UTC                                                      |
| `NOW`                | none               | DATETIME       | The current moment; in UTC when the file has no `TIMEZONE IS`                       |
| `TIMEZONE`           | none               | STRING         | The document's time zone name; needs `TIMEZONE IS`                                  |

`TIMEZONE IS` is a line of its own at the top level of a file that sets the document's time zone, such as `TIMEZONE IS "Asia/Singapore"`. The [timezone](../libraries/timezone.md) library has constants for common zones, and [datetime](../libraries/datetime.md) builds on these functions.

## Looking across days

These functions change the date at which an expression is evaluated. While a predicate is checked for a day, the valid time and the date the rules are in effect are both set to that day. Ranges include both ends.

**Example:** [temporal-example.l4](temporal-example.l4)

| Function         | Inputs                                    | Gives      | What it does                                                                                              |
| ---------------- | ----------------------------------------- | ---------- | --------------------------------------------------------------------------------------------------------- |
| `EVER BETWEEN`   | DATE, DATE, FUNCTION FROM DATE TO BOOLEAN | BOOLEAN    | TRUE if the predicate holds on any day from the start to the end; FALSE if the start is after the end     |
| `ALWAYS BETWEEN` | DATE, DATE, FUNCTION FROM DATE TO BOOLEAN | BOOLEAN    | TRUE if the predicate holds on every day from the start to the end; TRUE if the start is after the end    |
| `WHEN LAST`      | DATE, FUNCTION FROM DATE TO BOOLEAN       | MAYBE DATE | The latest day on or before the date on which the predicate holds, or `NOTHING`                           |
| `WHEN NEXT`      | DATE, FUNCTION FROM DATE TO BOOLEAN       | MAYBE DATE | The earliest day on or after the date on which the predicate holds (up to 31 December 9999), or `NOTHING` |
| `VALUE AT`       | DATE, FUNCTION FROM DATE TO a             | a          | The function evaluated at the date, with the valid time and rules date set to it                          |

The `EVAL ...` functions evaluate an expression in a different temporal setting and then restore the original one. The first input is a `DATE` (build one with `Date d m y` from the `daydate` library); the second is the expression.

| Function                        | Inputs  | Gives | What it does                                                                 |
| ------------------------------- | ------- | ----- | ---------------------------------------------------------------------------- |
| `EVAL AS OF SYSTEM TIME`        | DATE, a | a     | Evaluates as if the system (transaction) time were midnight UTC on that date |
| `EVAL UNDER VALID TIME`         | DATE, a | a     | Evaluates with the valid time (fact time) set to the given date              |
| `EVAL UNDER RULES EFFECTIVE AT` | DATE, a | a     | Evaluates under the version of the rules in effect on the given date         |
| `EVAL UNDER RULES ENCODED AT`   | DATE, a | a     | Evaluates under the rules as they were encoded (known) on the given date     |

**The pin is deep.**
The expression is evaluated to normal form while the altered setting is in force, that is the whole structure the evaluator would print, not just its outermost constructor, and the result is snapshotted out of the scope, so nothing re-derives it afterwards.
`VALUE AT` works the same way.
Three consequences are worth knowing:

- A **closure** returned from under a pin is not covered: applying it later reads the ambient setting. Apply it inside the pin instead. This holds for a closure stored in a record **field** too, where it is much less obvious: a pinned record can answer the pinned regime for its scalar fields and the ambient one for its function fields.
- A **regulative value** is not covered at all. Neither a `HENCE`/`LEST` followup nor the obligation's own `WITHIN` deadline is evaluated at pin time, so pinning a `PARTY … MUST …` and tracing it gives the ambient answer throughout. Pin the values a contract reads, not the contract.
- The pin is therefore **strict** in its argument's structure: a field nothing demands is still evaluated, so an error, or a computation that does not terminate, in a field the consumer never reads will now surface.

See `jl4/examples/ok/temporal-pin-deep.l4` and the ruling in `specs/todo/TEMPORAL-RULE-VERSION-DESIGN.md` §1.4.1.

## Regulative traces

| Function    | Inputs                                 | Gives       | What it does                                                                                        |
| ----------- | -------------------------------------- | ----------- | --------------------------------------------------------------------------------------------------- |
| `WAITUNTIL` | NUMBER (a DATE in a dated `#TRACE`)    | EVENT a b   | An event that matches no party and no action; in a `#TRACE` it moves time forward to the given time |
| `EVALTRACE` | DEONTIC a b, NUMBER, LIST OF EVENT a b | DEONTIC a b | The function behind `#TRACE`: what remains of a rule after the events, starting at the given time   |

In a `#TRACE` that starts at a date, a `WAITUNTIL` written in its events takes a `DATE` instead of a `NUMBER`; see [Traces on the calendar](../regulative/dated-traces.md).

See [EVENT](../regulative/EVENT.md) and [Regulative rules](../regulative/README.md).

## HTTP and JSON

| Function     | Inputs                 | Gives           | What it does                                                      |
| ------------ | ---------------------- | --------------- | ----------------------------------------------------------------- |
| `FETCH`      | STRING                 | STRING          | Sends an HTTPS GET request and gives the response body            |
| `POST`       | STRING, STRING, STRING | STRING          | Sends an HTTPS POST request: URL, headers, body                   |
| `ENV`        | STRING                 | MAYBE STRING    | The value of an environment variable, or `NOTHING`                |
| `JSONENCODE` | a                      | STRING          | Any value as JSON text                                            |
| `JSONDECODE` | STRING                 | EITHER STRING a | JSON text as a value of the expected type; `LEFT` holds the error |

Details, including the header format and how records are encoded, are under [HTTP and JSON](http-json.md).
