# Coercions

These built-in functions convert values from one type to another. They need no `IMPORT`.
Functions that parse text return a `MAYBE`: `JUST` the value, or `NOTHING` when the text cannot be read.

## Functions

### TOSTRING

Converts a value to its string representation.

**Signature:** `NUMBER | BOOLEAN | DATE | TIME | DATETIME | STRING → STRING`

**Behavior:**

- Numbers render with canonical decimal text (no trailing zeros)
- Booleans render as `TRUE` or `FALSE`
- Dates render as `YYYY-MM-DD`
- Times render as `HH:MM:SS`
- DateTimes render as ISO-8601 with an offset (e.g., `2024-06-15T02:30:00+0000`)
- Strings pass through unchanged

**Example:**

[coercion-example.l4](coercion-example.l4)

---

### TONUMBER

Parses a string to a number.

**Signature:** `STRING → MAYBE NUMBER`

**Behavior:**

- Accepts trimmed ASCII numeric literals
- Supports optional sign (`+` or `-`)
- Supports decimal point
- Supports scientific notation (e.g., `1.2E3`)
- Returns `NOTHING` on parse failure
- Returns `NOTHING` for a number with a power of ten above 1024 or below -1024.
  The power is the number after `e`, less one for each digit after the decimal point, so `"1e1025"` is refused and `"1.0e1025"` is not.
  Nought is taken, unless its power has more than nine digits

**Accepted formats:**

- `"42"` → `JUST 42`
- `"-12.50"` → `JUST -12.5`
- `"  3.14  "` → `JUST 3.14` (whitespace trimmed)
- `"1.2E3"` → `JUST 1200`
- `"1E5000"` → `NOTHING`
- `"oops"` → `NOTHING`

---

### TODATE

Parses a string to a date.

**Signature:** `STRING → MAYBE DATE`

**Accepted formats:**

- `YYYY-MM-DD` (ISO 8601): `"2024-02-29"`
- `YYYY/MM/DD`: `"2024/02/29"`
- `DD-MMM-YYYY`: `"29-Feb-2024"`
- `DD/MM/YYYY`: `"29/02/2024"`
- `MMM DD, YYYY`: `"Feb 29, 2024"`

**Behavior:**

- Month names are case-insensitive
- Rejects dates outside `0001-01-01` to `9999-12-31`
- Returns `NOTHING` for invalid dates (e.g., `"31/02/2024"`)

---

### TOTIME

Parses a string to a time.

**Signature:** `STRING → MAYBE TIME`

**Accepted formats (24-hour clock only):**

- `HH:MM:SS`: `"14:30:00"`, also with fractions of a second: `"14:30:00.5"`
- `HH:MM`: `"14:30"`

**Behavior:**

- A second 60 is the second after it: `TOTIME "12:30:60"` is 12:31:00, and `TOTIME "23:59:60"` is one whole day, as `TIME_FROM_SERIAL 1` is (decided by Claude 2027-01-02, pending Meng's review)
- Returns `NOTHING` for anything else, including 12-hour times such as `"2:30 PM"`

---

### TODATETIME

Parses a string to a datetime.

**Signature:** `STRING → MAYBE DATETIME`

**Accepted formats:**

- ISO-8601 with an offset: `"2024-06-15T10:30:00+08:00"`
- ISO-8601 with Z (UTC): `"2024-06-15T10:30:00Z"`
- A space in place of the `T`: `"2024-06-15 10:30:00Z"`
- A space in place of the `T` and a space and `UTC` or `GMT` after the time (`UTC` is the text `jl4-service` answered a DATETIME with until it wrote RFC 3339): `"2024-06-15 10:30:00 UTC"`
- No zone and no offset: `"2024-06-15T10:30:00"`, a clock time in the document's `TIMEZONE IS` zone (UTC when the document has none)
- A space and an IANA zone name after a time with seconds: `"2024-06-15 10:30:00 Asia/Tokyo"`, that local time in that zone; a name with no `/` in it, such as `EST`, is refused, as an abbreviation is
- An IANA zone name in brackets, after an offset or after the time: `"2024-06-15T10:30:00+08:00[Asia/Singapore]"`; after the time with no offset, a name with no `/` in it is refused

**Behavior:**

- Returns `NOTHING` for invalid datetime strings, for a clock time its zone skips or has twice or has after 2037 in a zone that still changes its clocks, and for a time with no zone in a document whose `TIMEZONE IS` zone the program does not list
- The instant is the one the text names, and the zone is the one the text names by name, or else the document's: in a document with no `TIMEZONE IS` line, `"2024-06-15T10:30:00+08:00"` is the instant `2024-06-15T02:30:00+0000`, and `TOSTRING` writes it so
- [The text a DATETIME is read from](../libraries/datetime.md#the-text-a-datetime-is-read-from) says each form, and what is refused

---

### TRUNC

Truncates a number toward zero.

**Signature:** `NUMBER, NUMBER → NUMBER`

**Parameters:**

- `value` - The number to truncate
- `digits` - Number of decimal places to keep (rounded to nearest integer)

**Behavior:**

- Non-negative `digits` truncate fractional places
- Negative `digits` truncate to the left of the decimal point
- Truncates toward zero (not floor/ceiling)
- `digits` goes from -1024 to 1024; past that, the evaluation stops with an error

**Examples:**

- `TRUNC 12.987 0` → `12`
- `TRUNC 12.987 2` → `12.98`
- `TRUNC 123.45 (-1)` → `120`
- `TRUNC (-12.987) 1` → `-12.9`

---

### AS STRING

Inline syntax for type conversion, equivalent to `TOSTRING`.

**Syntax:** `value AS STRING`

**Examples:**

- `42 AS STRING` → `"42"`
- `TRUE AS STRING` → `"TRUE"`
- `(Date 1 1 2024) AS STRING` → `"2024-01-01"` (`Date` comes from [daydate](../libraries/daydate.md))

---

## Locale independence

All coercion functions give the same result on every system: they do not depend on the locale.

---

## Related pages

- [Types](README.md)
- [Built-in functions](../builtins/README.md)
- [daydate](../libraries/daydate.md), [time](../libraries/time.md), [datetime](../libraries/datetime.md): more on dates and times
