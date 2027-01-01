# Standard libraries

The standard libraries are L4 files that ship with every `l4` binary, the editor extension and Legalese Cloud. They are written in L4 and add functions for lists, dates, money, legal entities and more. Nothing from them is available until you `IMPORT` it, not even the prelude.

Functions built into the language, such as `TOSTRING`, `CONCAT` or `FETCH`, need no import: see [Built-in functions](../builtins/README.md).

## Libraries

### Core

- [prelude](prelude.md): lists, MAYBE and EITHER values, pairs and dictionaries.
- [negation-as-failure](negation-as-failure.md): `holds`, `naf` and `presumed` turn a yes/no fact that may not be known into a plain yes or no. It loads the prelude too.
- [math](math.md): `exp`, logarithms, square roots and trigonometry that give `NOTHING` instead of failing on bad input.

### Dates and time

- [daydate](daydate.md): build, compare and shift dates; weekdays, ISO weeks, months and leap years. Its page also covers `date-compat`, the older `DATE d m y` spelling.
- [time](time.md): time of day without a date or time zone, in 24-hour or AM/PM form.
- [datetime](datetime.md): a date, a time and a time zone together, compared across time zones.
- [timezone](timezone.md): constants such as `SGT` and `EST` for IANA time zone names.
- [excel-date](excel-date.md): Excel date serials and `DATEDIF`, `DAYS360`, `YEARFRAC`, `EDATE`, `EOMONTH`, `WORKDAY` and `NETWORKDAYS`.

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

`IMPORT` makes the definitions of another L4 file available in the current file. Put the `IMPORT` lines at the top of the file, before the first `§` section, one module per line. An `IMPORT` under a section heading is for [that section only](#import-in-one-section).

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
- `IMPORT` takes a module name, not a path or a quoted string. `IMPORT "helpers.l4"` is a parse error, and a folder in front of the name is ignored: ``IMPORT `rules/helpers` `` looks for `helpers.l4`.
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
- What a library imports at its top also reaches your file: `IMPORT datetime` gives you `daydate` too, and `IMPORT daydate` gives you `date-compat`. Importing each library you use by name still makes a file easier to read.

### IMPORT in one section

An `IMPORT` under a `§` heading brings its names into that section and the sections under it, and nowhere else. Use it when only one part of a file needs a library, or when two libraries use the same name for different things.

**Example:** [import-in-a-section-example.l4](import-in-a-section-example.l4)

- **In the section, its import comes first.** If the same name also comes from the top of the file, from a section around it or from another section, the section uses its own import.
- **A name that the section itself defines** is not replaced. If the section also imports that name, L4 reports [several definitions with the same name](../errors/README.md#several-definitions-with-the-same-name).
- **Other sections can use the section's rules**, and read the fields of what they give. To write the name of an imported type there, import it there too, or at the top of the file.
- **A file that imports yours** does not get what your sections import.

### Where modules are found

For `IMPORT helpers`, L4 uses the first of these that exists:

1. `helpers.l4` in your project's root folder, or in the folder of the file that writes the `IMPORT`.
2. The standard library built into the `l4` you are running. It needs no files on disk and always matches that `l4`.

So a file of your own with the name of a standard library, such as `prelude.l4` beside your rules, is used instead of the standard one.
A file whose name differs from the `IMPORT` only in its capitals, such as `Math.l4` beside a file that writes `IMPORT math`, is not used: L4 goes on down the list, here to the standard library's `math`, and prints a warning that names the file it passed over and how to use it instead.
Operators and library developers can change the search with the `JL4_LIBRARY_PATH` environment variable; [How IMPORT finds libraries](resolution.md) gives the full order, what Legalese Cloud does, and the warning shown when two different copies of a module are visible. When nothing is found, the error is [Module not found](../errors/README.md#module-not-found).
