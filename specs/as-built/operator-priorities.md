# Priorities for an author's own operators

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures (under `jl4/examples/`), and runs of an `l4` built from it.
"`main`" is release 1.7.126, run on the same files.
There, two of an author's operators in a row need brackets (`check/ambiguous-phrase`), and `@infixl` is a `parse/syntax-error`.

A line above the definition gives an operator a priority and a direction, so a chain needs no brackets.

```l4
@infixl 6
GIVEN p IS A NUMBER, q IS A NUMBER
p `less` q MEANS p MINUS q

@infixl 7
GIVEN p IS A NUMBER, q IS A NUMBER
p `times` q MEANS p TIMES q

#EVAL 10 `less` 2 `less` 3     -- 5
#EVAL 10 `less` 2 `times` 3    -- 4
```

### The rules

- B1. The operator with the higher number takes its inputs first.
  At one number, `@infixl` groups from the left, `@infixr` from the right, and any other two, `@infix` twice too, are refused (`check/fixity-reassociation-clash`).
- B2. The number is 1 to 9, with nothing after it, not even a comment (`check/fixity-annotation-malformed`).
- B3. A chain with an undeclared operator in it is refused, as on `main`.
  Types never choose between groupings.
- B4. Beside a built-in operator the author's own always takes its inputs first, as on `main`: ``10 TIMES 5 `less` 3`` is 20, also under `@infixl 1`.
- B5. Over several lines the layout decides before the numbers, as for built-in operators: the one further right first, and in one column the numbers (`ok/fixity-layout.l4`).

  ```l4
  10 `less` 2      -- 24
  `times` 3

  10               -- 4
  `less` 2
  `times` 3
  ```

  A line may not begin with an author's operator left of its chain's first input; after `10 PLUS 5` that is the 5 (`parse/unexpected-identifier`, as on `main`).

- B6. The priority holds through `IMPORT`, also at second hand, and above the definition too.
- B7. Two operators of one name, for different types, must declare alike, or a chain is refused (`check/fixity-conflict`); if only one declares, B3 applies.
- B8. The line is for ``a `op` b MEANS`` and ``DECIDE a `op` b``, with two inputs.
  It stands above the `GIVEN`; `@desc` and lines of comment may come between.
  Above another shape of definition it is ignored with `lint/fixity-ignored-non-binary`; below the `GIVEN`, in a `WHERE` or above a directive, with `lint/fixity-not-attached`.
- B9. Where a rule of another shape, such as `_ op _ and _`, shares a word with a declared operator, and all its words are in the chain, the chain is read as if undeclared (`not-ok/tc/fixity-nary-guard.l4`).

### Who decided, and what it needs

Meng allowed this as an experiment on 2026-07-18, and ruled on 2026-12-22 that it stays.
The record names nobody for the rules.
It needs nothing that `main` lacks; [sets](sets.md) use it.

### What it touches

Printer: ours drops the `@infixl` line and, for `l4 batch`, prints the grouping as brackets.

### Known faults

- In B7 an operator of that name in another section counts too, though in brackets each call takes its own section's (legalese/l4-ide#1592).
- In a `WHERE`, the warning says to put the line where it already is (#1593).
- A chain costs time by the cube of its length (#1235).

### Tests to take

`ok/fixity-*.l4` and `not-ok/tc/fixity-*.l4` need nothing else that `main` lacks; `ok/fixity-layout.l4` also draws `lint/arithmetic-layout-changed`, which `main` does not have.

## The design record

`specs/todo/SET-OPERATORS-SPEC.md`: §13, §15 (a fault, since mended), and the first box.
No longer true there: that the checker regroups a flat chain (see B5).
For the user: `doc/reference/syntax/README.md`.
