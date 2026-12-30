# Bullets, `@modals` and `@nonassertable`

## What is built

Checked against `unstable` 3e958e4345 on 2026-12-29: its code and fixtures (under `jl4/examples/`), and runs of an `l4` built from it.
"`main`" is release 1.7.126, run on the same files.
It has none of the three: a `•` or an `@` line of these names is a `parse/syntax-error`.
None of the three needs anything that `main` lacks.

### Lists as bullets

A list can be written with one item to a line, each behind a `•`.
It is the same list as `LIST 2, 3`.

```l4
primes MEANS
  • 2
  • 1 PLUS
      2

#EVAL primes    -- LIST 2, 3
```

- B1. A `•`, a space, and an item that begins on the same line; the next `•` stands in the same column.
  The first may follow `MEANS` on its line.
  Refused: `•1` and a `•` with nothing after it (`parse/syntax-error`), a second `•` on the line (`parse/unexpected-bullet`), a comma (`parse/unexpected-comma`).
- B2. The item goes on over every line that starts right of its `•`.
  A line in the `•`'s own column is outside: `FOLLOWED BY …` there takes the whole list.
- B3. One bullet is a list of one.
  For an empty list, write `EMPTY`.
- B4. No other sign is read, such as `-`, `*` or `·`.
- B5. Bullets below a call are its input, in the column of its first word or right of it.
  So below `total MEANS sum` they stand under `sum`, or `sum` gets its own line.
  After `OF` they stand right of the call's first word, with a comma between two blocks; in a `WITH`, right of the field's name.
- B6. Bullets in another column than those above are a new input.
  They go to the last part of the item just above, if it begins with a name that stands in their column or left of it; if not, to the call around, on the same terms.
  With neither, `parse/unexpected-bullet`.

  ```l4
  IMPORT prelude

  one MEANS 1

  joined MEANS
    append
        • 2
        • one
      • 3

  #EVAL joined    -- LIST 2, 1, 3

  DECLARE Item HAS text IS A STRING, parts IS A LIST OF Item

  deed MEANS
    Item "Deed"
      • Item "Parties" EMPTY
      • Item "Terms"
        • Item "Rent" EMPTY
      • Item "Signatures" EMPTY
  ```

  With its `•` under the `o` of `one`, 3 would be an input of `one`: `check/not-a-function`.
  So a second block is safest to the left.
  A number, a text, a field, `(1 PLUS 1)` and a call with `OF` or `WITH` take none.
  A list inside a list is `• • 1`.

- B7. The call must begin with a name: ``2 `is one of` `` with bullets below is refused, and reads with the bullets in brackets.
- B8. `LIST` with bullets below it is a list that holds one list, and says so: `lint/list-of-bullets`, a warning that gives the bullets in brackets, without `LIST` (#1603; decided by Claude 2026-12-30, pending Meng's review).
  The other reading, the bullets as the plain list, would change `count` of such a list from 1 to 2, and is Meng's to rule.

Nobody is named for these rules; `-` was tried first, and dropped because it also subtracts.

Tests: `jl4-core/test/BulletParserSpec.hs`; `ok/bullet-list-dot.l4`, whose last two examples need the library `hierarchy`, which `main` lacks.

### `@modals`: the words for must, must not, may and shall

One line chooses the words that `l4 render` and `l4 nlg` print for the four modals.
No answer changes.

```l4
@modals must=shall must-not="shall not" may=can shall=will

DECLARE Party IS ONE OF Tenant, Landlord
DECLARE Act IS ONE OF `pay the rent`, `post a notice`

GIVETH A DEONTIC Party Act
`the rent duty` MEANS
  PARTY Tenant MUST `pay the rent` WITHIN 7
  LEST PARTY Landlord MAY `post a notice`
```

`l4 render --format text`: "The rent duty provides that Tenant shall pay the rent within 7. Failing that, Landlord can post a notice."
On `main`, without the line: "must" and "may".

- B1. The slot `shall` is for a rule written with `DO`, and `must-not` for `MUST NOT` and `SHANT`.
  A slot left out keeps its word: must, must not, may, shall (in `l4 nlg`, do).
- B2. A word is made of letters, hyphens and apostrophes, 40 characters at most; several words stand in double quotes.
- B3. The line may stand anywhere in the file.
  Of two lines, the later wins each slot that both name.
- B4. A line with anything unreadable in it, such as `do=will`, a slot twice, or no pair, is ignored whole, with a warning that has no code.
- B5. Only the line of the file being rendered counts, also for imported rules (`--include-imports`); an imported file's own line is set aside without a word.
- B6. Two modals may get one word, or each other's, without a warning.
- B7. In `--format json`, `modal` stays as it was, and `modalWord` and `modalSetting` are added.
- B8. A contract written as an input, `wrapped (PARTY Ann MUST pay)`, prints the default words.

Meng ruled on 2026-12-19 that the words come from a setting in the source, once per file, leaving room for drafting styles kept outside it (not built).
The rest is Claude's, pending his review.

Tests: `legal/modal-words-chosen.l4`, and the examples on `@modals` in `jl4/tests-cli/Main.hs`.

### `@nonassertable`: a step that a request may not assert

Only the mark is built, and nothing acts on it.
The plan: a request may state the result of a named step, not only the inputs, and this mark closes a step to that.

```l4
@nonassertable
GIVEN act IS A BOOLEAN, intent IS A BOOLEAN
GIVETH A BOOLEAN
`made out` act intent MEANS act AND intent

@export
GIVEN act IS A BOOLEAN, intent IS A BOOLEAN
GIVETH A STRING
verdict act intent MEANS
  IF `made out` act intent THEN "guilty" ELSE "not guilty"
```

- B1. What such a request gets now, for `{"act": false, "intent": true, "made out": true}`: `l4 batch` answers "not guilty", with the mark or without it.
  `unstable` adds the warning "Unknown field 'made out'", and with `--presumption hard` the row is an error; `main` says nothing.
- B2. The mark stands above the definition: above its `GIVEN`, its `GIVETH` or the line that names it, or first on that line.
  At the end of the `GIVETH` line it counts too, without a message.
  Words after it are a parse error; a comment is not.
- B3. On an input or a field, at the end of a `GIVEN` line, or above a `DECLARE`, an `ASSUME`, a heading, an `IMPORT` or a directive: `check/nonassertable-on-non-definition`.
- B4. Ignored with a warning:
  after a definition, on its last line (`lint/nonassertable-same-line`, or the next code if nothing follows in the file);
  inside a body, above a definition in a `WHERE` or a `LET`, above a second clause, or below the last definition (`lint/nonassertable-not-attached`);
  one of two marks (`lint/nonassertable-superseded`).

Not built: asserting a step, refusing one that is marked, the list `asserted` in the answer, and the mark in a `WHERE`.
Until the first exists on `main`, the mark is of no use there.

Meng chose the word and the plan on 2026-10-09; the record marks where the mark may stand as assumed.

Tests: `jl4-core/test/NonassertableSpec.hs`; `ok/nonassertable-basic.l4` needs a section `GIVEN`, and `not-ok/tc/nonassertable-on-input.l4` does not.

### What they touch

- Bullets: does `l4 format` keep each `•`, and can `l4 batch`, which prints the module and reads it again, still read them?
- `@modals` and `@nonassertable`: does `l4 format` keep the line?

## The design record

- Bullets: none, but for `doc/reference/syntax/README.md`, "Lists".
- `@modals`: `specs/todo/NLG-TNR-ROUNDTRIP-SPEC.md` §2.8, "The interim step".
  For the user, and in more detail than here: `doc/reference/syntax/modals.md`.
- `@nonassertable`: `specs/todo/presumption-assertion/CONTRACT.md`, §6 for the mark, and the rest for what is not built.
