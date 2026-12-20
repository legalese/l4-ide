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
- The words that are not inputs act as keywords of that function. When a call mixes inputs and words, L4 finds the function by those words.

A word can be followed by more than one input, such as ``amount `kept between` minimum maximum``.

**Example file:** [mixfix-inputs-example.l4](mixfix-inputs-example.l4)

- Each input but the last is a name, a number or text, a field such as `claim's amount`, or something in parentheses. The last input can be any expression.
- The inputs can go on to the next line, also right after a word, if that line starts to the right of where the call starts.
- Every function with the same word must take the same number of inputs after it. If they do not, L4 reads only one input after that word, and the error names the functions.

Inside a rule, a name that is one of the rule's own `GIVEN` inputs is that input, even when it is also a word of a mixfix function.
Below, `` `the day` `` is an input of `twice`, and also the first word of ``the day n `days before` s``; inside `twice`, `inc` is called with the input.

**Example file:** [mixfix-input-name-example.l4](mixfix-input-name-example.l4)

- This holds in each clause of a rule written as [several clauses](DECIDE.md#several-clauses), and in a rule under a `WHERE`.
- A name defined another way, such as by a `LET` or under a `WHERE`, is that name too when the word only ever begins functions, as `` `the day` `` does here.
- When the word comes after an input in some function, as `plus` does in ``a `plus` b``, a name defined another way is read as that word. Give such a name another name.

An infix function can also be a later operand of a built-in operator such as `AND`, `OR`, `PLUS` or `EQUALS`:

```l4
GIVEN a IS A NUMBER
      b IS A NUMBER
GIVETH A BOOLEAN
a `exceeds by at least` b MEANS a AT LEAST b

#EVAL TRUE AND 5 `exceeds by at least` 3
```

- The call needs no parentheses, because it binds tighter than the infix operators in the precedence table. See [Precedence](../operators/README.md#precedence).
- All the words of the call must be on the operand's own line.
- To spread a call over several lines, put it in parentheses and start a new line after the opening parenthesis.

A mixfix function cannot be written as [several clauses](DECIDE.md#several-clauses); use `CONSIDER` in its body.

When to use mixfix, with worked examples: [Make rules read like law](../../tutorials/natural-language-functions/optimising-natural-language-generation.md).

## Related pages

- [Types](../types/README.md): types of inputs and results
- [Operators](../operators/README.md): operators inside expressions
- [Control flow](../control-flow/README.md): `IF`, `BRANCH` and `CONSIDER`
