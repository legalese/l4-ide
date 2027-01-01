# Dates and times from text

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures, and an `l4` built from it.
About 16,700 texts were given to the readers on it and on `main` (release 1.7.126), in documents with no time zone, in Singapore's and in Chicago's.
`main` has all of the functions below but `DATETIME_FROM_TEXT` and `DATETIME_IN_TZ` (`check/unknown-identifier`).

```l4
TIMEZONE IS "Asia/Singapore"

@export the day of a filing
GIVEN filed IS A DATETIME
GIVETH A DATE
`day filed` MEANS DATETIME_DATE filed
```

Given `{"filed": "2026-01-31T20:00:00"}`, `l4 batch` answers 31 January on `unstable` and 1 February on `main`, and calls both a success.

### One text, two days, no message

"JSON" is `JSONDECODE` and `l4 batch`.
Where the builds differ, in a document in Singapore:

| Text                                                            | `unstable`                                     | `main`                                             |
| --------------------------------------------------------------- | ---------------------------------------------- | -------------------------------------------------- |
| `2026-01-31T20:00:00`, also without seconds                     | 31 January, on the document's clock            | JSON: 1 February, taken for UTC                    |
| the same, a space and `GMT`                                     | 1 February, on the document's clock            | JSON: 31 January, on GMT's                         |
| a space and another name with no `/`: `UCT`, `EST`              | refused                                        | JSON: 31 January, on that zone's clock             |
| `UT`, `CST`, `EST`, `MST`, `PST` or a letter but `Z`, joined on | refused                                        | `CST`: 1 February, as Chicago's; `A`: an hour east |
| `2026-01-31T23:59:60` (T3)                                      | refused                                        | JSON: 1 February                                   |
| `2026-01-31T20:00:00Z`, where a `DATE` is wanted                | JSON: refused; `Date` of `daydate`: 1 February | JSON: 31 January, as written; `Date`: 1 February   |

Dates alone are read alike on both builds, and not alike by the readers:

| Text                                                    | `TODATE`, JSON            | `DATEVALUE`, `Date`       |
| ------------------------------------------------------- | ------------------------- | ------------------------- |
| `01/02/2026`                                            | 1 February                | 2 January                 |
| `01-02-2026`                                            | refused                   | 2 January                 |
| `01.02.2026`                                            | refused                   | 1 February                |
| `31/01/26`                                              | 26 January of the year 31 | the same                  |
| `01/31/26`, `31 Jan 26`                                 | refused                   | 31 January of the year 26 |
| `02/13/2026`, `2026.01.31`, `31 Jan 2026`               | refused                   | the one day possible      |
| `Jan 5, 2026`                                           | 5 January                 | refused                   |
| `2026-01-31`, `2026/01/31`, `31/01/2026`, `31-Jan-2026` | 31 January                | 31 January                |
| `1/2/2026`, `31 January 2026`, `20260131`               | refused                   | refused                   |

To `DATEVALUE` and `Date` the day comes first with `.`, and the month with `/` or `-`, unless that gives no date.
A year of two digits is one of the first century to every reader, also before a time.
What such texts should mean waits for a ruling of Meng's (legalese/l4-ide#1614).

An offset is checked only against a name in brackets on `main` 1.7.126: `2026-01-31T10:30:00+80:00` is 28 January there, and `+08:60` is taken for `+09:00`.
On `unstable` an offset outside `-12:00` to `+14:00`, or with minutes over 59, is refused, with or without a name (legalese/l4-ide#1618; decided by Claude 2026-12-30, pending Meng's review); `TODATETIME` gives `NOTHING` for it, and `DATETIME_FROM_TEXT`, `JSONDECODE` and `l4 batch` give a message that names the range.

### The rules

- T1. A `DATETIME` has the zone that its text names, and otherwise the document's: `TIMEZONE IS`, or else `Etc/UTC`.
  A name with a `/`, or in brackets, names one; `Z`, an offset, `UTC` and `GMT` do not, and only fix the moment.
  A text with neither is a time on the document's clock.
  `TODATETIME`, `DATETIME_FROM_TEXT` and JSON agree on every text tried.
- T2. In a document in Singapore, a text that starts `2026-01-31T10:30:00` and goes on with:

  | Then                                                    | `unstable`          | `main`: `TODATETIME` | `main`: JSON       |
  | ------------------------------------------------------- | ------------------- | -------------------- | ------------------ |
  | nothing; also with a space for the `T`                  | 10:30 in Singapore  | refused              | 18:30 in Singapore |
  | `Z`, `UTC`, `GMT`, `+08:00`, `+0800`                    | the moment it names | the same             | the same           |
  | a space and `UTC` (`GMT`: above)                        | 18:30 in Singapore  | refused              | the same           |
  | a space and `America/New_York`                          | 10:30 in New York   | refused              | the same           |
  | `[Asia/Tokyo]`, `+09:00[Asia/Tokyo]`                    | 10:30 in Tokyo      | refused              | refused            |
  | `Z[Asia/Tokyo]`                                         | 19:30 in Tokyo      | refused              | refused            |
  | `+08:00[Asia/Tokyo]`, `+00:00[Asia/Tokyo]`: not Tokyo's | refused             | refused              | refused            |
  | `SGT`, `JST`, `CET`, ` Z`, `+08`, ` +08:00`             | refused             | refused              | refused            |

  Without seconds, an offset or a zone's name is refused.
  Every form: `doc/reference/libraries/datetime.md`.

- T3. On a zone's clock, or the document's, `unstable` refuses the second 60; a time that is skipped or comes twice (Chicago's `2026-03-08T02:30:00` and `2026-11-01T01:30:00`); one after 2037, where the clocks still change; and one with no zone, if the document's is not in the program's list.
  JSON on `main` reads them all.
  With `Z`, `UTC` or an offset, a second 60 is the next minute's first, on both.
- T4. No reader takes 29 February 2026, 31 April, month 13 or 24:00.
- T5. Where a text is refused, `TODATETIME` gives `NOTHING`.
  `DATETIME_FROM_TEXT` stops that evaluation with the reason; so does `JSONDECODE`, on both, where one expects a `LEFT`.
- T6. `DATETIME_IN_TZ d "Asia/Tokyo"` is the same moment on Tokyo's clock: 20:00 UTC on 31 January is 1 February there, and the two are `EQUALS`.
  A name that is not in the program's list stops the evaluation, as does a time that T3 refuses for its year.
  `main` has nothing for this: `Datetime` with a text and a zone keeps the hour on T1's clock and changes the moment, on both.
- T7. The document is the file that is run: a `TIMEZONE IS` in an imported file is ignored, in silence, on both.
- T8. Only JSON reads `2026-1-5`.
  `Date` also takes what `TODATETIME` reads, and gives the day on T1's clock.
- T9. For JSON at a `DATE` or a `TIME`: [export boundary](export-boundary.md); for `EITHER`: [small refusals](small-refusals.md), D3.
  `JSONENCODE` writes a `DATETIME` as UTC, `"2026-01-31T02:30:00Z"`, on both, so its zone is lost; so does `l4 batch` on `unstable`, where `main` answers `{"timezone": …, "utc": …}`.

### Who decided, and what it needs and touches

Meng ruled T1 for every reader, and that T6 come with it (card Z1b, 2026-12-04), and the text of a `DATETIME` in JSON (W1, 2026-11-22).
Chosen in building, awaiting his review: `Etc/UTC`, the letters and names refused, T3, the brackets, `DATETIME_FROM_TEXT`, T6's refusals.
Nobody is named for the dates alone; month first is Excel's way (`specs/done/RUNTIME-CLOCK-AND-DATEVALUE-SPEC.md`).
It needs nothing else that `main` lacks; check that the service and the compiled backend read as JSON does.

### Other known faults

- After 2037, where the clocks change, a text with `Z` or an offset, and `DATETIME_FROM_DTZ`, get a wrong hour in silence: in Chicago, `2040-07-01T05:30:00Z` is 30 June (legalese/l4-ide#1494).
- The program's zone data is IANA's 2026c: `America/Winnipeg` is an hour behind from November 2026, in silence.
  A comment on #1494.
- `DATETIME_IN_TZ` takes `"EST"`, which a text may not name.

### Tests to take

Under `jl4/examples/ok/`: `datetime-read-zone-none.l4`, `-singapore`, `-chicago`, `-unknown`, `datetime-text-zones.l4` and `datetime-text-zone-names.l4` run on `main`, where assertions on these rules fail.
`datetime-from-text.l4` and `datetime-in-the-zone.l4` need the two new functions.

## The design record

[Export boundary](export-boundary.md), under card Z1b, has the ruling and its conditions; the comments above `readDatetimeText` in `jl4-core/src/L4/EvaluateLazy/Machine.hs` have the choices.
