# datetime

Absolute points in time: a date, a time of day and a time zone together, for deadlines that fall at a particular moment and for comparisons across time zones. Import it with `IMPORT datetime`; that also gives you [daydate](daydate.md) (for `Date`) and `date-compat`. Import `time` as well if you build `TIME` values with `Time`.

A DATETIME is stored as a moment in UTC together with its IANA time zone name. The functions that read it give local values in that time zone.

**Example:** [datetime-example.l4](datetime-example.l4)

## The document time zone

The forms of `Datetime` without a time zone use the document's time zone, so the file needs a `TIMEZONE IS` line; only text is read without one, in UTC. The [timezone](timezone.md) library has constants for common zones:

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
| `Datetime` text tz      | MAYBE DATETIME | The same, with `tz` as the time zone                 |

The number forms take the day before the month, as in `Datetime 15 6 2024 10 30 0`.

In `Datetime` text tz, `tz` takes the place of the document's time zone.
Text may say its own time zone: `Datetime "2024-06-15T10:30:00" "Europe/Paris"` is 10:30 in Paris, and with a `Z` after the time it is 10:30 in UTC, shown as 12:30 in Paris.

## The text a DATETIME is read from

`Datetime` text, `TODATETIME` and `JSONDECODE` of a DATETIME all read the same text, and so does `l4 batch`: a date, then `T` or a space, then the time, then the zone, which may be left out.
The text fixes the instant, and the DATETIME gets a zone: the one the text names by name, and otherwise the document's `TIMEZONE IS` zone, or `Etc/UTC` when the document has none (the spelling `NOW` has always used).
[A request to a deployed function](#a-request-to-a-deployed-function), below, says how the service reads one.

`TODATETIME` gives NOTHING for text it does not read.
`DATETIME_FROM_TEXT` reads the same text and gives the DATETIME, and where the text is refused it stops the evaluation with the refusal's message, as `JSONDECODE` of a DATETIME does.
Use `TODATETIME` when the rule has an answer for text that does not read, and `DATETIME_FROM_TEXT` when it has none and the caller should be told why.
`jl4-service` converts a DATETIME input with it (decided by Claude 2026-12-05, pending Meng's review).
It is read when the rule uses the value, as any value is.
The WASM backend, `jl4-mlir`, reads the same text in the zone of the document, and refuses some forms the interpreter reads: a year that is not four digits (the year 0000 is read), more than six digits of fraction, `Factory` after an offset, in the eight zones below an offset the interpreter's data give, and, after 2037, a local time in a zone that still changes its clocks where the host's data say it does.
Its clocks come from the host's `Intl` and the interpreter's from the `tz` package, and on 2026-12-06 the two differ by an hour on some days in eight zones (`Africa/Casablanca`, `Africa/El_Aaiun` and six Canadian names): see its [README](../../../jl4-mlir/README.md#datetime-inputs-and-text).
Those eight zones are what was measured on Node 26.4.0 with tz 2026a; which zones differ depends on the host's tz release, and on that day the interpreter's data were IANA 2026c.

| The text ends in                                                                                  | The instant                            | The zone of the DATETIME       |
| ------------------------------------------------------------------------------------------------- | -------------------------------------- | ------------------------------ |
| `Z`, an offset (`+08:00`), `UTC` or `GMT` straight after the time, or a space and `UTC` or `GMT`  | the one the text names                 | the document's, else `Etc/UTC` |
| an offset or `Z`, then a zone name in brackets, as in `2026-07-01T23:00:00+08:00[Asia/Singapore]` | the one the text names                 | that name                      |
| a time with seconds, a space and an Area/City zone name, as in `2026-01-31 10:30:00 Asia/Tokyo`   | that local time in that zone           | that name                      |
| nothing, as in `2026-01-31T10:30:00`                                                              | that clock time in the document's zone | the document's, else `Etc/UTC` |
| an Area/City zone name in brackets and no offset, as in `2026-07-01T23:00:00[Asia/Singapore]`     | that local time in that zone           | that name                      |

The table holds for `Datetime` of a text and a zone too, with that zone in the place of the document's.
This is the rule of card Z1b (accepted by Meng, 2026-12-04, option B).
The forms it leaves to the builder are labelled below "decided by Claude 2026-12-05, pending Meng's review".
Where an earlier reader refused a form that another reader read, the form is read now, so no way of writing a DATETIME that was read before is refused, except an offset that no clock has (see below); a second 60 as a local time, which no local clock has (with no zone, or with a zone's name after a space, which the direct path read); a zone's name with no `/` in it after a space or in brackets with no offset, such as `EST` (see below); and, in a request to a deployed function, a time with no zone that the document's zone skips, has twice or has after 2037 in a zone that still changes its clocks, which the service's direct way read as UTC (decided by Claude 2026-12-05, pending Meng's review).

### Z, an offset, UTC and GMT

- `Z`, as in `"2026-01-31T10:30:00Z"`.
- An offset from UTC, `+0800` or `+08:00`, or `-0500`.
  An offset runs from `-12:00` to `+14:00`, and its minutes from 00 to 59: no clock has another.
  `+80:00`, `+14:01`, `-12:01` and `+08:75` are refused, as month 13 is: `TODATETIME` gives `NOTHING`, and `DATETIME_FROM_TEXT`, `JSONDECODE` and `l4 batch` refuse with a message that gives the range; they were read before, and moved the day or the hour without a word (decided by Claude 2026-12-30, pending Meng's review).
  `-00:00`, which RFC 3339 writes for an offset not known, is read as `+00:00`.
- The word `UTC` or `GMT` straight after the time, as in `"2026-01-31T10:30:00UTC"`.
- A space and then `UTC` or `GMT`, as in `"2026-01-31 10:30:00 UTC"` (a space and `GMT` is read the same way: the instant the text names, in the document's zone), the text `jl4-service` answered a DATETIME with until it wrote RFC 3339 (`"2026-01-31T10:30:00Z"`), with a fraction of a second after the seconds when there is one (`"2026-01-31 10:30:00.5 UTC"`).
  It is read as the same instant as `"2026-01-31T10:30:00Z"`, with a `T` or a space before the time.
- The seconds may be left out before `Z`, `UTC` or a space and `UTC` or `GMT`, as in `"2026-01-31 10:30Z"`.

A second 60, which a text writes for a leap second, is the second after it: `"2016-12-31T23:59:60Z"` is midnight, the same instant as `"2017-01-01T00:00:00Z"`, and the two are `EQUALS` (decided by Claude 2027-01-02, pending Meng's review).
This holds with `Z`, an offset, `UTC` and `GMT`; a local time with a second 60 is refused (see the next section).

The instant is the one the text names, and the zone is the document's.
So in a document with `TIMEZONE IS "Asia/Singapore"`, `"2026-01-31T10:30:00Z"` is 10:30 UTC, and `the hour of` gives 18; `"2026-01-31T10:30:00+08:00"` is 02:30 UTC, and `the hour of` gives 10.
In a document with no `TIMEZONE IS` line the zone is `Etc/UTC`, and they give 10 and 2.

Any other letters after the time are refused, and so is a zone's name with no `/` in it, other than `UTC` and `GMT`: `"2026-01-31 10:30:00 EST"`, `"2026-07-01 10:30:00 CET"` and `"2026-01-31 10:30:00 Japan"` are not read, because a name with no `/` in it is refused as an abbreviation is (decided by Claude 2026-12-05, pending Meng's review; the rule of 2026-11-23 that letters after the time other than `Z`, `UTC` and `GMT` are an abbreviation, which `CST` is refused under).
`EST` is -05:00 all year, and `CET` follows summer time (+02:00 in July), which a writer of either rarely means.
The message says to write `Z` or an offset, or an offset and an `Area/City` name in brackets.
`"2026-01-31T10:30:00CST"` gives NOTHING from `Datetime`, and `JSONDECODE` of a DATETIME is refused with a message that says to write Z or an offset such as `+08:00`.
A time zone abbreviation does not fix an instant: `CST` is US Central Standard Time to one reader and China Standard Time to another.
An offset does fix the instant, but it is not a rule about local time.
"11pm local" is a different offset in summer than in winter wherever daylight saving applies, and Arizona keeps one offset all year.
A rule about local time needs an IANA zone name such as `"America/Phoenix"`, which the document's `TIMEZONE IS` line and the last input of `Datetime` both take, which the text can carry itself, as the next sections show, and which `In the zone` reads a place's clock by (see "Reading another place's clock" below).

### A time with no zone

A date and a time with nothing after them, such as `"2026-01-31T10:30:00"` or `"2026-01-31 10:30"`, is a clock reading in the document's zone.
In a document with `TIMEZONE IS "Asia/Singapore"` it is 10:30 in Singapore, which is 02:30 UTC, and `the hour of` gives 10.
In a document with no `TIMEZONE IS` line it is 10:30 UTC.
The seconds may be left out, and may have a fraction (`"2026-01-31T10:30:00.5"`).

Such a reading is refused, with NOTHING from `Datetime` and `TODATETIME` and a message from `JSONDECODE`, when the zone does not give it one instant (decided by Claude 2026-12-05, pending Meng's review):

- when the zone skips it: in `America/Chicago`, `"2026-03-08T02:30:00"` does not exist, because the clocks go from 02:00 to 03:00;
- when the zone has it twice: `"2026-11-01T01:30:00"` is 01:30 before the clocks go back and again after, so the text fixes no instant.
  Write the offset meant, `"2026-11-01T01:30:00-05:00"` or `"2026-11-01T01:30:00-06:00"`, or `Z`;
- when it is from 2038-01-01Z on and the zone still changes its clocks (see below);
- when the second is 60: a local time has no leap second, and the program would roll `"2026-01-31T23:59:60"` into the next minute, a wrong time.
  This holds for a time with a zone's name after a space or in brackets as well (decided by Claude 2026-12-05, pending Meng's review).

A refusal is never a wrong time.
Text with a zone's name after it is refused for the same reasons.

If the document's zone is a name the program's time zone list does not have, such as `TIMEZONE IS "Nowhere/Land"`, a time with no zone is refused, and the message names the document's zone (decided by Claude 2026-12-05, pending Meng's review).
It is not read as UTC: that would give an hour the document's author never meant, with no error.
Text that names its own instant, or its own zone, is read as it always was.

### A time and a zone name after a space

A time with seconds, a space and an `Area/City` name of a zone the time zone database lists is that local time in that zone: `"2026-01-31 10:30:00 Asia/Tokyo"` is 10:30 in Tokyo, which is 01:30 UTC, and the DATETIME's zone is `Asia/Tokyo`.
The date and the time may be separated by `T` or by a space.
A name with no `/` in it, other than `UTC` and `GMT`, is refused (see above); an `Area/City` name that the database does not list, such as `Nowhere/Land`, is refused too.
This narrows what `jl4-service`'s direct path read until now, `EST`, `CET` and `Singapore` among them.
A time with no seconds and a name, `"2026-01-31 10:30 Asia/Tokyo"`, is refused.
The name is looked up in the database compiled into the program, so a path such as `../../etc/hosts` is just an unknown name.

### A zone name in brackets

After a `Z` or an offset, the text may name the zone in square brackets, as in `"2026-07-01T23:00:00-05:00[America/Chicago]"`.
This is RFC 9557, the extension of RFC 3339 made for this purpose.

- The offset before the bracket fixes the instant, as always.
- The name becomes the zone of the DATETIME, so `Timezone of` gives `"America/Chicago"`, and `Time of` and `the hour of` give local time by that zone's rules.
  `"2026-07-01T23:00:00-05:00[America/Chicago]"` and `"2026-01-01T23:00:00-06:00[America/Chicago]"` are both 23:00 local, one in summer and one in winter.
  Without the name, `"2026-07-01T23:00:00-05:00"` is the instant 04:00 UTC on 2 July, and its zone is the document's `TIMEZONE IS` zone, or `Etc/UTC` when the document has none, so `the hour of` gives 4 in a document with no `TIMEZONE IS` line.
- A `Z` before the name fixes the instant and leaves the zone to the name: `"2026-07-01T04:00:00Z[America/Chicago]"` is 23:00 local.
  `UTC` or `GMT` straight before the bracket is read as `Z`.
- On the night the clocks go back, a local time such as 01:30 occurs twice, and the offset says which one is meant: `-05:00` is the first, `-06:00` the second.
- On the night the clocks go forward, a local time such as 02:30 does not occur, and no offset makes it so: `"2026-03-08T02:30:00-06:00[America/Chicago]"` and `"2026-03-08T02:30:00-05:00[America/Chicago]"` are both refused, with a message that says the local time does not exist.
- A `!` straight after the opening bracket, `[!America/Chicago]`, is read as the name without it.
- With no offset before the name, as in `"2026-07-01T23:00:00[Asia/Singapore]"`, the text is that local time in that zone, as a name after a space is, and the DATETIME's zone is that name (decided by Claude 2026-12-05, pending Meng's review).
  A name with no `/` in it, other than `UTC` and `GMT`, is refused here as it is after a space (`"2026-07-01T23:00:00[CET]"`), and kept after an offset, where the offset fixes the instant (`"2026-07-01T23:00:00+02:00[CET]"`).
  It is refused where the local time occurs twice, where it does not exist, and from 2038-01-01Z on in a zone that still changes its clocks, because then it fixes no instant: `"2026-11-01T01:30:00[America/Chicago]"` and `"2026-03-08T02:30:00[America/Chicago]"` are refused, and the message says which.
  Until card Z1b this form was refused for every zone.

These are refused, with NOTHING from `Datetime` and `TODATETIME` and a message from `JSONDECODE`:

- An offset that is not the zone's offset at that time, to the second, as in `"2026-07-01T23:00:00-06:00[America/Chicago]"`.
  The message says which of three things is true of the local time the text writes: the zone has one offset then, and the message gives it; the clocks go back over it, so it occurs twice, and the message gives both offsets; or the clocks go forward over it, so it does not exist.
  A zone can have had an offset with seconds in it, as Singapore did before 1901 (`+06:55:25`), which the text cannot write, so such a time is refused, and the message says to write it without the name.
- A name the time zone database does not list, or lists spelt another way: `[Nowhere/Land]`, `[asia/singapore]`, `[]`. A name is looked up in the database only, so a path such as `[../../etc/hosts]` is just an unknown name.
- An offset inside the brackets, such as `[+08:00]`, a space before the bracket, and anything after the first bracket, such as RFC 9557's `[u-ca=gregory]` tag.
- A time from 2038-01-01Z on (the test is on the UTC instant, whatever local date the text writes), for a zone that still changes its clocks, such as `"2038-07-01T23:00:00-05:00[America/Chicago]"`: see the next paragraph.

The time zone data in the program cannot be relied on after 2037.
For 596 of its 598 zones it keeps the offset the zone has at the end of 2037 for every day to 2100 (measured on 2026-12-06 with tzdata 0.2.20260911.0, whose numbers move with the database).
The other two (`Asia/Gaza` and `Asia/Hebron`) list some later changes, which cannot be relied on either.
Of the 598, 193 change their clocks during 2037; those are the zones that still change their clocks, and the ones the rule below refuses after 2037.
For a zone that still changes its clocks, such as `America/Chicago`, `Europe/London` or `Australia/Sydney`, the offset of the end of 2037 is the wrong offset for part of every year.
So local time after 2037 is wrong in such a zone wherever the zone comes from: a name in the text, the document's `TIMEZONE IS` line, the zone given to `DATETIME_FROM_DTZ` or the zone given to `DATETIME_IN_TZ`.
In a document with `TIMEZONE IS "America/Chicago"`, `"2040-07-01T23:00:00-05:00"` is read as 22:00 local, and `DATETIME_FROM_DTZ` for 23:00 on 1 July 2040 in `America/Chicago` comes out as `-0600`.
A name in the text can do one thing about it, and does: from 2038-01-01Z it refuses the name of such a zone, so that the reader does not check the offset you wrote against the wrong data, accept a wrong offset, or tell you to write one.
A time with no zone, read in the document's zone, is refused in the same way when the document's zone is one of them, and so is `DATETIME_IN_TZ`.
The message says what to write: the time with its offset and no name, or with `Z`.
That gives the right instant, and it does not make local time after 2037 right in any zone the program applies, however the zone is given.
A zone that does not change its clocks, such as `Asia/Singapore`, `Asia/Tokyo` or `Etc/UTC`, is read after 2037 as before, and its offset is still checked.

The name is read and not written back.
`JSONENCODE` writes a DATETIME in UTC, so `"2026-07-01T23:00:00+08:00[Asia/Singapore]"` comes out as `"2026-07-01T15:00:00Z"`: the instant survives and the name does not.
`TOSTRING` writes the local time with its offset, `2026-07-01T23:00:00+0800`, and no name.
A rule that needs the zone has to take it from the DATETIME while it is still in the document, with `Timezone of`.
In `Datetime` text `tz`, `tz` takes the place of the document's zone, and a zone the text names still wins.
`Datetime "2026-07-01T23:00:00-05:00[America/Chicago]" "Asia/Tokyo"` is 23:00 in Chicago, and `Datetime "2026-07-02T04:00:00Z" "Asia/Tokyo"` is that instant, 13:00 in Tokyo.

### A request to a deployed function

A request to a deployed function reads a DATETIME in its body by this rule, on both of the service's paths: the wrapper's way (a request that holds `{}` anywhere or `null` inside a record or list, and a function whose module did not precompile) and the direct way (any other request).
Both ways convert a DATETIME input with `DATETIME_FROM_TEXT`, which reads it with the reader `TODATETIME` uses, so both read everything on this page, and give the same instant, the same zone and the same refusal.
A refusal that depends on the document's zone (a time with no zone that its zone skips or has twice, one after 2037 in a zone that still changes its clocks, a document zone this program does not list) is made when the rule reads the input, with the message of this page, as `JSONDECODE`'s is.
An input the rule never reads is not refused.
Before the request goes either way, its inputs are checked with the reader's forms alone, without the document's zone, so a text that no row of the table reads, and a second 60 as a local time (a time with no zone, a zone's name after a space, or a name in brackets with no offset), are refused on both before the request is routed.
The direct way used to read a time with no zone as UTC, and gave `UTC` as the zone of a text that names none; it now reads the document's zone, and refuses a zone's name with no `/` in it after a space (`EST`, `CET` and `Singapore` were read there), as the rest of this page does (decided by Claude 2026-12-05, pending Meng's review).

## Reading another place's clock

A DATETIME is one instant with one zone, and the functions that read it give the clock of that zone.
A rule about "23:00 local" at a place that is not the document's zone needs the clock of the place, and `In the zone` gives it.
The name and the shape of `In the zone` and of `DATETIME_IN_TZ` are decided by Claude 2026-12-05, pending Meng's review.

| Function               | Gives    | What it does                                                     |
| ---------------------- | -------- | ---------------------------------------------------------------- |
| `In the zone` dt tz    | DATETIME | The same instant, with the clock of the IANA time zone `tz`      |
| `DATETIME_IN_TZ` dt tz | DATETIME | The same, as a built-in (see [built-ins](../builtins/README.md)) |

Take a law that bars alcohol sales from 23:00 until midnight local time in every US state (the rule below tests the hour 23 and nothing after midnight; a rule that bars until morning adds a test for the small hours).
A sale is one instant, and 23:00 is a different instant in New York and in Phoenix, so the rule reads each sale on the clock of the place it happened in:

```l4
GIVEN sale  IS A DATETIME
      place IS A STRING
GIVETH A BOOLEAN
`the sale is barred` sale place MEANS
  `the hour of` (`In the zone` sale place) AT LEAST 23
```

Arizona is why the zone has to be the place's and not an offset: Phoenix keeps Mountain Standard Time all year, so its clock matches Denver's in winter and Los Angeles's in summer.
03:30 UTC on 2 July 2026 is 23:30 in New York (barred), 22:30 in Chicago, 21:30 in Denver and 20:30 in Phoenix.
06:30 UTC on 2 July is 23:30 in Phoenix (barred), the same as in Los Angeles, and 00:30 in Denver (not barred by this rule: it is after midnight).
The zone is a text input, so a request can carry it: it is looked up in the database compiled into the program, which opens no file, and a name the database does not list, such as `Nowhere/Land`, `america/new_york` or `../../etc/hosts`, is refused with a message that names it.

`In the zone` takes a DATETIME, keeps the instant and changes the clock.
`Datetime` text `tz` reads a text, and `tz` counts only for what the text leaves unsaid.
`Datetime "2026-07-02T03:30:00Z" "America/Chicago"` is the instant the text names, 22:30 on 1 July in Chicago.
`Datetime "2026-07-02T03:30:00" "America/Chicago"` has no zone in the text, so it is 03:30 in Chicago.

An instant from 2038-01-01Z on in a zone that still changes its clocks is refused, as a name in the text is: the program's time zone data cannot give its clock then (decided by Claude 2026-12-05, pending Meng's review).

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
