# Functions

A function takes inputs and computes a result from them. In L4 each rule is a function: `GIVEN` names and types its inputs, `GIVETH` states the type of its result, and `DECIDE` or `MEANS` gives the expression that computes it. A function without inputs is a named value.

```l4
GIVEN age IS A NUMBER
GIVETH A BOOLEAN
DECIDE `is an adult` age IF age >= 18
```

## Pages

- [DECIDE](DECIDE.md): define a value or a function, including `DECIDE … IF` and functions written as several clauses
- [GIVEN and GIVETH](GIVEN.md): declare the inputs and the result type
- [MEANS](MEANS.md): define without `DECIDE`
- [LET and WHERE](LET.md): local definitions before or after an expression
- [YIELD](YIELD.md): functions without a name
- [AKA](AKA.md): more than one name for the same function, value, type or section
- [WITH](WITH.md): supply a call's arguments by name

## Mixfix functions

A function's name does not have to come first. In a **mixfix** function, the `GIVEN` inputs are placed between the words of the name, so a call reads like a sentence:

```l4
GIVEN mom IS A STRING
      dad IS A STRING
      kid IS A STRING
GIVETH A STRING
mom and dad `have a baby named` kid MEANS
    CONCAT "mother: ", mom, ", father: ", dad, ", child: ", kid

#EVAL "alice" and "bob" `have a baby named` "carol"
```

- A call uses the same word order as the definition.
- Inputs can come before, between or after the words, so a function can be infix (``applicant `is entitled to` benefit``) or postfix (`n squared`).
- A word of the name can be a quoted identifier with spaces, such as `` `is entitled to` ``, so the words can be legal phrases.
- The words that are not inputs act as keywords of that function. L4 finds the function by those words.

A word can be followed by more than one input, such as ``amount `kept between` minimum maximum``.

**Example file:** [mixfix-inputs-example.l4](mixfix-inputs-example.l4)

How L4 reads a call:

- An input can be a call itself: ``2 `squared` `plus` 1`` is ``(2 `squared`) `plus` 1``, and ``double 3 `plus` 1`` is ``(double 3) `plus` 1``.
- Inputs in a row, with no word between them, are each a name, a number or text, a field such as `claim's amount`, or something in parentheses. The last input can also be a call, or an expression such as `IF`, `CONSIDER` or `LET`.
- Postfix calls can follow each other: `3 squared squared` is `81`.
- Two infix calls in a row, such as ``1 `plus` 2 `plus` 3``, can be read two ways, so L4 asks for parentheses: ``(1 `plus` 2) `plus` 3``.
- Functions that share a word can take different numbers of inputs after it. L4 uses the one that fits the call.
- A call can go on to the next lines if they start in line with where the call starts, or further right. So a word can start a line, in line with the input before it.

A call needs no parentheses next to a built-in operator such as `AND`, `OR`, `PLUS` or `EQUALS`, because it binds tighter than the operators in the precedence table. ``1 `plus` 2 TIMES 10`` is ``(1 `plus` 2) TIMES 10``. See [Precedence](../operators/README.md#precedence).

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A BOOLEAN
a `exceeds by at least` b MEANS a AT LEAST b

#EVAL TRUE AND 5 `exceeds by at least` 3
```

A function's first word is its name. A name defined close by, such as a `GIVEN` input, a `LET` or `WHERE` name, or a name in a `CONSIDER` pattern, hides a function whose first word is spelled the same: there, the name means itself. To call the function there, rename it. Two things differ for a function whose whole name is that one word, such as `fee`. A `LET` name spelled like a function of the file is an error, see [A LET over a definition of the file](../errors/README.md#a-let-over-a-definition-of-the-file). And in `fee 3`, where inputs follow the name, an input or a `WHERE` name whose written type is not a function does not hide it, see [An input with the same name as something else](GIVEN.md#an-input-with-the-same-name-as-something-else). A function's later words are not hidden: where the call needs the word, it is the word.

**Example file:** [mixfix-nearer-name-example.l4](mixfix-nearer-name-example.l4)

Inside a rule, a name that is one of the rule's own `GIVEN` inputs is that input, even when it is also a word of a mixfix function in the file.
In the example below, the rule `twice` has an input called `` `the day` ``, which is also the first word of the function ``the day n `days before` s``; inside `twice`, `` `the day` `` is the input, and `inc` is called with it.

**Example file:** [mixfix-input-name-example.l4](mixfix-input-name-example.l4)

- The same holds in each clause of a rule written as [several clauses](DECIDE.md#several-clauses), and in a rule written under a `WHERE`.
- It does not hold for a name that is bound in another way: the `GIVEN` of a section, a `LET`, the parameter of a `GIVEN ... YIELD` function, or a variable in a `CONSIDER` pattern. If such a name is also a word of a mixfix function, it is still read as the word, so give it another name.
- The other side of the same rule: in a rule that has an input called `plus`, the text ``1 `plus` 2`` is not a call of ``a `plus` b``, and is refused. Give the input another name, or call the function from a rule that has no input of that name.

A mixfix function cannot be written as [several clauses](DECIDE.md#several-clauses); use `CONSIDER` in its body.

When to use mixfix, with worked examples: [Make rules read like law](../../tutorials/natural-language-functions/optimising-natural-language-generation.md).

## Related pages

- [Types](../types/README.md): types of inputs and results
- [Operators](../operators/README.md): operators inside expressions
- [Control flow](../control-flow/README.md): `IF`, `BRANCH` and `CONSIDER`
