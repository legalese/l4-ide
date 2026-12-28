# Field opening: reading a record's fields by name

Inside a rule whose input is a record, the record's fields can be read by
their **bare names**. `person's `bankrupt``still works;`bankrupt` on its own
now means the same thing.

A rule is told some facts about the case in front of it (its **"inputs"**, the
names listed after `GIVEN`). Often one of those inputs is a record — a
`Person`, an `Applicant`, an `Issuer` — and the rule is really about the
record's fields. Until now every read had to say whose field it was:

```l4
GIVEN person IS A Person
GIVETH A BOOLEAN
DECIDE `is eligible` IF
        person's `the age` >= 21
    AND NOT person's `bankrupt`
```

Because the rule has exactly one `Person`, the `person's` in front of every
field says nothing the reader did not already know. So it may be left off:

```l4
GIVEN person IS A Person
GIVETH A BOOLEAN
DECIDE `is eligible` IF
        `the age` >= 21
    AND NOT `bankrupt`
```

The two rules are the same rule. Behind the scenes the bare `bankrupt` is
turned into `person's `bankrupt`` before anything else looks at it, so every
check, every evaluation, every export and every generated document sees the
spelled-out form and answers the same. What a diagnostic points at is the
bare name you actually wrote, not the projection you did not.

The full example is [field-opening-example.l4](field-opening-example.l4).

## Which inputs open

Any input declared **with a record type** — in the rule's own `GIVEN`, or in a
[section `GIVEN`](section-given.md) that the rule sits under:

```l4
§ `Applicant checks`
    GIVEN applicant IS A Person

GIVETH A BOOLEAN
DECIDE `applicant is solvent` IF NOT `bankrupt`      -- applicant's `bankrupt`
```

A rule under that heading that reads `bankrupt` reads the section's
`applicant`, and takes `applicant` as an input exactly as if it had written
`applicant's `bankrupt``— the caller supplies it with`WITH applicant IS ...`
as usual.

Records declared in an imported module open too: a rule with
`GIVEN d IS A Dictionary NUMBER STRING` can read the prelude's `contents`
bare.

## Which inputs do not

- **An input written without a type** (`GIVEN x`, or a parameter that appears
  only in the head, `f p MEANS ...`) does not open. L4 works its type out later;
  field opening needs it up front. Write the type, or write `p's f`.
- **A synonym for a record** does not open. If `DECLARE Outline IS A RoseTree
OF Item`, an input `c IS AN Outline` does not put `RoseTree`'s fields in
  scope. Write `c's value`.
- **Inputs of a `FUNCTION ... YIELD` lambda** do not open. The lambda's
  parameters are ordinary names inside it, nothing more.
- **Lists, `MAYBE`s and other wrappers** do not open. `GIVEN ps IS A LIST OF
Person` puts no `Person` field in scope, because there is no one person to
  read it from.
- **An input written at a type of the rule's own** (`GIVEN T IS A TYPE, x IS A
T`) does not open, even where a record happens to be spelled `T` as well. `T`
  there is a stand-in for whatever type the caller passes, not that record.
- **Nothing inside a regulative, an `EVENT` or an inert element opens.** In a
  `PARTY ... MUST ...` rule, a bare name is read as it always was — write
  `gr's f` there. The boundary is the regulative itself: an `IF` guard wrapped
  around one is ordinary rule body and does open.
- **A `#EVAL` or `#ASSERT` body does not open a section input's fields.** A
  directive is not a rule. Call the rule and supply the input at `WITH`:

  ```l4
  #EVAL `plus one` WITH applicant IS (Person WITH `the age` IS 5)
  ```

  A bare field name written directly in a directive is the selector, and
  evaluates to a function rather than to a number.

## A rule never sees its caller's fields

Opening is **lexical**: it reaches exactly the body that declares the input —
including that body's `WHERE` and `LET` locals — and nothing it calls. A rule
called from `is eligible` does not inherit `person`; it declares its own
input, and opens that:

```l4
GIVEN p IS A Person
GIVETH A BOOLEAN
DECIDE `over 18` IF `the age` > 18          -- p's `the age`, never the caller's
```

## When two inputs share a field name

If a rule has two record inputs and both records have a field called `name`,
a bare `name` could mean either. That is an error, reported twice — at the
read, and at the second input that opened the name — and the fix is to say
which:

```
Two inputs of this rule have a field named

  `name`

so on its own the name could belong to either:

  buyer's name      (buyer IS A Buyer, declared at contract.l4:13:7-12)
  seller's name     (seller IS A Seller, declared at contract.l4:14:7-13)

Write the one you mean with its input in front, as shown.
```

The two inputs need not be on the same `GIVEN` line. **Every heading a rule
sits under contributes to one and the same rung**, so a `§§` inside a `§` that
opens a name the outer heading already opened is this same error, not a quiet
win for the inner one.

Two inputs that merely _share_ a field name are fine. The prelude itself
declares `dict1 IS A Dictionary k v, dict2 IS A Dictionary k v` and reads
`dict1's contents`; nothing is reported until a body reads the shared name
bare. This is also why the same-typed pair — `GIVEN a IS A Vector, b IS A
Vector` — is not refused at the declaration: it is only the bare read that has
no answer.

## When a name is bound twice

A bare name is resolved **from the inside out**, and the first thing that
binds it wins:

1. a `WHERE` or `LET` local of the body;
2. the rule's own name and its own inputs, by name — so `GIVEN amount IS A
Money` reads `amount` as the input, and `amount's amount` as its field;
3. the fields opened from the rule's own record inputs;
4. the section's inputs, by name;
5. the fields opened from the record inputs of every heading the rule sits
   under — all of them one rung, so two headings that open a name collide
   rather than the inner one winning;
6. everything else — top-level definitions, constructors, and the record
   selectors themselves.

A bare field name is the read of a field of an input, so it is `applicant's bankrupt` underneath, and the `applicant` in it is found like any other name: by its spelling and its type, nearest first.
If what is found is not the input, the read takes the field of that other thing, and the input's is not read.
That is an error, `check/opened-field-captured`, which says where the thing it found is declared.
The other thing can be a `WHERE` or `LET` local, a lambda input or a pattern variable of that name, an input of that name on a rule written inside this one, a definition of that name in a section nearer than the one that declares the input, or a thing that answers to the name as an alias.
A constructor does not take the read, and neither does a thing of another type that is nearer than a rule's own input, or a definition of another type in a nearer section.
A `WHERE`, `LET`, lambda or pattern local is found first whatever its type, so against a section input a local of another type takes the read, and the type error that follows is reported as well.
Give the two different names.
Where two sections declare the same input, the collision error above already reports the read, and this error says nothing more.

Three shapes that are correct are refused as well, because the check cannot tell them from a capture, and each takes one rename: a lambda whose input has the same name and type as a section input; a pattern variable that is bound to the input itself; and a rule head that names the input as a parameter without a `GIVEN` for it, where the answer is the argument's, as the author meant.
(`LET applicant BE applicant` was never accepted: it is the ambiguity error `check/ambiguous-identifier`, and this error comes in addition.)
The message says to give the two different names.

Rung 6 is where the surprises live, and two of them are worth knowing.

A field opened from a rule's own input **silently** beats a same-named section
input, and a same-named field opened from one: the rule you are reading is the
rule that wins, and nothing is reported.

A field that outranks a same-named **top-level definition or constructor** —
rung 6 losing to rung 3 or 5 — is reported as a warning, naming both and
showing you the `r's f` that says the same thing out loud. The file still
checks and still means what the rank says it means; the warning is there
because "the record's field" and "the constant you defined upstairs" are too
easy to confuse to decide silently.

The rest of opening is loud: a collision is an error, and a field read where
its type does not fit is the ordinary type error, anchored at the bare read.

Only a name read as a value is affected: a name on its own, or an input of a call, as `age` is in ``age `at least` 18``.
A name that the line applies to the items after it — `f x`, `f OF x`, `` `band width` applicant `` — or uses as a word of a rule, as `plus` is in ``width `plus` 2``, is left exactly as it was, so a function or a rule that happens to share a field's name is still called, not projected.
With a rule `` `damage` `` on numbers, and an input whose record has a field `` `damage` ``, the line `` `damage` (`damage` TIMES 2) `` applies the rule to twice the field: the first `` `damage` `` is the rule, the second the field.
The label of a projection (`x's f`) and the field names in a `WITH`
construction (`Person WITH `the age` IS 30`) are likewise untouched.

## Computed fields use the same rule

A [computed field](../types/DECLARE.md) inside a `DECLARE` — a field written
with a `MEANS` clause:

```l4
DECLARE Person HAS
    `the age` IS A NUMBER
    adult     IS A BOOLEAN MEANS `the age` >= 18
```

— has always read its sibling fields bare. It is the same mechanism: the
computed field is a rule whose one input is the record, and that input opens.
So a sibling's name that the line applies, or uses as a word of a rule, is the name in scope there too.
With a rule `double` on numbers and a field `double` beside it, `quad IS A NUMBER MEANS double 3` calls the rule, and `half IS A NUMBER MEANS double / 2` reads the field.

That one input is **all** it opens. A `DECLARE` is not a rule sitting under a
section heading, so a [section `GIVEN`](section-given.md) above the `DECLARE`
puts nothing in scope inside a computed field. A bare name there that is not a
sibling field means what it meant before — a top-level definition, say.

## See also

- [GIVEN](../functions/GIVEN.md) — declaring a rule's inputs.
- [The section `GIVEN`](section-given.md) — one input for a whole section.
- [DECLARE](../types/DECLARE.md) — records, and computed fields.
- [`'s` (the genitive)](README.md) — the spelled-out form, `person's `bankrupt``.
