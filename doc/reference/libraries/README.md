# Standard libraries

The standard libraries are L4 files that ship with every `l4` binary, the editor extension and Legalese Cloud. They are written in L4 and add functions for lists, dates, money, legal entities and more. Nothing from them is available until you `IMPORT` it, not even the prelude.

Functions built into the language, such as `TOSTRING`, `CONCAT` or `FETCH`, need no import: see [Built-in functions](../builtins/README.md).

## Libraries

### Core

- [prelude](prelude.md): lists, MAYBE and EITHER values, pairs and dictionaries.
- [sets](sets.md): `SET OF a`, `UNION`, `INTERSECT` and difference, and the set-aware `PLUS` and `MINUS`. Part of the prelude.
- [negation-as-failure](negation-as-failure.md): `holds`, `naf` and `presumed` over `MAYBE BOOLEAN`. It imports the prelude itself, so ``IMPORT `negation-as-failure` `` alone is enough.
- [math](math.md): `exp`, logarithms, square roots and trigonometry that give `NOTHING` instead of failing on bad input.

### Dates and time

- [daydate](daydate.md): build, compare and shift dates; weekdays, ISO weeks, months and leap years. Its page also covers `date-compat`, the older `DATE d m y` spelling.
- [time](time.md): time of day without a date or time zone, in 24-hour or AM/PM form.
- [datetime](datetime.md): a date, a time and a time zone together, compared across time zones.
- [timezone](timezone.md): constants such as `SGT` and `EST` for IANA time zone names.
- [periods](../regulative/periods.md): `days`, `weeks`, `months` and `years`, or `day`, `week`, `month` and `year`, and `` `calendar days` `` for `days`, calendar periods for a deadline (`WITHIN 2 months`), counted on a trace that starts at a date.
- [excel-date](excel-date.md): Excel date serials and `DATEDIF`, `DAYS360`, `YEARFRAC`, `EDATE`, `EOMONTH`, `WORKDAY` and `NETWORKDAYS`.
- [calendar](calendar.md): business days, public-holiday lists, and the conventions that move a deadline off a weekend or holiday. A draft; the names were ruled on 24 October 2026.
- [stretches](stretches.md): a stretch of days, counted with its last day, the thirteen ways two stretches can stand to each other (`runs straight into`, `overlaps the start of`), and everyday relations (`falls within`, `shares time with`). A draft.
- [lasting](lasting.md): a duty that something is so from one day to another, such as staying insured or keeping a register. A draft.

### Money and finance

- [currency](currency.md): amounts in whole minor units (cents) with ISO 4217 currency codes.
- [holdings](holdings.md): cap tables, vesting, convertible notes and SAFEs, liquidation preferences and valuations.
- [actus](actus.md): ACTUS financial contract types, events, day count conventions and schedules.

### Legal entities and places

- [legal-persons](legal-persons.md): names, addresses, identity documents, age and legal capacity, corporate entities and beneficial ownership.
- [jurisdiction](jurisdiction.md): ISO 3166 country and subdivision codes, with checks and conversions.

### AI

- [llm](llm.md): call Anthropic, OpenAI or OpenRouter models over HTTP.

## IMPORT

`IMPORT` makes the definitions of another L4 file available in the current file. Put the `IMPORT` lines at the top of the file, before the first `§` section, one module per line. An `IMPORT` below a section heading is not read, and L4 reports it as an error that says where to move it: [An IMPORT below a § heading](../errors/README.md#import-under-heading). An `IMPORT` lower down with no heading above it is read.

**Example:** [import-example.l4](import-example.l4)

```l4
IMPORT prelude
IMPORT daydate
IMPORT `legal-persons`
```

### Module names

- A module is named by its file name without `.l4`: `IMPORT daydate` loads `daydate.l4`.
- Capital letters count, on every computer and everywhere L4 runs: `IMPORT daydate` loads `daydate.l4`, and `IMPORT dayDate` does not.
  When the name you wrote differs only in its capitals from a module L4 can see, the error says so and names the spelling to use; see [Module not found](../errors/README.md#module-not-found).
- A name with a hyphen goes in backticks: ``IMPORT `excel-date` ``, ``IMPORT `legal-persons` ``, ``IMPORT `date-compat` ``. Without them, `IMPORT excel-date` is a parse error ("unexpected -").
- `IMPORT` takes a module name, not a path or a quoted string. `IMPORT "helpers.l4"` is a parse error, and a folder in front of the name is ignored: ``IMPORT `rules/helpers` `` looks for `helpers.l4`, and warns that it did ([A folder in front of a module name](../errors/README.md#import-folder-ignored)).
- A basename with spaces or non-ASCII letters goes in backticks too: ``IMPORT `my helpers` `` and ``IMPORT `hvac-law-he` ``. On a build older than the fix for [smucclaw/l4-ide#971](https://github.com/smucclaw/l4-ide/issues/971) these resolved to nothing, and said nothing about it; see [Module names that are not plain ASCII](resolution.md#module-names-that-are-not-plain-ascii).
- One limit to the capitals rule: in a name with accented letters, such as `café`, L4 cannot compare the capitals on a disk that stores those letters taken apart into a plain letter and an accent, which the older Mac OS Extended (HFS+) format does.
  There, `` IMPORT `CAFÉ` `` may still find `café.l4`; on other disks it does not.
  Write the name with the file's own capitals and the limit never matters.
- The capitals rule has four smaller limits, which [Capitals count on every tier](resolution.md#the-resolution-order) explains:
  - If L4 cannot read a folder's list of files, it accepts any capitals for a file in that folder.
  - A file whose name ends in `.L4` is refused under every spelling of the `IMPORT`. The error says to rename it.
  - On a Mac or Linux, a long-running editor or REPL can miss a rename on a disk formatted ExFAT or FAT32. This happens only when the rename changes nothing but capitals, and a program then puts the folder's modification time back, as unpacking and copying programs that keep times do. The rename shows once the folder changes again.
  - In the editor, a module that exists only in an unsaved tab is not suggested.

### Files cannot import each other in a ring

A file can't import itself, and files can't import each other in a ring: if `a.l4` imports `b.l4`, then `b.l4`, and anything it imports, can't import `a.l4`. See [Import cycle](../errors/README.md#import-cycle) for how to fix it.

### What an import gives you

- Every top-level definition of the imported file: its types, constructors, functions and constants.
- Nothing is imported for you. A file that uses `map`, `sum` or `fromMaybe` needs `IMPORT prelude` like any other library.
- What a library imports also reaches your file: `IMPORT datetime` gives you `daydate` too, and `IMPORT daydate` gives you `date-compat`. Importing each library you use by name still makes a file easier to read.

### Where modules are found

For `IMPORT helpers`, L4 uses the first of these that exists:

1. `helpers.l4` in your project's root folder, or in the folder of the file that writes the `IMPORT`.
2. The standard library built into the `l4` you are running. It needs no files on disk and always matches that `l4`.

So a file of your own with the name of a standard library, such as `prelude.l4` beside your rules, is used instead of the standard one.
A file whose name differs from the `IMPORT` only in its capitals, such as `Math.l4` beside a file that writes `IMPORT math`, is not used: L4 goes on down the list, here to the standard library's `math`, and prints a warning that names the file it passed over and how to use it instead.
Operators and library developers can change the search with the `JL4_LIBRARY_PATH` environment variable; [How IMPORT finds libraries](resolution.md) gives the full order, what Legalese Cloud does, and the warning shown when two different copies of a module are visible. When nothing is found, the error is [Module not found](../errors/README.md#module-not-found).
An `IMPORT` that resolves to nothing is an error even if your file never uses anything from it: the message names the module and every location that was searched.
It fails `l4 check` and `l4 run`; other commands print it and still exit 0.
See [When nothing resolves](resolution.md#when-nothing-resolves).

### When an imported name clashes with one of your own

A library hands you its definitions under the names its author chose.
If you happen to define something under the same name, and of the same shape, so that the compiler cannot tell the two apart by what goes in and what comes out, L4 does not guess which you meant.
It stops and asks:

```text
There are multiple definitions for the identifier

  EULER

and I do not have sufficient information to make a choice between them.
The options are:

  `Local Section`.EULER (defined at my-rules.l4:14:1-6) of type NUMBER
  Math.Constants.EULER (defined at math.l4:12:1-6) of type NUMBER
```

Each option is written out under the headings it sits beneath, in the file that defines it, joined by dots.
That longer form is the definition's **full name**, and it is the answer to the question the error is asking.
Write the full name of the one you meant, and the ambiguity is gone:

```l4
IMPORT math

§ `Local Section`
GIVETH A NUMBER
EULER MEANS 3

#EVAL Math.Constants.EULER    -- 2.718281828459045, the library's
#EVAL `Local Section`.EULER   -- 3, your own
```

Two things are worth knowing about full names.

**They reach across an `IMPORT`.**
The headings you write are the ones in the file where the definition lives, `§ Math` and `§§ Constants` in `math.l4` above, not headings in your own file.
You never name the library itself; the error message shows you the headings to use.

**A heading whose name contains spaces keeps its backticks**, exactly as the error prints them, so a full name can be copied out of an error message and pasted into your rules unchanged:

```l4
IMPORT prelude

#EVAL Prelude.`Numeric Aggregates`.sum (LIST 1, 2)   -- 3
```

Elsewhere you may see a full name called a _qualified name_; they are the same thing.
