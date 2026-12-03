# datetime

Absolute points in time: a date, a time of day and a time zone together, for deadlines that fall at a particular moment and for comparisons across time zones. Import it with `IMPORT datetime`; that also gives you [daydate](daydate.md) (for `Date`) and `date-compat`. Import `time` as well if you build `TIME` values with `Time`.

A DATETIME is stored as a moment in UTC together with its IANA time zone name. The functions that read it give local values in that time zone.

**Example:** [datetime-example.l4](datetime-example.l4)

## The document time zone

The forms of `Datetime` without a time zone use the document's time zone, so the file needs a `TIMEZONE IS` line. The [timezone](timezone.md) library has constants for common zones:

```l4
IMPORT datetime
IMPORT timezone

TIMEZONE IS SGT
```

## Building a DATETIME

Every form below also takes a time zone as a last input, an IANA name such as `"Europe/Paris"`, to use instead of the document's.

| Function                | Gives          | What it does                                         |
| ----------------------- | -------------- | ---------------------------------------------------- |
| `Datetime` date time    | DATETIME       | A DATE and a TIME                                    |
| `Datetime` date h m s   | DATETIME       | A DATE and the hour, minute and second               |
| `Datetime` date         | DATETIME       | Midnight at the start of the date                    |
| `Datetime` d m y h mn s | DATETIME       | Day, month, year, hour, minute and second            |
| `Datetime` d m y h mn   | DATETIME       | Seconds are 0                                        |
| `Datetime` d m y h      | DATETIME       | Minutes and seconds are 0                            |
| `Datetime` d m y        | DATETIME       | Midnight on that day                                 |
| `Datetime` m y          | DATETIME       | Midnight on the 1st of the month                     |
| `Datetime` y            | DATETIME       | Midnight on 1 January                                |
| `Datetime` text         | MAYBE DATETIME | Reads ISO 8601 text such as `"2024-06-15T10:30:00Z"` |
| `Datetime` text tz      | MAYBE DATETIME | The same, shown in the time zone `tz`                |

The number forms take the day before the month, as in `Datetime 15 6 2024 10 30 0`.

## The text a DATETIME is read from

`Datetime` text, `TODATETIME` and a DATETIME in JSON input all read the same text: a date, then `T` or a space, then the time, then the zone.
The zone is one of these:

- `Z`, as in `"2026-01-31T10:30:00Z"`.
- An offset from UTC, `+0800` or `+08:00`, or `-0500`.
- The word `UTC` or `GMT` straight after the time, as in `"2026-01-31T10:30:00UTC"`.

Any other letters after the time are refused.
`"2026-01-31T10:30:00CST"` gives NOTHING from `Datetime`, and a DATETIME in JSON input is refused with a message that says to write Z or an offset such as `+08:00`.
A time zone abbreviation does not fix an instant: `CST` is US Central Standard Time to one reader and China Standard Time to another.
An offset does fix the instant, but it is not a rule about local time.
"11pm local" is a different offset in summer than in winter wherever daylight saving applies, and Arizona keeps one offset all year.
A rule about local time needs an IANA zone name such as `"America/Phoenix"`, which the document's `TIMEZONE IS` line and the last input of `Datetime` both take, and which the text can carry itself, as the next section shows.

### A zone name in brackets

After a `Z` or an offset, the text may name the zone in square brackets, as in `"2026-07-01T23:00:00-05:00[America/Chicago]"`.
This is RFC 9557, the extension of RFC 3339 made for this purpose.

- The offset before the bracket fixes the instant, as always.
- The name becomes the zone of the DATETIME, so `Timezone of` gives `"America/Chicago"`, and `Time of` and `the hour of` give local time by that zone's rules.
  `"2026-07-01T23:00:00-05:00[America/Chicago]"` and `"2026-01-01T23:00:00-06:00[America/Chicago]"` are both 23:00 local, one in summer and one in winter.
  Without the name, `"2026-07-01T23:00:00-05:00"` is the instant 04:00 UTC on 2 July, and its zone is the document's `TIMEZONE IS` zone, or UTC when the document has none, so `the hour of` gives 4 in a document with no `TIMEZONE IS` line.
- A `Z` before the name fixes the instant and leaves the zone to the name: `"2026-07-01T04:00:00Z[America/Chicago]"` is 23:00 local.
- On the night the clocks go back, a local time such as 01:30 occurs twice, and the offset says which one is meant: `-05:00` is the first, `-06:00` the second.
- A `!` straight after the opening bracket, `[!America/Chicago]`, is read as the name without it.

These are refused, with NOTHING from `Datetime` and `TODATETIME` and a message from JSON input:

- An offset that is not the zone's offset at that time, as in `"2026-07-01T23:00:00-06:00[America/Chicago]"`. The message gives the offset the zone has then.
- A name the time zone database does not list, or lists spelt another way: `[Nowhere/Land]`, `[asia/singapore]`, `[]`. A name is looked up in the database only, so a path such as `[../../etc/hosts]` is just an unknown name.
- A name with no offset, as in `"2026-07-01T23:00:00[Asia/Singapore]"`. On the night the clocks go back such a time occurs twice, and on the night they go forward not at all, so the text does not fix an instant.
- An offset inside the brackets, such as `[+08:00]`, and anything after the first bracket, such as RFC 9557's `[u-ca=gregory]` tag.

The name is read and not written back.
`JSONENCODE` writes a DATETIME in UTC, so `"2026-07-01T23:00:00+08:00[Asia/Singapore]"` comes out as `"2026-07-01T15:00:00Z"`: the instant survives and the name does not.
`TOSTRING` writes the local time with its offset, `2026-07-01T23:00:00+0800`, and no name.
A rule that needs the zone has to take it from the DATETIME while it is still in the document, with `Timezone of`.

## Reading a DATETIME

| Function                                                        | Gives   | What it does                                                |
| --------------------------------------------------------------- | ------- | ----------------------------------------------------------- |
| `Date of` dt                                                    | DATE    | The local date                                              |
| `Time of` dt                                                    | TIME    | The local time of day                                       |
| `Timezone of` dt                                                | STRING  | The IANA time zone name                                     |
| `the hour of` dt                                                | NUMBER  | Local hour, 0 to 23                                         |
| `the minute of` dt                                              | NUMBER  | Local minute                                                |
| `the second of` dt                                              | NUMBER  | Local second                                                |
| `the day of` dt                                                 | NUMBER  | Local day of the month                                      |
| `the month of` dt                                               | NUMBER  | Local month                                                 |
| `the year of` dt                                                | NUMBER  | Local year                                                  |
| dt `` `Datetime to serial` ``                                   | NUMBER  | A serial number counted in UTC                              |
| dt `` `is morning` ``, `` `is afternoon` ``, `` `is evening` `` | BOOLEAN | Before 12:00; 12:00 to 17:59; 18:00 or later, in local time |
| dt `` `is before noon` ``, `` `is after noon` ``                | BOOLEAN | Before 12:00; 12:00 or later                                |

## Moving a DATETIME

| Function           | Gives    | What it does                                  |
| ------------------ | -------- | --------------------------------------------- |
| `at midnight` dt   | DATETIME | The same date at 00:00, in the same time zone |
| `at noon` dt       | DATETIME | The same date at 12:00                        |
| dt `` `at` `` time | DATETIME | The same date at another time of day          |

## Comparing DATETIME values

Comparisons use the moment in UTC, so 09:00 in Singapore is before 09:00 in London on the same day.

- `=`, `<`, `<=`, `>`, `>=` and their word forms compare two DATETIME values.
- dt1 `` `is before` `` dt2 and dt1 `` `is after` `` dt2 read as sentences.
- `` `the earlier of` `` dt1 dt2 and `` `the later of` `` dt1 dt2 pick one of two values.
