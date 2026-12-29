# What a `CONSIDER` must cover, and `@nonexhaustive`

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures, and runs of an `l4` built from it.
`main` (run: release 1.7.126) has the warning for types declared in the same file, `BOOLEAN`, numbers and text.
It says nothing where the type comes from another file, or where a case of a `MAYBE`, `EITHER` or `LIST` itself is left out, or a number inside one.
It has no `@nonexhaustive` and no B7, and calls needed branches unneeded in `pattern-sibling-just` and `pattern-nested-list-sibling`.

Keep what `main` does better (`specs/todo/MAIN-MERGE-OWED.md`, A3), and not our goldens:

- over an `EVENT` it asks for a `WAITUNTIL` too;
- the error for a missing case shows the value as written (ours: `Pair OF &0@…`), and speaks of a warning only "if" there is one;
- reading a field that a value lacks names the field (`eval/missing-field`); ours says that a `CONSIDER` was reached.

L4 lists the cases that a rule leaves out, and an author can say that they are left out on purpose.

```l4
DECLARE Colour IS ONE OF Red, Green, Blue

@nonexhaustive the shop sells no blue
GIVEN c IS A Colour
GIVETH A NUMBER
price c MEANS
  CONSIDER c
  WHEN Red THEN 5
  WHEN Green THEN 6
```

Without the second line: "The following branches still need to be considered: `WHEN Blue THEN`".

### The rules

- B1. `lint/non-exhaustive-match`: a `CONSIDER`, anywhere, that leaves a case open; the missing branches are listed, ready to paste.
  For clauses it is `lint/non-exhaustive-clauses` (on `main` too).
- B2. It covers every `IS ONE OF`, record, `BOOLEAN`, `MAYBE`, `EITHER`, `LIST` and `EVENT`, under another name too, and from any file (no fixture has one).
- B3. Cases are followed inside cases: `WHEN Pair TRUE TRUE` and `WHEN Pair FALSE x` leave `WHEN Pair TRUE FALSE`.
- B4. Numbers, text and dates have no last case, so the branch asked for is `OTHERWISE`.
  A branch that is a name does as well, even one that the file defines: `WHEN limit` takes every number, `WHEN EXACTLY limit` compares.
- B5. `EXACTLY` of anything but a literal or a case without fields: over numbers, text and dates that branch counts for nothing; over other types the whole check is silent.
  So it is over a `DEONTIC`, and past a size limit (or the list is cut).
- B6. `lint/redundant-branch`: a branch that nothing can reach (for clauses `lint/unreachable-clause`), except an `OTHERWISE` after a full list.
- B7. `lint/suspicious-binder-pattern`, Information: the whole branch is a new name close to a case that no other branch names: `WHEN Gren` for `Green`.
  Close is one letter more, less or changed, or two neighbours swapped; under four letters, only a difference of capitals.
- B8. None of these stops a check, run, batch or deployment.
  Reaching a missing case ends that `#EVAL` in the error `eval/non-exhaustive-patterns`, and `l4 batch` at that row, without `--continue-on-error`.
- B9. `@nonexhaustive`, on a line above the rule's `GIVEN`, silences B1 for that rule, its clauses and its `WHERE`; above a definition in a `WHERE`, for that one.
  It does not silence B6; its words are optional.

### Who decided, what it needs and touches

On 2026-09-06 Meng accepted that B1 become an error, subject to a scan of the rules already deployed.
Neither is done; ask him.
For the rest nobody is named.
It needs nothing that `main` lacks.

Does `export dmn` say that a rule is partial? Ours does, marked or not.
A warning inside one reading of an ambiguous name must not make L4 reject that reading (`DisambiguationWarningsSpec.hs`).

### Known faults

All in silence (legalese/l4-ide#1581):

- With `@export` on the line above `@nonexhaustive`, the rule is not published; with it below, the warning stays.
  On one line, `@export nonexhaustive the price`, both work.
- Below the `GIVEN`, or on a rule that covers everything, the mark does nothing.

### Tests to take

In `jl4/examples/ok/`, self-contained: `nonexhaustive-decorator` (and `-control`), `consider-nonexhaustive-boolean`, `-maybe`, `-in-where`, `pattern-nested-maybe-partial`, `pattern-sibling-just`, `pattern-nested-list-sibling`, `consider-numbers-and-text`, `consider-redundant-catch-all`, `typo-binder-*`, `pattern-matching-partial-nonexhaustive`.
`pattern-nested-multibranch-partial` does not finish on `main` (legalese/l4-ide#1586).

## The design record

`specs/todo/consider-exhaustiveness-scope-hardening.md` has the ruling (D7.4) and the reasons; `-builtin-containers.md` and `-imported-enums.md` are its parts.
