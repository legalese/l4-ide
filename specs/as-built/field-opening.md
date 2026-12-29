# Field opening: a record input's fields read by their bare names

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and documents read, and its `l4` prerelease run.
Meng's ruling of 2026-12-29 (B7, B8) has not landed there: until a separate change does, `unstable` gives the answers marked "today".
`main` (release 1.7.126) has none of it: there a bare field name is the selector, and refused (`check/type-mismatch` or `check/ambiguous-identifier`), except in a computed field (B10).

A rule is often about one record, and every read of a field names the record again.
Field opening lets it leave the record off: in a rule with the input `i IS AN Incident`, `loss` means `i's loss`.
The rule then reads as the text it encodes, and means the same.

Figure 1, before; both builds answer `TRUE` for its example.

```l4
GIVEN i IS AN Incident
GIVETH A BOOLEAN
i `is a personal data breach` MEANS
            i's `a breach of security`
    AND     "leading to the"
        ..         i's accidental
                OR i's unlawful
            ...      i's destruction
                  .. i's loss
                  OR i's alteration
        OR         i's unauthorised
            ...    i's `disclosure of`
                OR i's `access to`
```

After; `unstable` answers `TRUE`; `main` gives `check/type-mismatch` at each bare field.

```l4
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

- B1. In a rule whose input is written with a record type (`GIVEN i IS AN Incident`), a field of that record read by its bare name is that input's field.
  The record may be declared above the rule, below it, or in an import.
  Every check, evaluation, analysis and export sees `i's loss`; diagnostics point at the bare name.
- B2. Nothing else opens, and a field name there is its selector, as on `main` (`check/type-mismatch`): an input with no written type; an input typed by a record synonym or a type parameter; a lambda's input; a `LIST OF` or `MAYBE` record; anything inside a regulative (`PARTY … MUST …`) or an event (`PARTY … DOES … AT …`).
  The `IF` in front of a regulative opens, as do the inputs of the constructor `EVENT` applied as a function; a directive has no inputs to open.
- B3. Opening is lexical: a rule written in another's `WHERE` sees the fields the enclosing rule opens; a rule that is called never sees its caller's.
- B4. Only a name read as a value opens: alone, as an input of a call or operator, before `'s` (`home's street`), or after `WITH … IS`.
  A name applied to inputs, a word of a mixfix rule, a label after `'s` and a field name of a `WITH` are as on `main`: `` `damage` (`damage` TIMES 2) `` applies a rule `damage` to twice the field.
- B5. Inside one rule, what the rule binds comes first, silently: a local, lambda input or pattern variable, then the rule's own name and inputs (`amount's amount` with `GIVEN amount IS A Money`), then the fields its inputs open.
  An inner rule's field also beats a same-named field that an enclosing rule opens.
- B6. A bare read of a field name that two inputs of one rule both open is refused: `check/opened-field-collision-at-read` at the read, `check/opened-field-collision-at-opening` at the later input.
- B7. Where the name could also be something from outside the rule (a constructor, definition, selector or rule, or an enclosing rule's input or local) and only one of the two fits the place, it is that one: `sum (map age ps)` takes the selector.
  Today: the field whatever the types, so these are refused (`check/type-mismatch`), with `lint/opened-field-shadows-definition` beside a constructor or a definition without inputs.
- B8. Where both fit, the read is refused by an error that names both and says to write `c's rate` or rename one: `rate MEANS 7` beside a field `rate`, above the rule, below it or imported; an enclosing rule's input `age` beside an inner rule's field `age`.
  Today: the field (20; 40), with the warning beside a definition, silently beside an input; with the definition below, `check/ambiguous-identifier` (#1569).
- B9. A bare read is refused, never answered from another thing, where the input's name, looked up at the read, does not find the input.
  The code is `check/ambiguous-identifier` where the lookup finds both (a `WHERE` local named like the input), `check/opened-field-captured` where it takes the nearer (under a heading, on `unstable`).
- B10. A computed field reads its siblings bare by these rules, unlike `main`, where every sibling name is the sibling: with `age` 50, `f 3 WHERE f age MEANS age >= 18` is `FALSE` (`main`: `TRUE`), and beside a rule `double`, `double 3` is 6 (`main`: `check/unreadable-phrase`).
  A sibling beside a same-named definition is refused (B8); both builds read the sibling today.

When `main` has section `GIVEN`s, their inputs and fields come from outside the rule; the table of 2026-12-29 did not show them.

### Who decided, and what it needs

Meng ruled B7 and B8 on 2026-12-29, answering "Yes" to whether, when a bare name could mean two things, L4 should "take the only meaning that fits, and otherwise stop and ask the author", on `unstable` and for `main`; his table showed `rate MEANS 7` and an enclosing rule's input.
It reverses R5 where the field won, and goes the way of his ruling on #1505 (2026-12-28) that B9 is an error: "yes, 1505 should error on shadowing / name collisions".
Meng ruled R5 on 2026-09-04 ([IMPLICIT-PROPS-DESIGN §11.7](../todo/IMPLICIT-PROPS-DESIGN.md), marked accept; no words of his are recorded): opening is lexical (B1, B3), "Rank, innermost first" (B5), a collision is "an error at the read naming both records and at the declaration that opens the second" (B6), and "`r's f` is always available".
The build gives B6's second error only beside a bare read; that narrowing is not ruled.
Chosen 2026-12-29; not ruled: B5 (a rule's own input named like a field is the input, as today, and so for its locals and an inner rule's field), and #1567 where both fit.
Chosen when it was built; not ruled: B2, B4, B10 and the messages.

It needs nothing `main` lacks (not section `GIVEN`, `WHOSE` or `TYPICALLY`); B7 and B8 make the choice the checker's, by type.

### What it touches: questions to ask

- Checker: does the answer stay the same when declarations are reordered or imported (#1568 and #1569 are faults of that kind)?
- Printer: does a printed rule give the same answer? `unstable`'s `l4 batch` and REPL run the print.
- `prove`, `coverage`, `verify`, `lts`, ladder, query plan, exports: is a bare read the same condition and input as `r's f`, and may its label say `person's bankrupt`, as on `unstable`?
- Editor: hover, go to definition, find references (on `unstable` they miss an input's bare reads).

### Known faults

- B7 and B8 have not landed on `unstable`; #1530 (open) is their constructor half.
  By `l4 check` on 2026-12-29, of the 12,626 files of `main` and Commons, `unstable` refuses 8 (one encoding) that B7 loads with `main`'s answer, and B8 refuses none that both load; enclosing inputs were not searched.
- #1567 (open), outside field opening: a `WHERE` local or an input takes a name from a constructor where only the constructor fits; the ruling says the constructor, and where both fit the nearer name wins (chosen 2026-12-29; not ruled).
- #1569 (open), on both builds: `c's rate` is ambiguous where a definition `rate` comes later in the file.

Accidents not to copy: rewriting by spelling before the check (a record table, a list of names a field may shadow, a B9 check after the fact that refuses three correct shapes); one source range for projection, record and label, so go to definition reaches only the field; two placeholder nodes for colouring.

### Tests to take

Self-contained, under `jl4/examples/`:

- `ok/field-opening-applied-head.l4` (B4), `ok/field-opening-computed.l4` (B10).
- `not-ok/tc/field-captured-by-twin-input.l4` (B9, under a heading).
- `lsp/semantic-tokens/field-opening.l4` and its golden; the `bare-opened-field` hover position in `jl4/tests/Hover.hs`.

These need their section `GIVEN`s cut: `ok/field-opening.l4`, `ok/field-opening-not-captured.l4`, `not-ok/tc/field-opening-collision.l4`, `not-ok/tc/field-captured-by-nearer-name.l4`, and `doc/reference/syntax/field-opening-example.l4`.
Not `field-captured-after-collision.l4` or `field-captured-more-shapes.l4` (all section `GIVEN`s), nor `relational/field-opening.l4`.
Tests per rule (`B1-…` to `B10-…`), run on both builds, are kept outside this repository; where `unstable` does not yet give the ruled answer, it is a comment, not an `#ASSERT`.

## The design record

The reasons are in [IMPLICIT-PROPS-DESIGN.md](../todo/IMPLICIT-PROPS-DESIGN.md): §11.7 (R5, the ruling), §11.7.1 (the build of 2026-09-16 and its review) and §11.7.2 (names written in a row, 2026-12-22); in #1505 (B9); and in #1530 (its options A, B and C, of which the ruling is C, with the enclosing input added).
Where they differ from _What is built_, this page is right.
What in them no longer holds:

- R5's rank where a field outranks a meaning from outside the rule, and §11.7.1's "the tier is still unruled": reversed by B7 and B8.
- §11.7.1, "it is produced before the checker runs": since §11.7.2 the checker decides a name written in a row with others, and B7 and B8 need the checker.
- §11.7.1, a `WHERE` or `LET` local and a rule's own input of one name are an ambiguity "today": on `unstable`, under a heading, `applicant's bankrupt` beside `WHERE applicant MEANS …` reads the local with no message; at the top of the file, and on `main` in both places, it is `check/ambiguous-identifier`.
- §11.7 has no record of B9: `check/opened-field-captured` and the ruling of 2026-12-28 are in #1505 and on the reference page only.
- §11.7.1 found in September 2026, on 681 files, no bare read where a field outranks a constructor or definition; on 2026-12-29, 8 Commons files are refused for it (#1530).
- Its citations of source lines (`Desugar.hs:334-437`, `Types.hs:1480-1486` and others) are of September 2026 and no longer point at what they name.

In `doc/reference/syntax/field-opening.md`:

- "When a name is bound twice", where rungs 3 and 5 outrank rung 6, and "The file still checks and still means what the rank says it means": B7 and B8 replace them for a meaning from outside the rule.
- "turned into `person's bankrupt` before anything else looks at it": a name written in a row with others is decided by the checker (B4).
- "a function or a rule that happens to share a field's name is still called, not projected": passed as a value, it is the field today, and the file is refused; under B7 it is the function.
- "Nothing inside … an `EVENT` … opens": the inputs of the constructor `EVENT`, applied as a function, open; only the event expression `PARTY … DOES … AT …` does not.
