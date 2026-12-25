# @nlg

`@nlg` gives a definition its wording in natural language.
`l4 render`, `l4 nlg` and the editor read that wording in place of the name.

```l4
GIVEN x IS A NUMBER, y IS A NUMBER
GIVETH A NUMBER
@nlg the greater of %x% and %y%
`the greater of` x y MEANS IF x >= y THEN x ELSE y
```

``#EVAL `the greater of` 3 7`` reads "the greater of 3 and 7".

- **To fix wording in a document:** [Fix wording with @nlg](../../tutorials/natural-language-functions/fix-wording-with-nlg.md)
- **To write rules that read well:** [Make rules read like law](../../tutorials/natural-language-functions/optimising-natural-language-generation.md)
- **Example:** [nlg-mixfix-example.l4](nlg-mixfix-example.l4)

Text in square brackets after a name is a short form: ``DECIDE `the limit` [the statutory limit] IS 5``.

## Slots

`%name%` is filled with the call's argument.

- An input with spaces in its name keeps its backticks: ``%`the amount`%``.
- A slot has no spaces inside. `% amount %` is plain text, and L4 warns.
- An input with no slot is not dropped. It follows the sentence: "the threshold is passed with 5".
- To leave an input out on purpose, write `%_name%` in the sentence (assumed, not ruled, decided by Claude 2026-12-16, pending Meng's review). With `@nlg the tenancy has ended cleanly %_k% %_r%` on a rule of the inputs `k` and `r`, the sentence reads "the tenancy has ended cleanly", and no call adds "with [k] and [r]" after it.

The marker prints nothing, and the spaces round it become one space, so `%_k%,` leaves no space before the comma.
It works in the rule's own sentence, in a call in a condition or as a party, and in `l4 nlg`, whether the arguments follow the sentence or are named after it.
For an input whose name has spaces, put the underscore inside the backticks: ``%`_keys returned`%``.
A rule under a section can leave out one of the section's inputs in the same way.
Where leaving an input out would make two calls in one rule read the same, each adds it after the sentence again: see [How it reads](#how-it-reads).
A call of a rule under `WHERE` reads its sentence with each slot as the input's name, except a slot that names a constant, which reads the constant's wording; it still adds the arguments after the sentence, and the marker prints nothing there either.
A marker that names no input of the rule is left as written, and L4 warns (`lint/nlg-omits-no-input`; assumed, not ruled, decided by Claude 2026-12-16, pending Meng's review).
A `%_name%` is also left as written, with no warning, when an input is itself called `_name`; that input is an ordinary slot, ``%`_name`%``.
`l4 export blawx` reads `%_name%` as the input's slot, as it reads every slot.
An input with no slot and no marker is still added after the sentence.

A slot can name a constant instead of an input.
A constant with its own `@nlg` wording is read by that wording, as it is everywhere else the constant is named: as the party of a rule and after `WITHIN`.
A constant is an enum value such as `Borrower`, or a rule with no inputs that gives a number, a value or a sentence.

```l4
DECLARE Party IS ONE OF
  Lender
    @nlg the Bank
  Borrower
    @nlg the Customer

@nlg one day
`grace period` MEANS 1

GIVEN balance IS A NUMBER
GIVETH A BOOLEAN
@nlg %Borrower% has repaid the loan within %`grace period`%
`the loan is repaid` MEANS balance EQUALS 0
```

`l4 render` reads the rule "The Customer has repaid the loan within one day if balance is 0.".
`l4 nlg` reads a call of it the same way, with the arguments after the sentence ("the Customer has repaid the loan within one day with 0") or named after it ("the Customer has repaid the loan within one day where `balance` is 0").
Change `@nlg the Customer` to `@nlg the Borrower` and every mention changes with it.

- A constant with no `@nlg` is read by its name, as before.
- A rule with inputs is not a constant, so a slot that names one reads its name.
- A constant has one wording. A sentence that needs "this Agreement" in one place and "the Agreement" in another has to say so in the sentence.
- The wording stands for the constant and does not read its value. `@nlg one day` on `` `grace period` MEANS 1 `` does not follow the `1` if you change it.
- A constant's wording can name other constants, and they read by their wording too, so a constant has one wording: the one it reads by after `WITHIN`, in its own entry, and in a slot of a rule's sentence, a lead-in, an act's wording or an input's wording. A rule where it would read as something else does reads it by its name: see [How it reads](#how-it-reads).
  The exception is a cycle of wordings, two constants that name each other or one that names itself: a slot inside the cycle reads the name, so `first colour` with `@nlg red then %`second colour`%` and `second colour` with `@nlg blue then %`first colour`%` read "red then second colour" and "blue then first colour" everywhere (assumed, not ruled, decided by Claude 2026-12-17, pending Meng's review).
  A slot in a field's wording reads the name.
- An input's wording here includes a section `GIVEN` input's.
- The wording of an act, and a lead-in, read a constant by its wording as well.
- The wording on an enum value, such as an act, can name a constant only when the constant comes from an imported file. A constant of the same file is reported as an unknown identifier.

To write `%` or `]` as itself, put a backslash before it:

| You write               | You get             |
| ----------------------- | ------------------- |
| `10\%and\%20`           | `10%and%20`         |
| `[rate \] per unit]`    | `rate ] per unit`   |
| `[see note \[3\] here]` | `see note [3] here` |
| `\\`                    | `\`                 |

You need this only where a `%` touches a word: `a 5% levy on %amount%` works as written.
Take care with `%word%`: if `word` names an input, L4 fills it in and nothing warns.

## Where to put it

| Where                                                            | Whose wording it is |
| ---------------------------------------------------------------- | ------------------- |
| On its own line, between the `GIVEN` or `GIVETH` and the rule    | The rule's sentence |
| After the rule's name: ``DECIDE `is large` @nlg …``              | The rule's sentence |
| After an input named in the head: `` `is large` amount @nlg … `` | The rule's sentence |
| On an `AKA` name                                                 | The rule's sentence |
| On its own line above a rule under a section `GIVEN`             | The rule's sentence |
| After an input in the `GIVEN`, or indented under it              | That input's        |
| After a field, or under it                                       | That field's        |
| On its own line above a `GIVEN`                                  | Not the rule's      |

- **Trailing a line, it describes that line. On its own line, it describes what follows.** Fields and inputs are the exception: an annotation under one describes that one.
- **Under the last input, field or `ASSUME`, the column decides.** Indented past the `GIVEN`, `DECLARE` or `ASSUME` keyword, it describes that item. At the keyword's column or left of it, it describes what comes next. One extra space turns a rule's sentence into an input's wording, and nothing warns.
- **After an enum whose last value has no fields,** a line at the margin belongs to that value. Put the next rule's sentence after its name instead.
- **Empty or duplicated:** an empty `@nlg` is ignored with a warning. Two wordings in one language on one thing warn, and neither is used.
- **In the head and above it:** the one above is the rule's sentence, and the one on the input is that input's wording.
- **A head that repeats an input** takes the input from the head, so a wording in the `GIVEN` labels nothing.

## The placement, measured

Each row is one rule of [`jl4/examples/ok/nlg-head-placement.l4`](../../../jl4/examples/ok/nlg-head-placement.l4); the two `l4 nlg` columns are a positional call and a `WITH` call of that same rule.

| #   | head shape                        | annotation placement                              | `l4 nlg` positional | `l4 nlg` `WITH` | `l4 render`       |
| --- | --------------------------------- | ------------------------------------------------- | ------------------- | --------------- | ----------------- |
| 1   | `DECIDE` name                     | trailing the head                                 | sentence            | sentence        | sentence          |
| 2   | `DECIDE` name                     | own line above                                    | sentence            | sentence        | sentence          |
| 3   | name, then `MEANS`                | trailing the head                                 | sentence            | sentence        | sentence          |
| 4   | name, then `MEANS`                | own line above                                    | sentence            | sentence        | sentence          |
| 5   | name and input, then `MEANS`      | trailing the head                                 | sentence            | sentence        | sentence          |
| 6   | name and input, then `MEANS`      | own line above                                    | sentence            | sentence        | sentence          |
| 7   | name and input, then `MEANS`      | own line under input                              | sentence            | sentence        | sentence          |
| 8   | `DECIDE` name and input           | trailing the head                                 | sentence            | sentence        | sentence          |
| 9   | name, then input, then `MEANS`    | own line BEFORE input                             | sentence            | sentence        | sentence          |
| 10  | name and input with `AKA`         | own line after the AKA                            | sentence            | sentence        | sentence          |
| 11  | name and input with `AKA`         | own line above                                    | sentence            | sentence        | sentence          |
| 12  | name and two inputs, then `MEANS` | own line under the last input                     | sentence            | sentence        | sentence          |
| 13  | name and input, then `MEANS`      | own line above, and under the input               | outer sentence      | outer sentence  | outer sentence    |
| 14  | `DECIDE` name                     | trailing the `GIVEN` input                        | bare name           | input's gloss   | rule's body       |
| 15  | `DECIDE` name after `GIVETH`      | under the last `GIVEN` input, indented            | bare name           | input's gloss   | rule's body       |
| 16  | `DECIDE` name, no `GIVETH`        | under the last `GIVEN` input, indented            | bare name           | input's gloss   | rule's body       |
| 17  | `DECIDE` name, no `GIVETH`        | under the last `GIVEN` input, at `GIVEN`'s column | sentence            | sentence        | sentence          |
| 18  | inputs with `TYPICALLY`           | under each `GIVEN` input, indented                | bare name           | inputs' glosses | rule's body       |
| 19  | section `GIVEN`, then a rule      | under the section's input, indented               | no positional call  | input's gloss   | gloss in the body |

Row 13 heralds the rule twice, above the head and under its input, and the outer sentence wins; row 14 is an input gloss written in the `GIVEN`, which stays one.
Rows 15 to 19 are the `GIVEN`-list rule in [Where to put it](#where-to-put-it).
In rows 15, 16, 18 and 19 the annotation is indented past `GIVEN`, so it is the input's gloss, and a `WITH` call labels the input with it.
A positional call shows the rule's bare name in rows 15, 16 and 18; row 19 has none, because a section's input can only be supplied by name.
These rows use heads that do not repeat their inputs: when the head does repeat them, the gloss in rows 15 and 16 is rendered nowhere, as [Where to put it](#where-to-put-it) says of a head that repeats an input.
Row 17 is the control, at `GIVEN`'s column, where it is still the rule's sentence.
The row numbers are the rule names in [`jl4/examples/ok/nlg-head-placement.l4`](../../../jl4/examples/ok/nlg-head-placement.l4), whose committed golden pins both `l4 nlg` columns, and a CLI test pins the `l4 render` one — so a change to any cell is a test failure rather than stale prose here.

## How it reads

| You annotate                                 | It reads                                                                            |
| -------------------------------------------- | ----------------------------------------------------------------------------------- |
| A rule                                       | The sentence heads the rule and the body follows. Every call reads as the sentence. |
| A rule that calls itself, or an imported one | The sentence stands in for the body.                                                |
| A contract whose wording ends in `,` or `:`  | The wording leads its clauses: [A lead-in](#a-lead-in).                             |
| An input                                     | Its label in a `WITH` call: `… where the amount is x`.                              |
| A field                                      | After its owner: `@nlg date of birth` reads "the employee's date of birth".         |
| A `BOOLEAN` field                            | On its own, with no owner, so write a whole statement.                              |
| An act's constructor                         | The action of a rule: [An act's wording](#an-acts-wording).                         |

- **In a rule's own sentence,** an input of a built-in type reads as a blank, `[x]`. An input of your own type reads as the rule's body calls it, such as "the application kind".
- **A result of `FULFILLED`** is not printed by `l4 render`: a sentence ends there, or says "nothing further is owed" where it needs a result, as after a `MUST`'s `LEST`.
  `l4 nlg` leaves some out and prints others: see [How `l4 render` reads FULFILLED](../regulative/consequences.md#how-l4-render-reads-fulfilled).
- **An input of type `BOOLEAN` with a wording, read as the condition of an `IF`, a `BRANCH` or a `PROVIDED`,** reads as that wording. With `@nlg %Borrower% has asked for a statement` under `GIVEN asked IS A BOOLEAN`, the condition of `IF asked` reads "the Customer has asked for a statement", when `Borrower` has the wording `the Customer`. The JSON and AKN forms carry the same words as the condition's text.
- **So does an input inside the condition's `AND`, `OR` and `NOT`,** so that a condition of two inputs reads both by their wording (assumed, not ruled, decided by Claude 2026-12-16, pending Meng's review).
- **A `PROVIDED` is read with them** (assumed, not ruled, decided by Claude 2026-12-16, pending Meng's review).
- **An input with no wording reads by its name,** and so does an input anywhere but in those conditions, such as an argument of a call, or a rule whose body is only a list of conditions. A clause that uses an input as a condition and also passes it to a call therefore reads it both ways. A `BOOLEAN` that a rule gives is read by the rule's sentence, as before.
- **Two different things in one rule never read the same words,** so that "X and not X" is not said of two facts. Words are compared without their case or their trailing punctuation, and a rule's `WHERE` and `LET` definitions are part of the rule. Where two would read the same, each is read in full: a call whose sentence leaves an input out adds it again ("the inventory has been signed with Landlord"), and an input reads by its name, as does a field or a constant. Two calls that are still alike read by the names of their rules. A section's input that some rule reads by its name is listed by its name too, although another rule may still read it by its wording (assumed, not ruled, decided by Claude 2026-12-17, pending Meng's review).
- **An input's wording can hold an "and" or an "or" of its own,** so where an `AND`, an `OR` or a `NOT` in a condition has an input's wording as an operand, the wording is put in brackets, whether or not it holds one: "(the Customer is abroad or unwell) and (the Bank has agreed)". A condition that is already a list, such as a `PROVIDED` of two conditions, stays a list, and a wording that is the whole condition has no brackets. The wording of a constant or of a record's field, and the sentence of a call, are not bracketed (assumed, not ruled, decided by Claude 2026-12-17, pending Meng's review).
- **A `WITH` call** reads the sentence, then each argument by name: "the smaller of a and b where a is price and b is 100".
- **A call reads the sentence of the definition it resolved to,** not of another definition with the same name.
- **A unit of time after a slot agrees with the number:** "%n% months" reads "1 month" for 1.
- **A call with no sentence** reads the way you wrote it: ``100 `LESS` 20`` reads "100 LESS 20". A call with its name in front, `` `f2` 3 4 ``, reads "`f2` with 3 and 4" in `l4 nlg`.
- **`l4 nlg` puts brackets round such a call inside a longer expression:** `` (3 `less` 4) `percent` `` reads "(3 less 4) percent". Beside `AND`, `OR` and `IMPLIES` it puts none.
- **`l4 nlg` writes literal dates as dates:** `YMD 2025 7 16` and `Date 16 7 2025` read `16 July 2025`. A date that does not exist, such as `Date 31 2 2025`, stays a call.

## A lead-in

An `@nlg` on a contract that ends in a comma or a colon is a lead-in, not a sentence.
It belongs before the clauses of its rule, and `l4 render` does not follow it with a connector such as "provides that".
Spaces after the comma or the colon do not count.
This is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).

```l4
IMPORT prelude

DECLARE Party IS ONE OF Lender, Borrower
DECLARE Act IS ONE OF `return the deposit`, `keep a copy`

GIVETH A DEONTIC Party Act
@nlg When the loan ends,
`the duties` MEANS
      PARTY Lender MUST `return the deposit`
  RAND PARTY Lender MAY `keep a copy`
```

`l4 render --format text` reads:

```text
1. When the loan ends,
    (a) Lender must return the deposit; and
    (b) Lender may keep a copy.
```

- **A colon needs no further colon.**
  `@nlg At the end of the loan:` leads the same list.
- **A lead-in over one obligation runs straight into it:** "When the loan ends, Lender must return the deposit within 14:", and then its `HENCE` and `LEST` as a list.
- **In `l4 render --format json`,** `sentence` is the lead-in and `connector` is the empty string.
  An `@nlg` that ends any other way keeps `"provides that"`.
- **A rule is led when its body is an obligation, or a `RAND` or `ROR` of them, or, in a rule that says it `GIVETH A DEONTIC`, an `IF`, a `BRANCH` or a `CONSIDER`.**
  The branches follow the lead-in as they are, as a list and not a decision table: "When the loan ends, if the loan is secured, all of the following:".
  A rule whose body is anything else keeps the connector it had, and a call to it reads its words as before, whatever they end in.
- **An imported rule, or one that calls itself, is led too,** and is read from its clauses under the lead-in, since its words are not a sentence that can stand in for it.
  This is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).
- **In `l4 nlg`,** a call to the rule that is the whole of an `#EVAL` reads as the lead-in and then the clauses, as the linearizer reads any contract.
  This is for a rule with no inputs.
  `l4 nlg` does not print a `LET` or `WHERE` binding, so a rule that has one reads with an empty "let in" or a bare "where", and without what was bound.
- **A call to a lead-in rule from inside another sentence reads as the rule's name,** with its inputs if it has any, in the text, JSON and Akoma Ntoso forms of `l4 render` and in `l4 nlg`: "(a) the duties; and (b) Borrower must pay the fee."
  The lead-in leads the clauses of its own rule, and put into another sentence it would seem to lead the clauses around it as well.
  The rule's own block is titled by the lead-in, and the name is not printed with it.
  So in the text and Akoma Ntoso forms only the name the author chose links a call to its block: choose one a reader can match to the lead-in.
  The HTML form links the call to the block, and the JSON form keeps the name in the block's `heading`.
  This is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).
- **`l4 run` still prints only the formula.**

``#EVAL `the duties` `` in `l4 nlg` prints this line, with the linearizer's own "has" after each action:

```text
When the loan ends, party `Lender` must `return the deposit` has  and party `Lender` may `keep a copy` has
```

## When a slot gets brackets

A sentence's own words can read as part of what fills its slot.
So a slot gets brackets when two things hold: the sentence goes on after the slot, and what fills it has no word to close it.

The sentence goes on after a slot when its words or another of its slots come after it.
With `@nlg %a%, %b%` on `comma`, `` `comma` (NOT (`fb` p)) q `` reads "(it is not the case that fb for p), [q]".
A slot at the end of a sentence has nothing after it, so it gets no brackets.
With `@nlg %a% is told %b%` on `told`, and `@nlg %p% is shown` on `shown`, `` `told` p (NOT (`shown` q)) `` reads "[p] is told it is not the case that [q] is shown".

These have no closing word. Each example is in `l4 render`, where `shown` and `told` have the sentences above and `fb` has none.

| What fills the slot                                 | You write                               | It reads                                                  |
| --------------------------------------------------- | --------------------------------------- | --------------------------------------------------------- |
| An `OR` or an `AND`                                 | `` `shown` (p OR q) ``                  | "(p or q) is shown"                                       |
| A denial                                            | `` `shown` (NOT (`fb` p)) ``            | "(it is not the case that fb for p) is shown"             |
| An `IMPLIES`                                        | `` `shown` (p IMPLIES q) ``             | "(p implies q) is shown"                                  |
| A call with no sentence that ends with one of these | `` `shown` (`fb` (p AND q)) ``          | "(fb for p and q) is shown"                               |
| A call with a sentence whose last slot holds one    | `` `shown` (`told` p (NOT (`fb` q))) `` | "([p] is told it is not the case that fb for q) is shown" |

`l4 nlg` brackets the same slots, with names in backticks: `` `shown` (TRUE OR FALSE) `` reads "(`TRUE` or `FALSE`) is shown".
It also brackets an `IF`: `` `shown` (IF TRUE THEN FALSE ELSE TRUE) `` reads "(if `TRUE` then `FALSE` else `TRUE`) is shown".
`l4 render` moves a call into the branches of an `IF` instead.

Wording can still read two ways in these cases:

- **A denial of one condition in `l4 render`** reads "p is false" and gets no brackets, so `` `shown` (NOT p) `` reads "p is false is shown".
- **The slot at the end of a sentence** can run on into what follows the sentence: ``((`told` p (NOT (`fb` q))) OR r) IMPLIES r`` reads "[p] is told it is not the case that fb for q or r implies r".
- **A sentence that ends with its slot, in `l4 nlg`:** with `@nlg it is shown that %x%` on `shown that`, ``(`shown that` TRUE) AND FALSE`` and `` `shown that` (TRUE AND FALSE) `` both read "it is shown that `TRUE` and `FALSE`".
- **A condition given to a call with no sentence** gets no brackets: ``NOT (p OR (`fb` (q AND r)))`` reads "neither p nor fb for q and r".

If a rule reads two ways because of one of these, give the condition a rule of its own, with a sentence, and call that.

## An act's wording

An `@nlg` on the constructor of an act is the act in the text of a rule, as one on the constructor of a party is the party.

```l4
IMPORT prelude

DECLARE Party IS ONE OF Lender, Borrower
DECLARE Act IS ONE OF
  `defend the claim`
    @nlg defend the claim at its own cost
  `pay the damages`

GIVETH A DEONTIC Party Act
`the duties` MEANS
      PARTY Lender MUST `defend the claim`
  RAND PARTY Lender MUST `pay the damages`
```

`l4 render --format text` reads:

```text
1. The duties provides that:
    (a) Lender must defend the claim at its own cost; and
    (b) Lender must pay the damages.
```

The JSON form (`action`), Akoma Ntoso and `l4 nlg` read the same wording.

- **A constructor with no wording** reads as its name.
- **A constructor that has fields** takes its wording between its name and `HAS`, and the wording replaces the name.
  The fields still follow in brackets: "Borrower must give written notice (7)".
  A slot cannot name a field: the wording is fixed text, and `l4 check` refuses a slot that names the field as an unknown identifier.
  This is assumed, not ruled (decided by Claude 2026-12-16, pending Meng's review).
- **A function that returns an act** has its own wording already, and is read as it was, whether or not the constructor it returns has one.
- **The list of an enum's values** in the interpretation section still shows each constructor by its name.
- **A phrase between the party and the modal** is not placed by an act's wording.
  A function that returns the party can carry it, and then reads "Lender, at its own cost, must defend the claim".
  That function also appears in the document as a rule of its own.
  A phrase of its own on the rule, and acts that take terms as arguments, are not built.

## A value the checker supplied

A `WITH` call that names its inputs may leave out an input that has a [`TYPICALLY`](../types/TYPICALLY.md) default, and a construction may leave out a field that has one.
The checker fills the value in, and the text says so after it, because someone reading the text never sees the source and would otherwise take the value for one that was stipulated.
`#ASSERT (scaled WITH base IS 10) EQUALS 30` reads `` `scaled` where `base` is 10 and `rate` is 3 by default is equal to 30 ``, where `scaled WITH base IS 10, rate IS 3` reads the same without "by default".
`TYPICALLY` is deprecated, to be removed; see [Defaults without `TYPICALLY`](../types/defaults-without-typically.md).

`l4 render` marks the value wherever it prints it.
In a sentence it reads as above.
A record construction prints as a list of fields, and there the words follow the value in parentheses:

```text
- coats — 2
- colour — red (by default)
```

A table marks each cell on its own, because one column can hold a default in one row and a value you wrote in the next:

```text
| coats | colour           |
|-------|------------------|
| 1     | red (by default) |
| 2     | blue             |
```

The mark follows a value the checker added at a call or a construction, and nowhere else.
It does not follow a default taken at the root of a [section `GIVEN`](section-given.md): for a rule that reads a section's `surcharge`, whose default is 2, ``#ASSERT (`tax on` WITH amount IS 10) EQUALS 12`` reads `` `tax on` where `amount` is 10 is equal to 12 ``, with nothing about the 2, while ``(`tax on` WITH amount IS 10, surcharge IS 7)`` prints the 7.
So a value with no mark was not added at this call; it may still have used a default.
The defaults an answer used are listed under `presumed` by `l4 batch` and the decision service, which [the `TYPICALLY` page](../types/TYPICALLY.md#in-rendered-text-l4-nlg-and-l4-render) explains.
The evaluation trace prints the value that was used (`scaled OF 3, 10`) and, below the step that read it, says it was a default ([the `TYPICALLY` page](../types/TYPICALLY.md#in-a-trace)).

Under `--lang he`, `l4 nlg` prints `כברירת מחדל`, from a draft entry in the table of Hebrew phrases that no Hebrew-speaking lawyer has reviewed; `l4 render --lang he` prints "by default" and "(by default)" in English.

**A call inside a call is read flat.**
When an input of a call is itself a call, `l4 nlg` joins the inputs of the inner call and of the outer one with "and", and nothing marks where the inner ones end.
In [withal-example.l4](../types/withal-example.l4), `days to deliver` takes a `paint` and has a `rush` input of its own that is usually `FALSE`.
The call ``(`days to deliver` WITH paint IS Paint WITH coats IS 2, rush IS TRUE)`` reads:

```text
`days to deliver` where `paint` is `Paint` where `coats` is 2, `rush` is `TRUE` and `colour` is `Red` by default and `rush` is `FALSE` by default is equal to 3
```

`rush` appears twice, as `TRUE` and as `FALSE` by default.
The first is the paint's own and the second is the rule's own input, and the sentence does not say which is which.
When two calls that sit one inside the other have an input of the same name, read the source and not the sentence.

## Limits

- **An `ASSUME`d function has no named inputs,** so it has no slots, and a call reads as its name and arguments. Use a `BOOLEAN` field or a rule instead.
- **A function passed on, or named without being called,** reads as its name. In `filter even xs`, `even` reads `even`.
- **A sentence inside another call is spliced in without brackets,** so nested calls can read alike: with `@nlg %a% doubled` on `dbl`, `` `f2` 2 (`dbl` 3) `` and `` `dbl` (`f2` 2 3) `` both read "`f2` with 2 and 3 doubled". Set slots off with words that cannot be part of an argument, and read the output of nested calls. A sentence that ends with a condition is the exception: see [When a slot gets brackets](#when-a-slot-gets-brackets). Arithmetic is bracketed, and so is anything beside it that does not say where it ends: "10 minus (5 minus 2)", "(5 doubled) minus 2", "twice (5 minus 2)", "(f2 for 2 and x) − 3".
- **In `l4 render`, a mixfix call's hole is bracketed, first, middle or last,** unless it holds a literal, a name, a field of one, a date written as numbers, or a call with one argument.
  So ``(a `reduced by` b) `reduced by` c`` and ``a `reduced by` (b `reduced by` c)`` read apart, and so do a `NOT`, an `IF`, a list or a `FOLLOWED BY` in a hole: ``yes `as well as` (NOT no)`` reads "yes as well as (no is false)".
  This is a different rule from a sentence's slot, above, where only a slot that the sentence goes on after is bracketed.
  A mixfix call that ends with a hole ends as the argument there does, so in such a slot it is bracketed whole when that argument would run on: in a rule whose inputs are `p`, `q` and `r`, `` `shown` (p `beats` (q AND r)) `` renders "([p] beats (q and r)) is shown", and ``p `beats` (`shown` (q AND r))`` renders "[p] beats (q and r) is shown".
  A mixfix call that is an operand of built-in arithmetic is bracketed as a whole: ``price PLUS (discount `reduced by` rebate)`` reads "price + ([discount] reduced by [rebate])".
- **A call with one argument is not bracketed in a hole, even one that ends with a condition, and it does not bracket its own argument,** so ``(double p) `reduced by` d`` and ``double (p `reduced by` d)`` read "double of p reduced by [d]" and "double of [p] reduced by [d]": with `p` an input they differ only in a blank, and with a constant in its place they read the same. With `fb` a rule with no sentence, `` `shown` (x `beats` (`fb` (q AND r))) `` and `` `shown` ((x `beats` (`fb` q)) AND r) `` both render "([x] beats fb for q and r) is shown". Give one of them a name of its own.
- **A ledger write, a ledger read and a refusal end in a clause of their own,** so `l4 render` brackets each in a slot the sentence goes on after, as it does a condition, and a write or a refusal beside arithmetic as well.
  With `dbl` as above, ``(RECORD `balance` IS 100) MINUS 3`` renders "(100, recorded as balance) − 3", `` `dbl` (REFUSE "not yet") `` renders "(the model refuses to answer: not yet) doubled", and with `@nlg %m% is kept` on `kept`, `` `kept` (RECALL `balance`) `` renders "(the value last recorded as balance, if any) is kept".
  A write in `l4 render` also starts with its value, with no word of its own before it, so it is bracketed wherever it is part of something larger: given to a call, in any slot or hole, compared, beside `AND` or `OR`, in a branch of an `IF` or in a list.
  With `@nlg pay %x%` on `pay`, `` `pay` (RECORD `balance` IS 100) `` renders "pay (100, recorded as balance)", and ``RECORD `balance` IS (`pay` 100)`` renders "pay 100, recorded as balance".
  A write that is the whole of a rule's body is not bracketed, but one laid out as an item of a list, or as a branch of an `IF`, keeps its brackets: "(b) (true, recorded as flag)."
  `l4 nlg` brackets a write and a refusal the same way: "(record balance is 100) minus 3".
  There a ledger read, "recall balance", ends with the cell's name, and is not bracketed.
  And there a write that is an operand of `OR` or `AND` is not bracketed, as an `IF` is not: ``(RECORD `flag` IS FALSE) OR TRUE`` and ``RECORD `flag` IS (FALSE OR TRUE)`` both read "record flag is `FALSE` or `TRUE`".

## Several languages

Tag each wording with its language, and ask for one with `--lang`:

```l4
GIVEN amount IS A NUMBER
GIVETH A BOOLEAN
DECIDE `is large` @nlg:en the amount %amount% is large
                  @nlg:he %amount% עולה על הסף
  IF amount GREATER THAN 100
```

```console
$ l4 nlg --lang he mymodule.l4
$ l4 render --format html --lang he mymodule.l4 -o mymodule.he.html
```

The Render tab in VS Code has a language menu when a file has wordings in more than one language.

- **L4 does not translate.** It picks among the wordings you wrote.
- **Regions match.** `--lang he` reads a `he-IL` wording, and `--lang he-IL` reads a `he` one. An exact match comes first.
- **A missing wording falls back** to the rule's default: the one in the module's language, otherwise the first in the file.
- **The square-bracket form cannot be tagged.**
- **A word glued to the colon is a tag.** `@nlg:the employee pays` has the tag `the`. L4 warns when nothing backs a tag as a language. Leave a space after the colon to keep it as text.

**`@lang he`** on a line of its own means every untagged `@nlg` in the module is Hebrew. It applies to the whole file.

- A module that declares nothing is `en`, so `@lang en` is not needed, and L4 hints that it can go.
- Declare the language of a module that is not English: it sets `<html lang=…>`, right-to-left `dir` and the Akoma Ntoso language.
- If two `@lang` lines disagree, the last one is used, and L4 warns.

**L4's own words,** such as "is equal to", "if" and "with", follow `--lang` where L4 has a table for the language. Hebrew is the only one. It is small and keeps English word order, so have a Hebrew speaker read the output. A word with no entry stays English, and `l4 nlg` names it on stderr.
