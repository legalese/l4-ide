# timezone

Constants that give the IANA name of common time zones, for `TIMEZONE IS` lines and the [datetime](datetime.md) constructors. Import it with `IMPORT timezone`.

**Example:** [timezone-example.l4](timezone-example.l4)

## Setting the document time zone

```l4
IMPORT timezone

TIMEZONE IS SGT
```

sets the document's time zone to `"Asia/Singapore"`. Without the library, write the IANA name itself:

```l4
TIMEZONE IS "Asia/Singapore"
```

## What the time zone changes

|                                                    | With `TIMEZONE IS "Asia/Singapore"`   | Without                    |
| -------------------------------------------------- | ------------------------------------- | -------------------------- |
| DATETIME text such as `"2026-01-31T14:30:00"`      | 14:30 in Singapore                    | 14:30 in UTC               |
| with `Z` or an offset, as `"2026-01-31T14:30:00Z"` | that moment, shown in Singapore time  | that moment, shown in UTC  |
| `NOW`                                              | the current moment, in Singapore time | the current moment, in UTC |
| `TODAY`, `CURRENTTIME`                             | the date and time in Singapore        | an error: set a `TIMEZONE` |
| a DATE or a TIME                                   | never changed                         | never changed              |

This holds for text in the rules, in JSON, and in what a deployed rule or `l4 batch` is given.

## Constants

Each constant is a STRING.

| Constant   | IANA name           |
| ---------- | ------------------- |
| EST, EDT   | America/New_York    |
| CST, CDT   | America/Chicago     |
| MST, MDT   | America/Denver      |
| PST, PDT   | America/Los_Angeles |
| GMT, BST   | Europe/London       |
| CET, CEST  | Europe/Berlin       |
| EET, EEST  | Europe/Helsinki     |
| IST        | Asia/Kolkata        |
| SGT        | Asia/Singapore      |
| HKT        | Asia/Hong_Kong      |
| JST        | Asia/Tokyo          |
| KST        | Asia/Seoul          |
| AEST, AEDT | Australia/Sydney    |
| NZST, NZDT | Pacific/Auckland    |
| UTC        | Etc/UTC             |

## Daylight saving time

The standard and the daylight-saving abbreviation of a zone give the same IANA name, so `EST` and `EDT` are both `"America/New_York"`. Whether daylight saving applies is worked out from the date, not from the abbreviation you chose.

```l4
IMPORT timezone

#ASSERT EST EQUALS EDT
```
