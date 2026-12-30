# Sets

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: that commit's code and fixtures, and runs of an `l4` built from it.
`main` (release 1.7.126) has none of it: `SET`, `UNION` and the rest are unknown names (`check/unknown-identifier`).

"Residents of New York and New Jersey may apply" means those of either state: this "and" joins groups, not conditions.
A set is a group in which order and repeats do not count.

```l4
IMPORT prelude

GIVEN who IS A STRING
GIVETH A BOOLEAN
DECIDE `may apply` IF who `is in` (`new yorkers` UNION `new jerseyans`)

`new yorkers`   MEANS SET OF "alice", "bob"
`new jerseyans` MEANS SET OF "carol", "dan"

#EVAL `may apply` "carol"    -- TRUE
```

It is a section of the prelude, `Sets`, written in L4, and one rule of the checker, B2.
On `main` that section, in a file of its own and without its three `@infixl` lines, checks as it is, and `ok/set-operators.l4`, `ok/set-operators-overloads.l4` and `ok/set-operators-nested.l4`, importing it, give the same answers.

### The rules

Fixtures are under `jl4/examples/`.

- B1. `SET OF a` is a record with one field, `elements`, a list of any one type.
  `setFromList` makes one from a list and drops repeats.
- B2. `SET OF 1, 2` makes a list of its inputs, if there are two or more.
  One input must itself be the list:

  | Written                        | Result                                                        |
  | ------------------------------ | ------------------------------------------------------------- |
  | `SET OF "carol"`               | refused, `check/type-mismatch`                                |
  | `SET OF LIST "carol"`          | the set of "carol"                                            |
  | `SET OF (LIST 1, 2)`           | the set of 1 and 2                                            |
  | `SET OF (LIST 1, 2), (LIST 3)` | a set of two lists                                            |
  | `SET OF 1, "a"`                | refused, `check/type-mismatch`                                |
  | `SET OF 1, 2 UNION t`          | refused, `check/type-mismatch`; write `(SET OF 1, 2) UNION t` |

  This holds for every constructor whose only field is a list, so `Team OF "a", "b"` too, and only where the call would not check otherwise (`ok/variadic-construction.l4`).
  It does not hold for a function, nor for a field whose list type goes by another name (`check/wrong-argument-count`; `not-ok/tc/variadic-construction-limits.l4`).

- B3. The operations, with s = {1, 2} and t = {2, 3}:

  | Written                                             | Result    |
  | --------------------------------------------------- | --------- |
  | `s UNION t`, `s PLUS t`, `s + t`                    | 1, 2, 3   |
  | `s INTERSECT t`                                     | 2         |
  | `s WITHOUT t`, ``s `LESS` t``, `s MINUS t`, `s - t` | 1         |
  | ``2 `is in` s``                                     | TRUE      |
  | ``s `is subset of` t``                              | FALSE     |
  | `setSize s`, `setToList s`                          | 2, a list |

  A result has the left set's elements in their order, then what the right one adds.

- B4. Two sets are equal when each has every element of the other, by `` `set equals` ``.
  `EQUALS` between two sets is refused (`check/ambiguous-identifier`; `not-ok/tc/set-equals-ambiguous.l4`): the prelude adds one for sets, and the checker does not choose between it and the general one, which would compare the lists.
  Inside something, sets compare as lists, without a message: two records, lists, `MAYBE`s or outer sets that hold {1, 2} and {2, 1} are not equal (`ok/set-operators-nested.l4`); nor are the two sets themselves in a rule whose inputs are of any type.
- B5. An element that is there twice counts once in B3 and B4.
  `SET OF 1, 1, 2` keeps both in `elements`, and prints them.
- B6. `AND` and `OR` between two sets are refused (`check/type-mismatch`; `not-ok/tc/set-and-unoverloaded.l4`).
  The "and" of the example is `UNION`; `INTERSECT` gives those in both, as ``who `is in` s AND who `is in` t`` does.
- B7. `emptySet` fits any type of element, and is a subset of every set.
  A name given to it with no `GIVETH` has the type of its first use: after `none MEANS emptySet` and `none UNION (SET OF 1, 2)`, a use with strings is refused (`check/type-mismatch`), as for `EMPTY`.
- B8. With [priorities](operator-priorities.md), `INTERSECT` is 7, `UNION` and `WITHOUT` are 6, from the left: `a UNION b INTERSECT c` is `a UNION (b INTERSECT c)`.
  `` `is in` ``, `` `is subset of` ``, `` `set equals` `` and `` `LESS` `` have none, so ``1 `is in` a UNION b`` is refused (`check/ambiguous-phrase`).
- B9. Also refused: a list where a set is wanted, sets of different types, `TIMES` (`check/type-mismatch`), and `AT LEAST` (`check/ambiguous-identifier`).

### Who decided, and what it needs

Meng ruled B2 on 2026-07-18, and B6 on 2026-07-28, because `AND` over sets made checking very slow; that is mended on `unstable`, and not ruled again.
On 2026-07-18 he agreed that a set as a `PARTY` gets no meaning yet; ours accepts one, and compares it as a list.
The record names nobody for the rest; B4's refusal was found in building, and kept.
Not built: a warning that asks which "and" is meant, and `LESS` without backticks.
It needs priorities only for chains without brackets.

### What it touches

- Names, in a file that imports the prelude.
  Its own `SET` is refused at its use only if it takes a type, as ours does (`DECLARE SET OF a`; `check/ambiguous-type`).
  Its own `emptySet` is refused where nothing says which type is wanted (`check/ambiguous-identifier`); its own `` `is in` `` over lists is not.
  Its own `UNION` over lists, without `@infixl 6`, makes every chain with `UNION` and no brackets ambiguous, over sets too (`check/ambiguous-phrase`; B7 of [priorities](operator-priorities.md)).
- `batch`: ours reads a set as `{"elements": [1, 2]}`, refuses `[1, 2]`, and answers `{"SET": {"elements": …}}`.
- `EVERY … IN` wants `setToList s`.

### Known faults

- With the prelude imported, `f x y MEANS x + y` with no types is refused (`check/ambiguous-identifier`), since sets have a `+` too; `main` gives the sum (legalese/l4-ide#1526). `-` and `=` are alike.

### Tests to take

The files named above need nothing else that `main` lacks.
`ok/set-operators-precedence.l4` and one line of `doc/reference/libraries/sets-example.l4` need priorities.

## The design record

`specs/todo/SET-OPERATORS-SPEC.md`: §3 (D1 to D7), §14, §16; what courts have made of "and", §9 to §12.
No longer true there: §3 D4, and §4, for `AND` and `OR`; D6, that `EQUALS` compares sets; the field `contents`, now `elements`.
For the user: `doc/reference/libraries/sets.md`, and the tutorial `sets-and-the-two-ands.md`.
