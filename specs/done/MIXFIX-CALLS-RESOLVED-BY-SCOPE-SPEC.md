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

A name in a phrase is a word of a rule when the rule is in scope, the name is
spelled like one of the rule's words, and no binding nearer than the rule has
that spelling. A rule's own `GIVEN` inputs, and names from `LET`, `WHERE`,
`CONSIDER` and `YIELD`, are nearer than any rule outside them. A nearer name
hides the word wherever the name is in scope, so a call of the rule there needs
the name renamed; the error says which name hides which word.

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
it ends, or on a later line to the right of where the phrase starts, as the
arguments of a function may today. Directly in brackets, which end the phrase,
an item on a later line may be anywhere right of the left margin, so the items
can be in line with each other:

```l4
DECIDE `spread over lines` n x IF
    TRUE AND (
        n
        `exceeds by at least`
        x
    )
```

Outside brackets, an item in line with the one before it starts something
new: the next item of a list, or the next definition.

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
- A word on the next line, in line with the operand before it, outside
  brackets. It worked only for words the parser knew, which the docs did not
  describe.

## Compatibility

Every phrase that resolves today resolves the same way, but for the changes
above. Phrases that fail today and read one way under the table above now
work. Acceptance: the test suite, and a corpus of real L4 files with each
file's outcome and output the same or better.
