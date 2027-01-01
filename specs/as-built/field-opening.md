# Field opening: a record input's fields read by their bare names

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and documents read, and its `l4` prerelease run.
There B1 to B6, B9 and B10 are built, but not B5's exception, B7 or B8.
`main` (release 1.7.126) has none of it, except in computed fields (B10): a bare field name is the selector, refused where a value is wanted, and a function (`<function>`) where nothing settles the type.

A rule is often about one record, and every read of a field names the record again.
Field opening lets it leave the record off: an input `i IS AN Incident` _opens_ its record's fields, and `loss` means `i's loss`.
The rule then reads as the text it encodes, and means the same.

Figure 1, bare: `unstable` answers `TRUE`, `main` `check/type-mismatch`; with `i's` before each field, both `TRUE`.

```l4
GIVEN i IS AN Incident
GIVETH A BOOLEAN
i `is a personal data breach` MEANS
            `a breach of security`
    AND     "leading to the"
        ..         accidental
                OR unlawful
            ...      destruction
                  .. loss
                  OR alteration
        OR         unauthorised
            ...    `disclosure of`
                OR `access to`
```

### The rules

- B1. In a rule whose input has a written record type, a field of that record read bare is that input's field, wherever the record is declared.
  Checks, evaluation, analyses and exports see `i's loss`; diagnostics point at the bare name.
- B2. Nothing else opens; a field name there is its selector, as on `main`: an input with no written type, or typed by a synonym or a type parameter; a lambda's input; a `LIST OF` or `MAYBE` record; a regulative or an event.
  The `IF` before a regulative, the rule's `WHERE` under it and the constructor `EVENT`'s inputs open.
- B3. Opening is lexical: a rule in another's `WHERE` sees the fields the enclosing rule opens; a called rule never sees its caller's.
- B4. Only a name read as a value opens: alone, as an input of a call or operator, before `'s`, or after `WITH … IS`.
  Not a name applied to inputs, a word of a mixfix rule, a label after `'s`, a field name of a `WITH`, or a pattern after `EXACTLY`: `` `damage` (`damage` TIMES 2) `` applies a rule `damage` to twice the field.

For B5 to B8, go outwards from the read to the first rule that binds the name (an input, local, lambda input or pattern variable) or opens it, passing rules that do neither (in `f p MEANS x WHERE x MEANS age, age MEANS 3`, `age` is `f`'s local).

- B5. If that rule binds it, the read is that, silently, whatever the types: a local `age MEANS "x"` where a number is wanted is `check/type-mismatch`.
  The one exception, #1567: a constructor where only it fits, as `main` loads such files today.
  Built (2026-12-31; decided by Claude 2026-12-31, pending Meng's review): where the name is applied to inputs, an input or local whose written type is not a function's is no candidate, and the outside meanings are chosen among by type ([SECTION-LEXICAL-SCOPING-SPEC](../done/SECTION-LEXICAL-SCOPING-SPEC.md), "Head of an application").
  Not built: a constructor where only it fits but the name has no inputs after it, or where the local has no `GIVETH`.
- B6. If two of its inputs open it, the read is refused whatever the types: `check/opened-field-collision-at-read` at the read, `check/opened-field-collision-at-opening` at the later input.
  So `main` will refuse `sum (map age ps)` with two `Person` inputs, which it answers today; no file of `main` or Commons does this.
- B7. If one input opens it, the field is weighed against every meaning from outside the rule: a definition, a constructor, or an enclosing rule's input, local, lambda input or pattern variable; not an enclosing rule's field, which it beats.
  A meaning fits if the definition in which the read stands checks with it, as `main` decides for a name defined twice.
  If only one fits, it is that one: beside `rate MEANS "x"`, `rate` where a number is wanted is the field, wherever the definition is (below, once #1568 and #1569 are mended).
  A selector, or a rule with inputs, is weighed only where a function is asked for: `sum (map age ps)` takes the selector; where nothing settles the type, as in `start EQUALS end`, the name is the field.
  Otherwise B8 refuses `start EQUALS end`, and ten `WHERE` locals without `GIVETH` took over 20 s to check on `main`, against 0.05 s.
- B8. If both fit, it is refused by an error naming both and advising `c's rate` or a rename: `rate MEANS 7` beside a number field `rate`; an enclosing rule's `age` beside an inner rule's field `age`.
  Its code comes with B7 and B8's change; `c's rate` needs #1569 mended: with `rate MEANS 7` below and no `GIVETH`, both builds refuse it.
- B9. If something nearer than the input has its name and type, the bare read is refused, as `applicant's bankrupt` would read the nearer one: `check/ambiguous-identifier` (a `WHERE` local named like the input), or `check/opened-field-captured` where `unstable` takes the nearer (under a heading).
  Refuse it even where the checker knows the input: `l4 batch` and the REPL run the printed rule, on `main` too.
  A top-level definition is not nearer.
- B10. A computed field reads its siblings bare by these rules, where `main` takes every sibling name as the sibling: with `age` 50, `f 3 WHERE f age MEANS age >= 18` is `FALSE` (`main`: `TRUE`).
  Beside a same-named definition the sibling stays, as on both builds and as `main`'s `DECLARE` page promises; below with no `GIVETH`, both refuse it.

### Who decided, and what it needs

Meng ruled B7's weighing and B8 on 2026-12-29, answering "Yes" to whether, when a bare name could mean two things, L4 should "take the only meaning that fits, and otherwise stop and ask the author", on `unstable` and for `main`.
On #1505 (2026-12-28) he ruled B9 an error: "yes, 1505 should error on shadowing / name collisions".
R5 ([IMPLICIT-PROPS-DESIGN §11.7](../todo/IMPLICIT-PROPS-DESIGN.md), 2026-09-04, marked accept, no words of his recorded) ruled B1, B3, "innermost first" (B5) and B6's errors; B7 and B8 reverse its rank outside the rule.
Chosen 2026-12-29; not ruled: B5's "whatever the types" and its exception; B6 before B7; B7's "fits", order and selector; B10 beside a definition.
Chosen when built; not ruled: B2, B4, B6's second error only beside a bare read, and the messages.
It needs nothing `main` lacks (not section `GIVEN`s, for which B7 and B8 are not ruled, `WHOSE` or `TYPICALLY`).

### What it touches: questions to ask

- Checker and printer: does the answer survive reordering, imports (#1568, #1569) and printing (B9)?
- `prove`, `coverage`, `verify`, `lts`, ladder, query plan, exports: is a bare read the same condition and input as `r's f`?
- Editor: hover, go to definition, find references (on `unstable` they miss an input's bare reads).

### Known faults

- On `unstable` the field wins whatever the types: `check/type-mismatch` where only the other fits, the field where both do (with `lint/opened-field-shadows-definition` beside a constructor or definition; `check/ambiguous-identifier` beside one below); #1530 (open) is the constructor half of B7 and B8.
  Of the 12,626 files of `main` and Commons on 2026-12-29, `unstable` refused 8 (one encoding) that B7 would load as `main` does; B8 would refuse none that both load (enclosing inputs not searched).
- #1567 (open): B5's exception is built only where the name is applied to inputs; elsewhere a `WHERE` local or an input wins.
- #1568 (open): a name defined below with no `GIVETH` is refused by `PLUS` and others.
- #1569 (open), both builds: `c's rate` is ambiguous where a definition `rate` comes later.

Accidents not to copy: rewriting by spelling before the check (a record table, a list of names a field may shadow, a B9 check after the fact).

### Tests to take

Self-contained, under `jl4/examples/`:

- `ok/field-opening-applied-head.l4` (B4), `ok/field-opening-computed.l4` (B10).
- `lsp/semantic-tokens/field-opening.l4` and its golden; the `bare-opened-field` hover position in `jl4/tests/Hover.hs`, with `lsp/hover/desc-hover.l4`, whose "Test 4" `main`'s copy lacks.

With their section `GIVEN`s cut: `ok/field-opening.l4`, `ok/field-opening-not-captured.l4`, `not-ok/tc/field-opening-collision.l4`, `not-ok/tc/field-captured-by-nearer-name.l4`, `doc/reference/syntax/field-opening-example.l4`.
`not-ok/tc/field-captured-by-twin-input.l4` (B9) needs `unstable`'s lookup under a heading; on `main` its first three rules serve, with `check/ambiguous-identifier`.
The tests for each rule land with the change that builds B7 and B8.

## The design record

The reasons are in [IMPLICIT-PROPS-DESIGN.md](../todo/IMPLICIT-PROPS-DESIGN.md): §11.7 (R5, the ruling), §11.7.1 (the build of 2026-09-16 and what was found in it) and §11.7.2 (names written in a row, 2026-12-22); in #1505 (B9); and in #1530 (its options A, B and C, of which the ruling is C, with the enclosing input added).
Where they differ from _What is built_, this page is right.
What in them no longer holds:

- R5's rank where a field outranks a meaning from outside the rule, and §11.7.1's "the tier is still unruled": reversed by B7 and B8.
- §11.7, "`r's f` is always available": not where a definition `f` with no `GIVETH` comes later in the file (#1569), nor where something nearer has the input's name (B9).
- §11.7.1, "If the tier is ruled the other way the warning becomes an error, or the read stops being rewritten; nothing else in the build has to move": B7 and B8 need the checker to weigh the types.
- §11.7.1, "it is produced before the checker runs": since §11.7.2 the checker decides a name written in a row with others, and B7 and B8 need the checker.
- §11.7.1, "Nothing inside an `EVENT` … opens": the inputs of the constructor `EVENT`, applied as a function, open (B2).
- §11.7.1, a `WHERE` or `LET` local and a rule's own input of one name are an ambiguity "today": on `unstable`, under a heading, `applicant's bankrupt` beside `WHERE applicant MEANS …` reads the local with no message; at the top of the file, and on `main` in both places, it is `check/ambiguous-identifier`.
- §11.7 has no record of B9: `check/opened-field-captured` and the ruling of 2026-12-28 are in #1505 and on the reference page; the code is also in `jl4-lsp/DIAGNOSTIC-CODES.md` and in the skill's `references/drafting-patterns.md`.
- §11.7.1 found in September 2026, on 681 files, no bare read where a field outranks a constructor or definition; on 2026-12-29, 8 Commons files are refused for it (#1530).
- Its citations of source lines (`Desugar.hs:334-437`, `Types.hs:1480-1486` and others) are of September 2026 and no longer point at what they name.

In `doc/reference/syntax/field-opening.md`:

- "When a name is bound twice", where rungs 3 and 5 outrank rung 6, and "The file still checks and still means what the rank says it means": B7 and B8 replace them for a meaning from outside the rule.
- "turned into `person's bankrupt` before anything else looks at it": a name written in a row with others is decided by the checker (B4).
- "a function or a rule that happens to share a field's name is still called, not projected": passed as a value, it is the field today, and the file is refused; under B7 it is the function.
- "Nothing inside … an `EVENT` … opens": the inputs of the constructor `EVENT`, applied as a function, open; only the event expression `PARTY … DOES … AT …` does not.

In the skill `writing-l4-rules`, `references/dialects.md` (the row on a constructor named like a field: "The field wins") and `references/drafting-patterns.md` ("A field that outranks a top-level definition or constructor of the same name draws a warning naming both") teach the rank that B7 and B8 replace.
