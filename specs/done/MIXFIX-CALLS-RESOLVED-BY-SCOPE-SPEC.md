# Mixfix calls resolved by scope

## The problem

Which names in ``x `plus` y`` are words of a rule depends on what is in
scope there. The parser decides it anyway, before anything is in scope:

- It parses each module twice. The first parse finds the module's rules; the
  second uses them, and the rules of every module the first parse imports,
  to decide which names are words.
- A name bound by `GIVEN`, `LET`, `WHERE`, `CONSIDER` or `YIELD` that is spelled
  like a word of a rule in scope is read as that word.
- How many inputs follow a word is a guess when rules disagree on it, and a
  failed guess parses the module a third time.
- The checker then re-reads what the parser built: it asks whether a name is a
  function to decide whether `x plus y` is `x` applied to two inputs or `plus`
  called with `x` and `y`.
- `2 pow 3` is a call of `pow`, but `x pow 3` is an error. `1 plus 3 squared`
  works; `2 squared plus 1` and `f 1 plus 2` do not.

## The design

Words, values and brackets written one after another form a **phrase**. The
parser finds where a phrase ends from the layout alone, and keeps its items
in order (`Phrase` in `L4.Syntax`). It decides nothing about words.

The checker resolves a phrase into calls, where scope is known. The same
approach is used by Agda (operators resolved after scope checking) and GHC
(fixity resolved after renaming).

### Which names are words

A name in a phrase can be a word of a rule when the rule is in scope and the
name is spelled like one of the rule's words.

A rule's first word is its name: `` `plus` 3 5 `` calls ``a `plus` b``. So a
binding nearer than the rule with that spelling hides the rule, as any nearer
name hides a further one. A rule's own `GIVEN` inputs, and names from `LET`,
`WHERE`, `CONSIDER` and `YIELD`, are nearer than any rule outside them. A call
of the rule in the name's scope needs the name renamed; the error says which
name hides which rule.

A rule's later words name nothing, so nothing hides them. A name spelled like
one can be the word or the name, and the reading rules below choose: in
`` `the deadline` d `brought` brought ``, with an input called `brought`, the
first `brought` is the word and the second the input.

A name that nothing in scope has, but that a rule in scope has as a word, is
that word and nothing else. `` `myif` TRUE `myelse` 1 `mythen` 2 ``, with the
words out of order, is no call of anything, and the error names the rule.

### How a phrase reads

From tightest to loosest:

| Level        | Form                                               | Example                                |
| ------------ | -------------------------------------------------- | -------------------------------------- |
| item         | a name, a number or text, a bracket, a field, `5%` | `` `the claim`'s amount ``             |
| application  | a function and the items after it                  | `` `days in` year ``                   |
| postfix call | an input, then the rule's words, ending in a word  | `n squared`                            |
| prefix call  | a rule that starts with a word                     | `` `the later of` a `and` b ``         |
| infix call   | a rule that starts and ends with an input          | ``applicant `is entitled to` benefit`` |
| infix name   | an item that is not a function, then a function    | `2 EXPONENT 3`, `x pow 3`              |

- An input between two words can be any phrase.
- Inputs in a row, with no word between them, are items, except the last.
- The first and last inputs of an infix call can be any phrase. The first
  input of a postfix call is a postfix call or tighter, so `3 squared squared`
  squares twice. The last input of a prefix call is a prefix call or tighter.
- So two infix calls in a row, ``1 `plus` 2 `times` 3``, read two ways. No
  rule comes before another: the checker shows two readings and asks for
  brackets.
  On `unstable` this holds only for operators that declare no fixity: an
  operator whose definition declares one (`@infixl`, `@infixr`, `@infix`)
  is grouped by its priority and direction, as ruled on 2026-12-22 in
  `specs/todo/SET-OPERATORS-SPEC.md` (its status header).
- Of the readings, those that use the most names as words are kept. A phrase
  that still reads more than one way is an error that shows two readings.
  Nothing inside a phrase that reads more than one way, or none, is checked.
- A field is an item, so it is an argument as it stands:
  `count charity's governors`.
- The last item of a phrase can be a block such as `IF`, `CONSIDER`, `LIST`,
  or a rule. A later item never starts with `AT`, which goes on from the
  expression before it (`DOES a AT t`), and the time of an event that starts
  with `AT` ends before its `PARTY`.

`AS STRING` converts the phrase before it. Built-in operators (`PLUS`, `AND`,
`EQUALS`, …) bind looser than any phrase.

### Layout

An item belongs to the phrase when it starts on the line where the item before
it ends, or on a later line that starts in line with the phrase's first item
or right of it. So a line can start with a word, in line with the input
before it, whatever the word:

```l4
`the total` MEANS
    (1 PLUS 2)
    `plus` 4
```

A later line also has to start right of the margin: the column where the next
element of the block the phrase is in starts. The next definition starts left
of any phrase in a definition's body. In a list whose items each start a line,
a line that starts where they do is the next item. Directly in brackets, which
end the phrase, the margin is the left edge.

### Definitions written like a rule

A definition or clause written the way a mixfix rule in scope is written, but
not with that rule's inputs (``Red `costs` 0 MEANS 1`` beside
``c `costs` n MEANS n``), is refused by the checker, which knows the rules in
scope. A clause that starts with a `GIVEN` input and then a word is refused by
the parser, as it needs no rules. A refused definition gives no warnings.

### Messages

A call written with a rule's words is a call of its canonical name, such as
`` `_ plus _` ``, and messages and generated text name it so. A call that
writes the rule's first word and then all its inputs, `` `plus` 3 5 ``, is an
application of that name, and is named as written. A call's source range runs
from its first item to its last.

## What goes away

- The parser's mixfix hints, the first parse that builds them, and parsing
  with the rules of imported modules.
- Reading every input after a word on a failed parse, and the error that
  explains input counts.
- The checker's re-reading of the parser's shapes, its keyword-order errors
  (`check/mixfix-mismatch`), and the overload pre-filter's caution about names
  that might be words.
- Renaming a call that writes a rule's first word and then its inputs to the
  rule's canonical name. Where a module has its own function spelled like that
  word, with the same type, the call is now ambiguous, as any two such
  definitions are; it used to call the rule.

## Compatibility

Every phrase that resolves today resolves the same way, but for the changes
above. Phrases that fail today and read one way under the table above now
work. Acceptance: the test suite, and a corpus of real L4 files with each
file's outcome and output the same or better.

### A `%` after the last input of a call

`5%` is an item (the table above), so a `%` divides only what is written just before it, and `inc 50%` is `inc (50%)`.
Before this reader was merged into `unstable`, a `%` after the last input of an application, or of a call of a rule that starts with a word, divided what the call gave: `(inc 50)%`.
A line written that way gives another number, with no error.
Keeping the item reading, with a warning wherever a line read the other way (`lint/percent-reach-changed`, `jl4/examples/ok/percent-after-call.l4`), was decided by Claude 2026-12-22, pending Meng's review.
The warning, like `lint/not-reach-changed`, is for one release; nothing in the build enforces that, and removing `PercentReachChanged` and the code is the end of it.

### A bullet block under a bare name, in a vertical LIST or OF

In a vertical `LIST`, or after `OF`, a bullet block in the column of the items is an item of its own (after `OF`, an input of its own), so `foo` and the block are now two.
Before this reader was merged into `unstable`, `foo` was applied to the block: `LIST`, then `foo` and a block of `• 1` and `• 2` in one column, was one item, `foo` applied to `[1, 2]`, and is now the two items `foo` and `[1, 2]`.
It is silent where `foo` is defined both with no input and with a list input, and then the list has one more item, with no error.
After `OF` it is also silent where the function before `OF` has a definition that takes one input more than the call gave it, because the block is then that input: with `bar n` and `bar f xs` both defined, `bar OF`, then `foo` and a block of `• 1` and `• 2` in one column, answered 3 (`bar` of `foo` applied to `[1, 2]`) and now answers 100 (`bar foo [1, 2]`), with no message.
Where the function has only the longer definition, `bar f xs`, the call that was a wrong argument count now has an answer.
Otherwise it is a type error (the items of a `LIST` do not have one type) or a wrong argument count (after `OF`, one input more than any definition of the function takes).
A block indented deeper than `foo` is still its input.
Keeping this reading, because the old one needed a bullet at the margin, was decided by Claude 2026-12-22, pending Meng's review.
