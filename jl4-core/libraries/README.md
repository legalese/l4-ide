# L4 Standard Libraries

This directory contains the standard libraries for L4, providing common functionality for dates, currency, legal entities, and more.

## Available Libraries

- **prelude.l4** - Core functions and types (lists, maybe, either, basic operations)
- **negation-as-failure.l4** - Yes/no facts that may not be known (`holds`, `naf`, `presumed`)
- **math.l4** - Mathematical functions (trigonometry, logarithms, etc.)
- **daydate.l4** - Date arithmetic and calendar functions
- **date-compat.l4** - Backwards compatibility layer for legacy DATE syntax
- **time.l4** - Times of day
- **datetime.l4** - Points in time with a time zone
- **timezone.l4** - IANA time zone constants
- **excel-date.l4** - Excel-compatible date functions
- **calendar.l4** - Business-day calendars and roll conventions (draft; names ruled 2026-10-24)
- **stretches.l4** - Stretches of time, Allen's thirteen relations between them (`runs straight into`, `overlaps the start of`) and everyday ones (`falls within`, `shares time with`), with the last day counted and said so (draft)
- **lasting.l4** - A duty that something is so from one day to another (`lasting duty`), such as staying insured (draft)
- **currency.l4** - Currency types and operations
- **holdings.l4** - Financial holdings and ownership structures
- **actus.l4** - ACTUS financial contract types (with its `actus-*.l4` modules)
- **legal-persons.l4** - Legal entity types (persons, corporations, etc.)
- **jurisdiction.l4** - Jurisdiction and legal domain modeling
- **llm.l4** - Calling language models from L4

User documentation for each library: `doc/reference/libraries/` (published at <https://legalese.com/l4/reference/libraries>).

## How `IMPORT` finds these files (resolution order)

The libraries reach a running binary by two routes: an **embedded copy**
(a Template Haskell splice in `L4.API.EmbeddedLibraries` compiles the files it
names, which `jl4-core-test` checks are every file here, into the binary at
build time, so an installed `jl4`/`l4` works with
no checkout on disk) and a **filesystem search**. A bare `IMPORT prelude`
resolves in this priority order (first hit wins):

1. `$JL4_LIBRARY_PATH/<mod>.l4` — explicit operator override
2. `<project root>/<mod>.l4`
3. `<directory of the importing file>/<mod>.l4`
4. the **embedded copy** (skipped entirely when `JL4_LIBRARY_PATH` is set)
5. `~/.local/share/jl4/libraries/<mod>.l4` (XDG data dir)
6. `<exeDir>/../../libraries/<mod>.l4` (VSCode extension bundle)

Project-scoped locations (1–3) outrank the embedded copy so intentional
overrides work; machine-global locations (5–6) rank _below_ it so a stray
symlink can't silently shadow the stdlib the binary was built with. When
several _differing_ copies of a module are visible at once, the resolver emits
a warning naming all of them (symlinks dereferenced) and the one chosen. See
`doc/reference/libraries/resolution.md` for the full dev-vs-prod guide
(including the history that forced this design),
`specs/as-built/import-resolution.md` for an as-built description of the code, and
`specs/todo/LIBRARY-RESOLUTION-SHADOW-SPEC.md` for the design analysis.

## Every rule has a sentence

Each rule in these files carries an `@nlg` sentence, so that a call to it reads as prose in `l4 render`, `l4 nlg` and the editor. `LibraryNlgSpec` in `jl4-core/test` fails if a rule has none, if an input has no slot, or if a sentence landed on the wrong name.

When you add a rule, write its sentence on its own line directly above the head:

```l4
GIVEN date IS A DATE
GIVETH A BOOLEAN
@nlg %date% falls on a weekend
`is weekend` date MEANS ...
```

- A rule that gives `BOOLEAN` reads as a clause with a subject: `%list% is empty`.
- Any other rule reads as a noun phrase, usually starting "the": `the last day of the month containing %date%`.
- A rule with no inputs reads as a noun phrase with no slots: `the ISO alpha-2 code for Canada`.
- Give every input a slot, once. Write ``%`the amount`%`` for an input whose name has spaces.
- Say what the rule means, and read the body first: the sentence has to be true of it. Leave out programmer detail such as what happens on bad input, since it would print at every call.
- Keep words between slots, because a sentence is spliced into others without brackets.

## Editing these files? Read this first (the staleness gotcha)

The embedded copy is captured at **build** time, when GHC compiles
`L4.API.EmbeddedLibraries`. For a checkout it reads the checkout's own
`jl4-core/libraries/`. Measured 2026-12-04 (GHC 9.10.3, Cabal 3.16, a build
that reuses an earlier `dist-newstyle`):

- **An edit to a library is re-embedded by the next `cabal build`**, because
  `jl4-core.cabal` lists `libraries/*.l4` under `extra-source-files` as well as
  `data-files`, so Cabal builds `jl4-core` again and GHC re-embeds the changed
  file (measured with Cabal 3.16, and for WASM with
  `wasm32-wasi-cabal` 3.14.2; `embeds each library's current text` in
  `jl4-core-test` fails if it does not). Before that line was added, an edit alone left `cabal build` at
  `Up to date` and the binary on the old copy (measured 2026-10-13).
- **A new library file is embedded only once its name is added** to the list
  in `jl4-core/src/L4/API/EmbeddedLibraries.hs`, in the same commit. Cabal does
  not notice a new file matching the glob, with or without `-fforce-recomp`, so
  a listing of the folder would be stale in any build that reuses an earlier
  `dist-newstyle`: a local incremental build (measured) and, judging by their
  cache keys rather than by a replayed run, the pull-request checks and the
  release's WASM build, which restore one from a cache. A name is a
  source change, which every build sees. A file whose name is missing fails
  `embeds exactly the library files` in `jl4-core-test`, and a name with no
  file fails the build.
- A binary built before the edit, an installed `l4` among them, keeps the copy
  it was built with. To try stdlib changes without rebuilding, pin the
  resolver at your worktree:

  ```sh
  export JL4_LIBRARY_PATH="$PWD/jl4-core/libraries"
  ```

  which outranks every other source, including the embed.

Note: the local test suites want `JL4_LIBRARY_PATH` set anyway (CI exports
it), so the pin above is the normal dev configuration.

## Important: Understanding DATE vs Date

**TL;DR:** `DATE` is the type, `Date` is the constructor function. They're different things with confusingly similar names.

### ⚠️ Proposed Breaking Change — still open

**Status:** proposed, not landed. Nothing below has shipped; `Date` has not been renamed.

The current naming conflates type constructors and value constructors, which is confusing:

**Current (confusing):**

- `DATE` - the type (builtin)
- `Date` - value constructor (in daydate.l4)
- `DATE` - value constructor (legacy compat, in date-compat.l4)

**Proposed (clearer):**

- `DATE` - the type (unchanged)
- `makeDate` or `newDate` - primary value constructor
- `DATE` - legacy constructor (date-compat.l4 only, for migration)

This would eliminate the ambiguity where `DATE` serves dual roles and `Date` differs from `DATE` only by capitalization.

#### What `YMD` did and did not change

`YMD year month day` has since landed in `daydate.l4` as the **recommended constructor for new code**. It is **additive and non-breaking** — it renames nothing, and builds through `Date day month year` — but it is deliberately STRICTER: `YMD` bounds-checks its arguments by component round-trip and refuses out-of-range input (a loud `ASSUME` bottom), where `Date` rolls or clamps silently. Strict literals via `YMD`; lenient arithmetic via `Date`.

So `YMD` does **not** discharge the rename proposed above — it addresses a different problem (argument _order_, not constructor _naming_). The `makeDate`/`newDate` question is **still open**, and `Date` remains the little-endian constructor it always was. If you are writing new code, use `YMD`; be prepared to update `Date`/`DATE` call sites if the rename ever lands.

### The Type System Perspective

L4 distinguishes between **type constructors** and **value constructors** (data constructors):

#### Type Constructor

- **`DATE`** - The builtin type (defined at the Haskell level in `Environment.hs`)
- Used in type signatures: `GIVEN birthDate IS A DATE`
- This is what the type checker uses to verify type correctness

#### Value Constructors (Data Constructors)

- **`YMD` function** (in `daydate.l4`) - **Recommended** way to construct DATE values from components

  - `YMD 1990 3 15` - from year, month, day (ISO 8601 order)
  - _Builds_ through `Date day month year`, but it does **not** behave identically: it round-trips the components back out of the candidate date and REFUSES anything that did not survive. Prefer it on two grounds — big-endian order is harder to transpose, and a transposition that happens anyway is caught. **Corrected 2026-08-02**: this line used to say `YMD` "does **not** validate: a transposed `YMD 1990 15 3` silently overflows month 15 into 1991-03-03". That is `Date`'s behaviour, not `YMD`'s, and it contradicted the two other paragraphs in this same file (above, and under _What `YMD` did and did not change_) that say `YMD` bounds-checks. Measured with the built `l4` binary: `#EVAL YMD 1990 15 3` refuses with the reason `YMD refused an out-of-range month or day` (since 2026-09-06 a `REFUSE`; before that an `ASSUME` bottom that displayed as its own name), while `#EVAL Date 3 15 1990` → `DATE OF 3, 3, 1991`.

- **`Date` function** (in `daydate.l4`) - supported little-endian constructor, used throughout existing corpora

  - `Date 15 3 1990` - from day, month, year; a day past the end of the month, or a month past 12, rolls forward (`Date 29 2 2025` is 1 March 2025)
  - `Date 738000` - from serial number
  - `Date someDate` - identity/normalization

- **`DATE` function** (in `date-compat.l4`) - Legacy compatibility constructor

  - `DATE 28 6 1971` - backwards compatible with old record syntax
  - `DATE 738000` - from serial number

- **Builtin primitives** (not typically called directly):
  - `DATE_FROM_DMY` - constructs from day/month/year
  - `DATE_FROM_SERIAL` - constructs from serial number

### Historical Context: The Migration

**Before December 2025:**

- `DATE` was a userland record type defined in `daydate.l4`:
  ```l4
  DATE IS A RECORD WITH
      day   IS A NUMBER
      month IS A NUMBER
      year  IS A NUMBER
  ```
- Syntax: `DATE OF 15, 3, 1990` or `DATE WITH day IS 15 month IS 3 year IS 1990`
- Field access: `someDate's day`

**After December 2025:**

- `DATE` is now a **builtin type** (no longer a record)
- Performance improvement: opaque value at runtime, no field access overhead
- The empty `§§ 'Type'` section at `daydate.l4:42` is a vestige of the old definition

**For Migration:**

- Old syntax `DATE OF d, m, y` → New syntax `Date d m y`
- Old field access `someDate's day` → New syntax `DATE_DAY someDate`
- Import `date-compat` library for gradual migration

### Naming Confusion

The naming is potentially confusing because:

1. **Same-name pattern**: In languages like Haskell, it's common to use the same name:

   ```haskell
   data Person = Person String Int  -- first is type, second is constructor
   ```

2. **Historical L4**: The old record syntax conflated type and constructor:

   ```l4
   DATE IS A RECORD WITH ...  -- DATE defined the type
   DATE OF 15, 3, 1990        -- DATE used as constructor
   ```

3. **Post-migration L4**: We have:
   - `DATE` - the type (builtin, uppercase)
   - `YMD` - recommended value constructor for new code (year, month, day)
   - `Date` - supported value constructor (function, titlecase; day, month, year)
   - `DATE` - legacy value constructor (function in date-compat.l4, uppercase)

### Recommendations

**For new code:**

```l4
IMPORT daydate

GIVEN birthDate IS A DATE     -- DATE is the type
DECIDE myBirthday IS YMD 1990 3 15  -- YMD is the recommended constructor (y, m, d)

#EVAL DATE_DAY myBirthday   -- Use DATE_DAY, DATE_MONTH, DATE_YEAR for field access
```

`Date 15 3 1990` constructs the same date in day-month-year order and remains fully supported.

**For legacy code migration:**

```l4
IMPORT daydate
IMPORT date-compat  -- Provides backwards-compatible DATE constructor

-- Old style still works:
DECIDE legacyDate IS DATE 28 6 1971

-- New style preferred (ISO 8601 order: year, month, day):
DECIDE modernDate IS YMD 1971 6 28
```

## Documentation

Detailed documentation for each library is available in `doc/reference/`:

- [daydate.md](../../doc/reference/libraries/daydate.md) - Comprehensive date/time documentation
- [excel-date.md](../../doc/reference/libraries/excel-date.md) - Excel compatibility guide
- [coercions.md](../../doc/reference/types/coercions.md) - Type coercion functions
- [math.md](../../doc/reference/libraries/math.md) - Mathematical functions reference

## Testing

Library tests are in the `tests/` subdirectory. Each library has corresponding golden test files:

- `tests/daydate.l4` - Date arithmetic tests
- `tests/excel-date.l4` - Excel compatibility tests
- etc.

Run tests with: `cabal test jl4:test:jl4-test`
